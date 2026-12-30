package service_test

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

type invokableTestAction struct {
	id  string
	inv func(context.Context, plugin.InvokeRequest) (plugin.InvokeResult, error)
}

func (a *invokableTestAction) ID() string                                          { return a.id }
func (a *invokableTestAction) Label() string                                       { return a.id }
func (a *invokableTestAction) Fields() []plugin.Field                              { return nil }
func (a *invokableTestAction) Execute(context.Context, plugin.ActionRequest) error { return nil }
func (a *invokableTestAction) Invoke(ctx context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	return a.inv(ctx, req)
}

type multiActionTestPlugin struct {
	meta    plugin.Meta
	actions []plugin.Action
}

func (p *multiActionTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *multiActionTestPlugin) Actions() []plugin.Action                   { return p.actions }
func (p *multiActionTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *multiActionTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *multiActionTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func TestPluginLoginVerifySessionAndProxy(t *testing.T) {
	ctx := context.Background()
	var verifyReq plugin.InvokeRequest
	var resumeReq plugin.InvokeRequest
	verifyAction := &invokableTestAction{id: "login.verify", inv: func(_ context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
		verifyReq = req
		payload, _ := json.Marshal(map[string]any{
			"status":      200,
			"contentType": "text/html; charset=utf-8",
			"body":        "<html><head></head><body>请完成验证</body></html>",
		})
		return plugin.InvokeResult{Kind: "loginVerifyResponse", Payload: payload}, nil
	}}
	resumeAction := &invokableTestAction{id: "login.resume", inv: func(_ context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
		resumeReq = req
		payload, _ := json.Marshal(map[string]any{"status": "not_scanned", "session": map[string]any{"actionId": "login.poll"}})
		return plugin.InvokeResult{Kind: "qr", Payload: payload}, nil
	}}
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&multiActionTestPlugin{
		meta:    plugin.Meta{ID: "zhihu-comments", Name: "zhihu-comments", Builtin: true, CredentialSites: []string{"zhihu"}},
		actions: []plugin.Action{verifyAction, resumeAction},
	}))
	stub := newSettingsStub()
	svc := service.NewPluginService(reg, newFakePluginRepo(), stub)
	verifySvc, ok := svc.(service.PluginLoginVerifyService)
	require.True(t, ok)

	desc := service.PluginLoginVerifyDescriptor{
		ActionID:            "login.verify",
		ResumeActionID:      "login.resume",
		Params:              map[string]any{"qrcodeKey": "qr-key-1"},
		Origin:              "https://www.zhihu.com",
		AllowedOrigins:      []string{"https://captcha.zhihu.com"},
		EntryPath:           "/account/unhuman?type=S6E3V1",
		AllowedPathPrefixes: []string{"/account/", "/api/"},
		SuccessTexts:        []string{"验证成功"},
		Lang:                "zh",
	}
	info, err := verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", desc)
	require.NoError(t, err)
	require.NotEmpty(t, info.Token)
	require.Equal(t, "/api/plugin-login-verify/"+info.Token, info.URL)
	require.False(t, info.ExpiresAt.IsZero())

	// 初始页面请求：传入空路径取 entryPath；Cookie/Authorization 不转发。
	headers := http.Header{}
	headers.Set("Cookie", "secret=1")
	headers.Set("Authorization", "Bearer jwt")
	headers.Set("Accept", "text/html")
	headers.Set("X-Zse-96", "sig")
	resp, err := verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "", headers, nil)
	require.NoError(t, err)
	require.Equal(t, 200, resp.Status)
	require.Contains(t, string(resp.Body), "请完成验证")
	require.Equal(t, []string{"验证成功"}, resp.SuccessTexts)

	reqMap, ok := verifyReq.Params["request"].(map[string]any)
	require.True(t, ok)
	require.Equal(t, "https://www.zhihu.com/account/unhuman?type=S6E3V1", reqMap["url"])
	require.Equal(t, "GET", reqMap["method"])
	require.Equal(t, "qr-key-1", verifyReq.Params["qrcodeKey"])
	sentHeaders, ok := reqMap["headers"].(map[string]string)
	require.True(t, ok)
	require.Equal(t, "text/html", sentHeaders["accept"])
	require.Equal(t, "sig", sentHeaders["x-zse-96"])
	require.NotContains(t, sentHeaders, "cookie")
	require.NotContains(t, sentHeaders, "authorization")

	// 路径前缀约束：/account/、/api/ 放行，其它路径拒绝。
	body := []byte(`{"a":1}`)
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodPost, "/api/v4/unhuman?x=1", http.Header{"Content-Type": []string{"application/json"}}, body)
	require.NoError(t, err)
	reqMap = verifyReq.Params["request"].(map[string]any)
	require.Equal(t, "POST", reqMap["method"])
	require.Equal(t, base64.StdEncoding.EncodeToString(body), reqMap["bodyBase64"])
	// 允许的同站子域走 /_o/<i> 映射；请求 URL 用子域实际源，越界下标拒绝。
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodPost, "/_o/1/api/v1/captcha?x=1", nil, body)
	require.NoError(t, err)
	reqMap = verifyReq.Params["request"].(map[string]any)
	require.Equal(t, "https://captcha.zhihu.com/api/v1/captcha?x=1", reqMap["url"])
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/_o/2/api/v1/captcha", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/_o/1/evil", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)
	// 查询串里合法的 %2F（上游常把回调 URL 编进 query）允许，路径里的编码斜杠仍拒绝。
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/api/v4/unhuman?next=https%2F%2Fwww.zhihu.com", nil, nil)
	require.NoError(t, err)
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/evil/path", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "//evil.com/x", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)

	// 未知 / 过期会话。
	_, err = verifySvc.ProxyLoginVerify(ctx, "nope", http.MethodGet, "/", nil, nil)
	require.ErrorIs(t, err, service.ErrPluginLoginVerifySessionExpired)

	// 编码后的路径穿越/编码斜杠也拒绝。
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/api/%2e%2e/evil", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "/api%2fevil", nil, nil)
	require.ErrorIs(t, err, service.ErrInvalid)
	// 续扫动作只认会话 token，动作与参数取会话描述（客户端不能临时换 actionId）。
	result, err := verifySvc.ResumeLoginVerify(ctx, "zhihu-comments", info.Token)
	require.NoError(t, err)
	require.Equal(t, "qr", result.Kind)
	require.Equal(t, "qr-key-1", resumeReq.Params["qrcodeKey"])
	_, err = verifySvc.ResumeLoginVerify(ctx, "zhihu-comments", "bad-token")
	require.ErrorIs(t, err, service.ErrPluginLoginVerifySessionExpired)
	// 描述里引用了插件不存在的动作 → 创建会话时直接拒绝。
	_, err = verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", service.PluginLoginVerifyDescriptor{
		ActionID: "no.such.verify", ResumeActionID: "login.resume", Origin: "https://www.zhihu.com",
	})
	require.ErrorIs(t, err, service.ErrPluginActionNotFound)

	// 参数校验。
	_, err = verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", service.PluginLoginVerifyDescriptor{ActionID: "a", ResumeActionID: "b", Origin: "javascript:alert(1)"})
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", service.PluginLoginVerifyDescriptor{ActionID: "a", ResumeActionID: "b", Origin: "https://www.zhihu.com", EntryPath: "//evil.com"})
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", service.PluginLoginVerifyDescriptor{ActionID: "a", ResumeActionID: "b", Origin: "https://www.zhihu.com", AllowedPathPrefixes: []string{"/api/../x"}})
	require.ErrorIs(t, err, service.ErrInvalid)
	_, err = verifySvc.CreateLoginVerifySession(ctx, "zhihu-comments", service.PluginLoginVerifyDescriptor{ActionID: "a", ResumeActionID: "b", Origin: "https://www.zhihu.com", AllowedOrigins: []string{"https://captcha.zhihu.com/path"}})
	require.ErrorIs(t, err, service.ErrInvalid)
}
