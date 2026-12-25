package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

func TestBilibiliLoginQRCodeAndPoll(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/x/passport-login/web/qrcode/generate", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{
				"url":        "https://account.bilibili.com/h5/account-h5/auth/scan-web?qrcode_key=key-1",
				"qrcode_key": "key-1",
			},
		})
	})
	mux.HandleFunc("/x/passport-login/web/qrcode/poll", func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "key-1", r.URL.Query().Get("qrcode_key"))
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{
				"code": 0,
				"url":  "https://www.bilibili.com/?SESSDATA=sess%2C1%2Cabc&bili_jct=jct123&DedeUserID=42&DedeUserID__ckMd5=md5&sid=sid1",
			},
		})
	})
	server := httptest.NewServer(mux)
	defer server.Close()

	svc := service.NewBilibiliLoginService(nil).WithPassportBase(server.URL)
	qr, err := svc.CreateQRCode(context.Background())
	require.NoError(t, err)
	require.Equal(t, "key-1", qr.Key)
	require.Contains(t, qr.Image, "data:image/png;base64,")

	status, err := svc.PollQRCode(context.Background(), "key-1")
	require.NoError(t, err)
	require.Equal(t, "success", status.Status)
	require.Equal(t, "SESSDATA=sess,1,abc; bili_jct=jct123; DedeUserID=42; DedeUserID__ckMd5=md5; sid=sid1", status.Cookie)
}

// TestBilibiliLoginPollSuccessViaSetCookie 覆盖「登录成功但 token 只在 Set-Cookie 里、
// data.url 不带 query」的返回，必须仍能拼出完整 Cookie（否则前端会「扫码后状态获取失败」）。
func TestBilibiliLoginPollSuccessViaSetCookie(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.SetCookie(w, &http.Cookie{Name: "SESSDATA", Value: "sess-x"})
		http.SetCookie(w, &http.Cookie{Name: "bili_jct", Value: "jct-x"})
		http.SetCookie(w, &http.Cookie{Name: "DedeUserID", Value: "99"})
		http.SetCookie(w, &http.Cookie{Name: "buvid3", Value: "ignored"})
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{"code": 0, "url": ""},
		})
	}))
	defer server.Close()

	svc := service.NewBilibiliLoginService(nil).WithPassportBase(server.URL)
	status, err := svc.PollQRCode(context.Background(), "key-1")
	require.NoError(t, err)
	require.Equal(t, "success", status.Status)
	require.Equal(t, "SESSDATA=sess-x; bili_jct=jct-x; DedeUserID=99", status.Cookie)
}

// TestBilibiliLoginPollCookiePriority 校验 url 与 Set-Cookie 同时出现时 url 优先、Set-Cookie 只补缺。
func TestBilibiliLoginPollCookiePriority(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.SetCookie(w, &http.Cookie{Name: "SESSDATA", Value: "setv"})
		http.SetCookie(w, &http.Cookie{Name: "bili_jct", Value: "jct-x"})
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{"code": 0, "url": "https://www.bilibili.com/?SESSDATA=urlv&DedeUserID=42"},
		})
	}))
	defer server.Close()

	svc := service.NewBilibiliLoginService(nil).WithPassportBase(server.URL)
	status, err := svc.PollQRCode(context.Background(), "key-1")
	require.NoError(t, err)
	require.Equal(t, "success", status.Status)
	require.Equal(t, "SESSDATA=urlv; bili_jct=jct-x; DedeUserID=42", status.Cookie)
}

// TestBilibiliLoginPollHTTPError 非 2xx 响应应返回可判定的 ErrBilibiliLoginFailed。
func TestBilibiliLoginPollHTTPError(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	defer server.Close()

	svc := service.NewBilibiliLoginService(nil).WithPassportBase(server.URL)
	_, err := svc.PollQRCode(context.Background(), "key-1")
	require.ErrorIs(t, err, service.ErrBilibiliLoginFailed)
}

func TestBilibiliLoginPollExpired(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{"code": 86038, "message": "二维码已过期"},
		})
	}))
	defer server.Close()

	svc := service.NewBilibiliLoginService(nil).WithPassportBase(server.URL)
	status, err := svc.PollQRCode(context.Background(), "key-1")
	require.NoError(t, err)
	require.Equal(t, "expired", status.Status)
}
