package network

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/Noooste/azuretls-client"
	"github.com/stretchr/testify/require"
)

// azuretls 会话只能绑一套代理，所以建会话前必须按目标域名解析。
// 这组测试锁住：域名规则优先、显式直连、智能档按域记忆选腿。
func TestAzureProxyForURL(t *testing.T) {
	provider := &fakeRouteProvider{routes: map[string]string{
		"direct.example.com": "",
		"cdn.example.com":    "http://10.0.0.2:7890",
		"smart.example.com":  "smart:http://10.0.0.3:7890",
	}}
	factory := NewClientFactory(&fakeProxyProvider{url: "http://global:8080"}, &noopProvider{}).
		WithSourceProxy(provider)

	t.Run("规则直连", func(t *testing.T) {
		require.Equal(t, "", factory.azureProxyForURL(context.Background(), "https://direct.example.com/a", 0))
	})

	t.Run("规则独立节点", func(t *testing.T) {
		require.Equal(t, "http://10.0.0.2:7890", factory.azureProxyForURL(context.Background(), "https://cdn.example.com/a", 0))
	})

	t.Run("无规则回落全局", func(t *testing.T) {
		require.Equal(t, "http://global:8080", factory.azureProxyForURL(context.Background(), "https://other.example.com/a", 0))
	})

	t.Run("智能档记忆为代理", func(t *testing.T) {
		memory := &fakeMemory{store: map[string]string{"smart.example.com": "proxy"}}
		withMemory := NewClientFactory(&fakeProxyProvider{url: "http://global:8080"}, &noopProvider{}).
			WithSourceProxy(provider).WithDomainMemory(memory)
		require.Equal(t, "http://10.0.0.3:7890", withMemory.azureProxyForURL(context.Background(), "https://smart.example.com/a", 0))
	})

	t.Run("智能档记忆为直连", func(t *testing.T) {
		memory := &fakeMemory{store: map[string]string{"smart.example.com": "direct"}}
		withMemory := NewClientFactory(&fakeProxyProvider{url: "http://global:8080"}, &noopProvider{}).
			WithSourceProxy(provider).WithDomainMemory(memory)
		require.Equal(t, "", withMemory.azureProxyForURL(context.Background(), "https://smart.example.com/a", 0))
	})

	t.Run("智能档无记忆且直连不通则走代理", func(t *testing.T) {
		memory := &fakeMemory{store: map[string]string{}}
		withMemory := NewClientFactory(&fakeProxyProvider{url: "smart:http://10.0.0.3:7890"}, &noopProvider{}).
			WithDomainMemory(memory)
		// .invalid 一定解析/连接失败，短探测返回 false，应选代理腿。
		require.Equal(t, "http://10.0.0.3:7890", withMemory.azureProxyForURL(context.Background(), "https://no-such-host.invalid/a", 0))
	})

	t.Run("无效 URL 回落来源解析", func(t *testing.T) {
		require.Equal(t, "http://global:8080", factory.azureProxyForURL(context.Background(), "://bad", 0))
	})

	t.Run("无效 URL 遇智能档保守直连", func(t *testing.T) {
		smart := NewClientFactory(&fakeProxyProvider{url: "smart:http://10.0.0.3:7890"}, &noopProvider{})
		require.Equal(t, "", smart.azureProxyForURL(context.Background(), "://bad", 0))
	})
}

// 真实建一个 azuretls 会话打本地服务：全局代理配成死地址，域名规则标 127.0.0.1 直连；
// 请求能成功就证明域名规则确实在建会话时生效，而不是只测了字符串换算。
func TestNewAzureSessionForURL_DomainRuleBeatsGlobalProxy(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	}))
	defer server.Close()

	provider := &fakeRouteProvider{routes: map[string]string{"127.0.0.1": ""}}
	factory := NewClientFactory(&fakeProxyProvider{url: "http://127.0.0.1:1"}, &noopProvider{}).
		WithSourceProxy(provider)
	factory.ssrfGuardDisabledForTest = true // 本测试专验本地直连路由，跳过 SSRF 守卫

	session := factory.NewAzureSessionForURL(context.Background(), server.URL+"/x", 0, 3*time.Second)
	defer session.Close()

	resp, err := session.Do(&azuretls.Request{Method: http.MethodGet, Url: server.URL + "/x"})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.StatusCode)
}
