package handler

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

func TestRewriteVerifyLocation(t *testing.T) {
	const (
		origin = "https://www.zhihu.com"
		prefix = "/api/plugin-login-verify/tok"
	)
	cases := []struct {
		location string
		want     string
		ok       bool
	}{
		{"", "", true},
		{"https://www.zhihu.com/account/unhuman?type=unhuman&need_login=true", prefix + "/account/unhuman?type=unhuman&need_login=true", true},
		{"http://www.zhihu.com/account/unhuman", prefix + "/account/unhuman", true},
		{"//www.zhihu.com/signin#top", prefix + "/signin#top", true},
		{"/account/unhuman", prefix + "/account/unhuman", true},
		{"https://www.zhihu.com", prefix + "/", true},
		// 站外 / 伪装同源后缀 / 用户信息 / 非常规 scheme 一律拒绝。
		{"https://evil.example/steal", "", false},
		{"https://www.zhihu.com.evil.example/steal", "", false},
		{"http://evil.example/www.zhihu.com", "", false},
		{"https://user:pass@www.zhihu.com/", "", false},
		{"javascript:alert(1)", "", false},
		{"//evil.example/steal", "", false},
	}
	for _, tc := range cases {
		got, ok := rewriteVerifyLocation(tc.location, origin, prefix)
		require.Equal(t, tc.ok, ok, "location=%q", tc.location)
		require.Equal(t, tc.want, got, "location=%q", tc.location)
	}
}

func TestRewriteVerifyBodyURLs(t *testing.T) {
	const (
		origin = "https://www.zhihu.com"
		prefix = "/api/plugin-login-verify/tok"
	)
	body := []byte(`<script>window.location.replace('http://www.zhihu.com/account/unhuman?type=unhuman')</script>` +
		`<a href="https://www.zhihu.com/signin">登录</a>` +
		`<img src="//www.zhihu.com/img/logo.png">` +
		`<a href="https://evil.example/steal">站外</a>`)
	out := string(rewriteVerifyBodyURLs(body, prefix, origin))
	require.Contains(t, out, `window.location.replace('`+prefix+`/account/unhuman?type=unhuman')`)
	require.Contains(t, out, `href="`+prefix+`/signin"`)
	require.Contains(t, out, `src="`+prefix+`/img/logo.png"`)
	require.Contains(t, out, `href="https://evil.example/steal"`)
	require.NotContains(t, out, "www.zhihu.com")
	// 上游 HTML 没有 http-equiv refresh 时原样返回可解析内容。
	require.Contains(t, string(rewriteVerifyBodyURLs(body, prefix, "")), "www.zhihu.com")

	// 根相对资源/导航、srcset、CSS url()、裸 origin 与 meta refresh 都留在代理前缀下；
	// 协议相对地址与站外域名保持原样，不生成 prefix.evil.example。
	rich := []byte(`<link rel="stylesheet" href="/static/app.css">` +
		`<script src=/js/app.js></script>` +
		`<img src="/img/a.png" srcset="/img/a.png 1x, /img/a@2x.png 2x">` +
		`<div style="background:url('/img/bg.png')"></div>` +
		`<form action="/api/submit"></form><iframe src="//cdn.example/frame"></iframe>` +
		`<meta http-equiv="refresh" content="0;url=/account/unhuman">` +
		`<base href="https://www.zhihu.com">` +
		`<a href="//www.zhihu.com/top">top</a>` +
		`<a href="https://www.zhihu.com.evil.example/x">evil-suffix</a>`)
	got := string(rewriteVerifyBodyURLs(rich, prefix, origin))
	require.Contains(t, got, `href="`+prefix+`/static/app.css"`)
	require.Contains(t, got, `src=`+prefix+`/js/app.js`)
	require.Contains(t, got, `src="`+prefix+`/img/a.png"`)
	require.Contains(t, got, `srcset="`+prefix+`/img/a.png 1x, `+prefix+`/img/a@2x.png 2x"`)
	require.Contains(t, got, `url('`+prefix+`/img/bg.png')`)
	require.Contains(t, got, `action="`+prefix+`/api/submit"`)
	require.Contains(t, got, `src="//cdn.example/frame"`)
	require.Contains(t, got, `url=`+prefix+`/account/unhuman`)
	require.Contains(t, got, `href="`+prefix+`/"`)
	require.Contains(t, got, `href="`+prefix+`/top"`)
	require.Contains(t, got, `href="https://www.zhihu.com.evil.example/x"`)
	require.NotContains(t, got, prefix+prefix, "已改写的地址不能再被二次加前缀")
	// CSS 响应同源改写。
	css := string(rewriteVerifyBodyURLs([]byte(`body{background:url(/static/bg.png)} a{background:url(https://www.zhihu.com/i.png)}`), prefix, origin))
	require.Contains(t, css, `url(`+prefix+`/static/bg.png)`)
	require.Contains(t, css, `url(`+prefix+`/i.png)`)
}

