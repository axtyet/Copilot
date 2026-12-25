package service

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestZhihuLogin_ProxyVerifyAndResumeReusesSession(t *testing.T) {
	var mu sync.Mutex
	var qrCalls int
	seenAppealBody := ""
	seenVerifyCookieOnAppeal := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/signin":
			http.SetCookie(w, &http.Cookie{Name: "_xsrf", Value: "xsrf-1", Path: "/"})
			_, _ = io.WriteString(w, "<html></html>")
		case r.URL.Path == "/udid" || strings.HasPrefix(r.URL.Path, "/api/v3/oauth/captcha/v2"):
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{}`)
		case r.URL.Path == "/api/v3/account/api/login/qrcode":
			mu.Lock()
			qrCalls++
			idx := qrCalls
			mu.Unlock()
			token := "qr-one"
			if idx > 1 {
				token = "qr-two"
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"link":"https://www.zhihu.com/account/scan/login/`+token+`","token":"`+token+`"}`)
		case strings.HasSuffix(r.URL.Path, "/scan_info"):
			cookie, _ := r.Cookie("verified")
			if cookie == nil || cookie.Value != "1" {
				w.Header().Set("Content-Type", "application/json")
				w.WriteHeader(http.StatusForbidden)
				_, _ = io.WriteString(w, `{"error":{"code":40352,"message":"系统监测到您的网络环境存在异常","redirect":"https://www.zhihu.com/account/unhuman?type=S6E3V1&need_login=true&from=anticrawl","need_login":false}}`)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"logged_in":true,"z_c0":"z-c0-value"}`)
		case r.URL.Path == "/api/v4/anticrawl/new_captcha_appeal":
			c, _ := r.Cookie("verified")
			mu.Lock()
			seenVerifyCookieOnAppeal = c != nil && c.Value == "1"
			body, _ := io.ReadAll(r.Body)
			seenAppealBody = string(body)
			mu.Unlock()
			http.SetCookie(w, &http.Cookie{Name: "verified", Value: "1", Path: "/"})
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"success":true}`)
		case r.URL.Path == "/account/unhuman":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = io.WriteString(w, `<html><head><title>安全验证</title></head><body><button>开始验证</button></body></html>`)
		case r.URL.Path == "/" || r.URL.Path == "/api/v4/me":
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"ok":true}`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	ctx := context.Background()
	svc := NewZhihuLoginService(nil).WithBase(srv.URL)
	link, key, image, err := svc.CreateQRCode(ctx)
	require.NoError(t, err)
	require.Contains(t, link, "qr-one")
	require.Equal(t, "qr-one", key)
	require.Contains(t, image, "data:image/png;base64,")

	// 第一次轮询命中风控：返回 risk_control 与原校验跳转地址。
	status, _, msg, redirect, err := svc.PollQRCode(ctx, key)
	require.NoError(t, err)
	require.Equal(t, "risk_control", status)
	require.Contains(t, msg, "网络环境")
	require.Contains(t, redirect, "/account/unhuman")

	// 通过代理打开验证页，返回的 HTML 注入同源代理前缀与验证成功通知脚本。
	pageResp, err := svc.ProxyVerify(ctx, key, http.MethodGet, "/account/unhuman?type=S6E3V1", nil, http.Header{})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, pageResp.Status)
	injected := string(InjectZhihuVerifyPage(pageResp.Body, key))
	require.Contains(t, injected, `/zhihu-verify-proxy/qr-one`)
	require.Contains(t, injected, `krss-zhihu-verified`)
	// 初始风控提示里含有「在您验证完成前」，不能把「验证完成」当成成功标志，否则 iframe 一加载就会误触发续扫。
	require.Contains(t, injected, `验证成功`)
	require.NotContains(t, injected, `验证完成`)
	require.Less(t, strings.Index(injected, `<script>`), strings.Index(injected, `<title>`))

	// 验证提交经代理走同一会话 jar，Set-Cookie 落到 jar 里供后续续扫使用。
	headers := http.Header{}
	headers.Set("Content-Type", "application/json")
	headers.Set("x-xsrftoken", "xsrf-1")
	appealResp, err := svc.ProxyVerify(ctx, key, http.MethodPost, "/api/v4/anticrawl/new_captcha_appeal?session=abc", []byte(`{"captcha":"ok"}`), headers)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, appealResp.Status)
	mu.Lock()
	require.Equal(t, `{"captcha":"ok"}`, seenAppealBody)
	require.Equal(t, "xsrf-1", headers.Get("x-xsrftoken"))
	require.False(t, seenVerifyCookieOnAppeal)
	mu.Unlock()

	// 完成验证后用旧 key 续扫：复用同一 jar 与 client，拿到新 token。
	_, newKey, newImage, err := svc.ResumeQRCode(ctx, key)
	require.NoError(t, err)
	require.Equal(t, "qr-two", newKey)
	require.Contains(t, newImage, "data:image/png;base64,")

	// 旧 token 立即失效，新 token 沿用已验证 cookie：不再触发风控，能直接走到 success。
	status, _, _, _, err = svc.PollQRCode(ctx, key)
	require.NoError(t, err)
	require.Equal(t, "expired", status)
	status, cookie, _, _, err := svc.PollQRCode(ctx, newKey)
	require.NoError(t, err)
	require.Equal(t, "success", status)
	require.Contains(t, cookie, "z_c0=z-c0-value")
}

func TestZhihuVerifyPathAllowed(t *testing.T) {
	require.True(t, zhihuVerifyPathAllowed("/account/unhuman?type=S6E3V1"))
	require.True(t, zhihuVerifyPathAllowed("/api/v4/anticrawl/new_captcha_appeal?session=x"))
	require.True(t, zhihuVerifyPathAllowed("/antispam/captcha"))
	require.False(t, zhihuVerifyPathAllowed("/"))
	require.False(t, zhihuVerifyPathAllowed("//evil.com/api"))
	require.False(t, zhihuVerifyPathAllowed("https://evil.com/account/unhuman"))
	require.False(t, zhihuVerifyPathAllowed("/api/../account/unhuman"))
	require.False(t, zhihuVerifyPathAllowed("/evil"))
}
