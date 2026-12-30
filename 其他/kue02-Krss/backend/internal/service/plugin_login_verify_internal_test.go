package service

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
)

type internalVerifyTestAction struct{ id string }

func (a *internalVerifyTestAction) ID() string                                          { return a.id }
func (a *internalVerifyTestAction) Label() string                                       { return a.id }
func (a *internalVerifyTestAction) Fields() []plugin.Field                              { return nil }
func (a *internalVerifyTestAction) Execute(context.Context, plugin.ActionRequest) error { return nil }
func (a *internalVerifyTestAction) Invoke(context.Context, plugin.InvokeRequest) (plugin.InvokeResult, error) {
	payload, _ := json.Marshal(map[string]any{
		"status":      200,
		"contentType": "text/html; charset=utf-8",
		"body":        "<html><body>ok</body></html>",
	})
	return plugin.InvokeResult{Kind: "loginVerifyResponse", Payload: payload}, nil
}

type internalVerifyTestPlugin struct {
	meta    plugin.Meta
	actions []plugin.Action
}

func (p *internalVerifyTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *internalVerifyTestPlugin) Actions() []plugin.Action                   { return p.actions }
func (p *internalVerifyTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *internalVerifyTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *internalVerifyTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func newInternalVerifyService(t *testing.T) (*pluginService, *plugin.Registry, PluginLoginVerifyDescriptor) {
	t.Helper()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&internalVerifyTestPlugin{
		meta: plugin.Meta{ID: "zhihu-comments", Name: "zhihu-comments", Builtin: true, CredentialSites: []string{"zhihu"}},
		actions: []plugin.Action{
			&internalVerifyTestAction{id: "login.verify"},
			&internalVerifyTestAction{id: "login.resume"},
		},
	}))
	svc, ok := NewPluginService(reg, nil, nil).(*pluginService)
	require.True(t, ok)
	return svc, reg, PluginLoginVerifyDescriptor{
		ActionID:            "login.verify",
		ResumeActionID:      "login.resume",
		Params:              map[string]any{"qrcodeKey": "qr-key-1"},
		Origin:              "https://www.zhihu.com",
		EntryPath:           "/account/unhuman?type=S6E3V1",
		AllowedPathPrefixes: []string{"/account/", "/api/"},
	}
}

func TestProxyLoginVerifyDisabledPluginAndExpiredSession(t *testing.T) {
	ctx := context.Background()
	svc, reg, desc := newInternalVerifyService(t)
	info, err := svc.CreateLoginVerifySession(ctx, "zhihu-comments", desc)
	require.NoError(t, err)

	require.True(t, reg.SetEnabled("zhihu-comments", false))
	_, err = svc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "", nil, nil)
	require.ErrorIs(t, err, ErrPluginDisabled)
	require.True(t, reg.SetEnabled("zhihu-comments", true))
	_, err = svc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "", nil, nil)
	require.NoError(t, err)

	// 过期会话在下一次代理请求时立即失效，即使插件仍启用。
	svc.verifyMu.Lock()
	svc.verifySessions[info.Token].expiresAt = time.Now().Add(-time.Minute)
	svc.verifyMu.Unlock()
	_, err = svc.ProxyLoginVerify(ctx, info.Token, http.MethodGet, "", nil, nil)
	require.ErrorIs(t, err, ErrPluginLoginVerifySessionExpired)
}

func TestCreateLoginVerifySessionEvictsOldestAtCap(t *testing.T) {
	ctx := context.Background()
	svc, _, desc := newInternalVerifyService(t)
	var firstToken string
	for i := 0; i < pluginLoginVerifyMaxActive; i++ {
		info, err := svc.CreateLoginVerifySession(ctx, "zhihu-comments", desc)
		require.NoError(t, err)
		if i == 0 {
			firstToken = info.Token
		}
	}
	_, ok := svc.lookupLoginVerifySession(firstToken)
	require.True(t, ok)

	latest, err := svc.CreateLoginVerifySession(ctx, "zhihu-comments", desc)
	require.NoError(t, err)
	_, ok = svc.lookupLoginVerifySession(firstToken)
	require.False(t, ok, "超出上限时应淘汰最早过期的会话")
	_, ok = svc.lookupLoginVerifySession(latest.Token)
	require.True(t, ok)
}