func TestInjectPluginVerifyScriptPatchesLocationAndPostsToken(t *testing.T) {
	body := []byte(`<html><head><meta charset="utf-8"></head><body>ok</body></html>`)
	out := string(injectPluginVerifyScript(body, "/api/plugin-login-verify/tok", "tok", "https://www.zhihu.com", "/account/unhuman?type=unhuman", []string{"验证成功"}))
	require.Contains(t, out, "Location.prototype.replace")
	require.Contains(t, out, "Element.prototype.setAttribute")
	require.Contains(t, out, "MutationObserver")
	require.Contains(t, out, `PP(window.HTMLImageElement, "src")`)
	require.Contains(t, out, "Object.defineProperty(window, \"localStorage\"")
	require.Contains(t, out, "Object.getOwnPropertyDescriptor(DC, \"cookie\")")
	require.Contains(t, out, "CP.slice(P.length)")
	require.Contains(t, out, `E = "/account/unhuman?type=unhuman"`)
	require.Contains(t, out, "history.replaceState(history.state, \"\", EN + location.hash)")
	require.NotContains(t, out, "var HP = history.pushState")
	require.Contains(t, out, "Location.prototype.assign")
	require.Contains(t, out, `"krss-login-verified"`)
	require.Contains(t, out, `T = "tok"`)
	// 注入脚本必须在 <head> 之后、页面原有脚本之前执行。
	require.Less(t, strings.Index(out, "<head>"), strings.Index(out, "Location.prototype.replace"))
	require.Less(t, strings.Index(out, "Location.prototype.replace"), strings.Index(out, "<meta charset"))
	// token 中的特殊字符不会破坏脚本字面量。
	escaped := string(injectPluginVerifyScript(body, "/p", `x"</script>`, "https://www.zhihu.com", "/", nil))
	require.NotContains(t, escaped, `T="x"</script>"`)
	require.Contains(t, escaped, `\u003c/script\u003e`)
}

func TestWriteVerifyProxyResponseSetsSandboxCSPAndRewritesLocation(t *testing.T) {
	e := echo.New()
	req := httptest.NewRequest(http.MethodGet, "/api/plugin-login-verify/tok", nil)
	rec := httptest.NewRecorder()
	c := e.NewContext(req, rec)
	err := writeVerifyProxyResponse(c, "tok", &service.PluginLoginVerifyProxyResponse{
		Status:   http.StatusFound,
		Origin:   "https://www.zhihu.com",
		Location: "https://www.zhihu.com/account/unhuman?type=unhuman",
	})
	require.NoError(t, err)
	require.Equal(t, "sandbox allow-scripts allow-forms allow-popups; frame-ancestors 'self'", rec.Header().Get("Content-Security-Policy"))
	require.Equal(t, "/api/plugin-login-verify/tok/account/unhuman?type=unhuman", rec.Header().Get("Location"))
	require.Equal(t, "no-referrer", rec.Header().Get("Referrer-Policy"))
}

