package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

// TestZhihuParseScanInfo 用 fixture 覆盖扫码状态判定的四个基本分支。
func TestZhihuParseScanInfo(t *testing.T) {
	cases := []struct {
		name       string
		body       string
		wantStatus string
	}{
		{
			name:       "logged_in true 且带 z_c0 => success",
			body:       `{"logged_in":true,"z_c0":"authenticated"}`,
			wantStatus: "success",
		},
		{
			name:       "status 2 => expired",
			body:       `{"status":2}`,
			wantStatus: "expired",
		},
		{
			name:       "status 1 => scanned",
			body:       `{"status":1}`,
			wantStatus: "scanned",
		},
		{
			name:       "安全验证错误 => 非成功",
			body:       `{"error":{"code":40352,"message":"请完成安全验证"}}`,
			wantStatus: "not_scanned",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			status, _, _ := parseZhihuScanInfo([]byte(tc.body))
			require.Equal(t, tc.wantStatus, status)
		})
	}
}

// TestZhihuParseScanInfoCookie 校验成功分支会把 z_c0 抽进 cookie 串。
func TestZhihuParseScanInfoCookie(t *testing.T) {
	status, cookie, _ := parseZhihuScanInfo([]byte(`{"logged_in":true,"z_c0":"authenticated"}`))
	require.Equal(t, "success", status)
	require.Contains(t, cookie, "z_c0=authenticated")
}

// TestZhihuParseScanInfoErrorMessage 校验安全验证错误携带 message 且不判成功。
func TestZhihuParseScanInfoErrorMessage(t *testing.T) {
	status, cookie, message := parseZhihuScanInfo([]byte(`{"error":{"code":40352,"message":"请完成安全验证"}}`))
	require.NotEqual(t, "success", status)
	require.Empty(t, cookie)
	require.Contains(t, message, "安全验证")
}

// TestZhihuParseScanInfoLoginStatus 校验 login_status / access_token / userId 等兼容字段也能判成功。
func TestZhihuParseScanInfoLoginStatus(t *testing.T) {
	cases := []struct {
		body       string
		wantStatus string
	}{
		{`{"login_status":"CONFIRMED"}`, "success"},
		{`{"login_status":"EXPIRED"}`, "expired"},
		{`{"access_token":"tok"}`, "success"},
		{`{"user_id":12345}`, "success"},
		{`{"success":true}`, "success"},
		{`{}`, "not_scanned"},
	}
	for _, tc := range cases {
		status, _, _ := parseZhihuScanInfo([]byte(tc.body))
		require.Equal(t, tc.wantStatus, status, "body=%s", tc.body)
	}
}

// TestZhihuParseCookieString 校验 cookie 串解析与拼接（z_c0/d_c0/_xsrf 优先在前）。
func TestZhihuParseCookieString(t *testing.T) {
	m := parseCookieString("z_c0=abc; d_c0=def; foo=bar")
	require.Equal(t, "abc", m["z_c0"])
	require.Equal(t, "def", m["d_c0"])
	require.Equal(t, "bar", m["foo"])

	joined := joinZhihuCookie(m)
	require.Contains(t, joined, "z_c0=abc")
	require.Contains(t, joined, "d_c0=def")
}

// TestZhihuParseRiskControl 校验 403 风控响应能抽出 message 与安全验证跳转地址。
func TestZhihuParseRiskControl(t *testing.T) {
	body := `{"error":{"need_login":true,"redirect":"https://www.zhihu.com/account/unhuman?type=S6E3V1","code":40352,"message":"系统监测到您的网络环境存在异常"}}`
	msg, redirect := parseZhihuRiskControl([]byte(body))
	require.Contains(t, msg, "网络环境存在异常")
	require.Contains(t, redirect, "/account/unhuman")
}