func TestLoginVerifyErrorPageSetsSandboxCSP(t *testing.T) {
	e := echo.New()
	req := httptest.NewRequest(http.MethodGet, "/api/plugin-login-verify/tok", nil)
	rec := httptest.NewRecorder()
	c := e.NewContext(req, rec)
	require.NoError(t, loginVerifyErrorPage(c, http.StatusBadGateway, "失败"))
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.Equal(t, "sandbox allow-scripts allow-forms allow-popups; frame-ancestors 'self'", rec.Header().Get("Content-Security-Policy"))
	require.Equal(t, "no-referrer", rec.Header().Get("Referrer-Policy"))
}

func TestWriteVerifyProxyResponseBlocksOffOriginLocation(t *testing.T) {
	e := echo.New()
	req := httptest.NewRequest(http.MethodGet, "/api/plugin-login-verify/tok", nil)
	rec := httptest.NewRecorder()
	c := e.NewContext(req, rec)
	err := writeVerifyProxyResponse(c, "tok", &service.PluginLoginVerifyProxyResponse{
		Status:   http.StatusFound,
		Origin:   "https://www.zhihu.com",
		Location: "https://evil.example/steal",
	})
	require.NoError(t, err)
	require.Equal(t, http.StatusBadGateway, rec.Code)
	require.Empty(t, rec.Header().Get("Location"))
	require.Contains(t, rec.Body.String(), "站外")
}

func TestSetVerifyCORSHeadersForSandboxOrigin(t *testing.T) {
	e := echo.New()
	req := httptest.NewRequest(http.MethodOptions, "/api/plugin-login-verify/tok/udid", nil)
	req.Header.Set("Origin", "null")
	req.Header.Set("Access-Control-Request-Headers", "x-zse-93,x-zse-96")
	rec := httptest.NewRecorder()
	c := e.NewContext(req, rec)

	setVerifyCORSHeaders(c)

	require.Equal(t, "null", rec.Header().Get("Access-Control-Allow-Origin"))
	require.Equal(t, "true", rec.Header().Get("Access-Control-Allow-Credentials"))
	require.Contains(t, rec.Header().Values("Vary"), "Origin")
	require.Equal(t, "x-zse-93,x-zse-96", rec.Header().Get("Access-Control-Allow-Headers"))

	req2 := httptest.NewRequest(http.MethodGet, "/api/plugin-login-verify/tok", nil)
	rec2 := httptest.NewRecorder()
	setVerifyCORSHeaders(e.NewContext(req2, rec2))
	require.Equal(t, "*", rec2.Header().Get("Access-Control-Allow-Origin"))
	require.Empty(t, rec2.Header().Get("Access-Control-Allow-Credentials"))
}

func TestRewriteVerifyJSONBodyURLs(t *testing.T) {
	const prefix = "/api/plugin-login-verify/tok"
	in := []byte(`{"error":{"need_login":true,"redirect":"https:\/\/www.zhihu.com\/account\/unhuman?type=S6E3V1&need_login=true&session=abc&from=anticrawl","path":"/api/v4/search/preset_words","other":"https://example.com/x"}}`)
	out := rewriteVerifyJSONBody(in, prefix, "https://www.zhihu.com")
	var decoded struct {
		Error struct {
			Redirect string `json:"redirect"`
			Path     string `json:"path"`
			Other    string `json:"other"`
		} `json:"error"`
	}
	require.NoError(t, json.Unmarshal(out, &decoded))
	require.Equal(t, prefix+"/account/unhuman?type=S6E3V1&need_login=true&session=abc&from=anticrawl", decoded.Error.Redirect)
	require.Equal(t, prefix+"/api/v4/search/preset_words", decoded.Error.Path)
	require.Equal(t, "https://example.com/x", decoded.Error.Other)
	require.Equal(t, prefix+"/already?x=1", rewriteVerifyJSONString(prefix+"/already?x=1", prefix, "https://www.zhihu.com"))
	require.Equal(t, "https://www.zhihu.com.evil.test/a", rewriteVerifyJSONString("https://www.zhihu.com.evil.test/a", prefix, "https://www.zhihu.com"))
}

func TestVerifyProxyAllowedOriginsRewriting(t *testing.T) {
	const (
		prefix  = "/api/plugin-login-verify/tok"
		main    = "https://www.zhihu.com"
		captcha = "https://captcha.zhihu.com"
	)
	om := newVerifyProxyOrigins(prefix, main, []string{captcha})

	// 验证页子域（captcha）的 JSON 需改写到 /_o/1 前缀；根相对地址必须输出宿主绝对地址，
	// 否则上游 JS 的 new URL(str) 校验会失败。
	in := []byte(`{"script":["https://captcha.zhihu.com/load.js","/api/v1/captcha/js?appId=1"],"redirect":"https://www.zhihu.com/account/unhuman"}`)
	out := rewriteVerifyJSONBodyFor(in, prefix, om, captcha, "http://127.0.0.1:15530")
	var decoded struct {
		Script   []string `json:"script"`
		Redirect string   `json:"redirect"`
	}
	require.NoError(t, json.Unmarshal(out, &decoded))
	require.Equal(t, "http://127.0.0.1:15530"+prefix+"/_o/1/load.js", decoded.Script[0])
	require.Equal(t, "http://127.0.0.1:15530"+prefix+"/_o/1/api/v1/captcha/js?appId=1", decoded.Script[1])
	require.Equal(t, "http://127.0.0.1:15530"+prefix+"/account/unhuman", decoded.Redirect)

	loc, ok := rewriteVerifyLocationFor("/account/unhuman", prefix, om, captcha)
	require.True(t, ok)
	require.Equal(t, prefix+"/_o/1/account/unhuman", loc)
	loc, ok = rewriteVerifyLocationFor("https://www.zhihu.com/signin", prefix, om, captcha)
	require.True(t, ok)
	require.Equal(t, prefix+"/signin", loc)
	_, ok = rewriteVerifyLocationFor("https://evil.example/x", prefix, om, captcha)
	require.False(t, ok)

	body := string(rewriteVerifyBodyURLsFor([]byte(`<script src="https://captcha.zhihu.com/load.js"></script><a href="/account/unhuman"></a>`), prefix, om, captcha))
	require.Contains(t, body, `src="`+prefix+`/_o/1/load.js"`)
	require.Contains(t, body, `href="`+prefix+`/_o/1/account/unhuman"`)

	html := string(injectPluginVerifyScript([]byte(`<html><head></head></html>`), prefix, "tok", main, "/account/unhuman", nil, captcha))
	require.Contains(t, html, `"https://captcha.zhihu.com"`)
	require.Contains(t, html, `ORIGB.push(oi === 0 ? P : P + "/_o/" + oi)`)
}

func TestNormalizeVerifyContentTypeForCaptchaScript(t *testing.T) {
	jsBody := []byte("\n\n!function(n){n.ZS_CAP=n.ZS_CAP||{};}();")
	require.Equal(t, "application/javascript; charset=utf-8", normalizeVerifyContentType("text/plain", jsBody))
	require.Equal(t, "application/javascript; charset=utf-8", normalizeVerifyContentType("", jsBody))
	require.Equal(t, "application/javascript; charset=utf-8", normalizeVerifyContentType("text/javascript", jsBody))
	require.Equal(t, "text/html; charset=utf-8", normalizeVerifyContentType("text/html; charset=utf-8", []byte("<html></html>")))
	require.Equal(t, "application/json", normalizeVerifyContentType("application/json", []byte(`{"a":1}`)))
	require.Equal(t, "text/plain", normalizeVerifyContentType("text/plain", []byte("hello")))
}
