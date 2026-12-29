package service_test

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// K0 审查修复批 · P2-6 / P2-7 / P2-8：出网 SSRF 收口。
//
// 三个用例都走真实的 Fetch 全链路（checkTarget → 授权 → 拨号 → 重定向），不是直接调内部函数。

// publicIPResolver 假装任何主机名都解析到公网 IP —— 模拟「checkTarget 看到的是公网记录」。
func publicIPResolver(_ context.Context, _ string) ([]net.IPAddr, error) {
	return []net.IPAddr{{IP: net.ParseIP("93.184.216.34")}}, nil
}

// TestPluginNet_ReservedAndPrivateRangesBlocked（P2-7）：isBlockedIP 补的四段保留地址必须拦下，
// 原先已覆盖的 loopback / link-local / RFC1918 / ULA / IPv4-mapped 不回归，紧邻的合法地址不被误伤。
func TestPluginNet_ReservedAndPrivateRangesBlocked(t *testing.T) {
	cases := []struct {
		ip      string
		blocked bool
		why     string
	}{
		// 本批新增的四段。
		{"100.64.0.1", true, "CGNAT 起点"},
		{"100.127.255.255", true, "CGNAT 终点"},
		{"192.0.0.1", true, "IETF 协议保留"},
		{"198.18.0.1", true, "基准测试段起点"},
		{"198.19.255.255", true, "基准测试段终点"},
		{"240.0.0.1", true, "保留段"},
		{"255.255.255.255", true, "保留段里的广播地址"},
		// 原先已覆盖，不许回归。
		{"127.0.0.1", true, "loopback"},
		{"169.254.169.254", true, "link-local（云元数据）"},
		{"10.0.0.1", true, "RFC1918"},
		{"172.16.0.1", true, "RFC1918"},
		{"192.168.1.1", true, "RFC1918"},
		{"fd00::1", true, "ULA"},
		{"::ffff:127.0.0.1", true, "IPv4-mapped loopback"},
		{"::ffff:100.64.0.1", true, "IPv4-mapped CGNAT"},
		{"::ffff:169.254.169.254", true, "IPv4-mapped link-local"},
		{"0.0.0.0", true, "unspecified"},
		{"224.0.0.1", true, "multicast"},
		// 紧邻的合法地址，不许误伤。
		{"100.128.0.1", false, "CGNAT 之后"},
		{"100.63.255.255", false, "CGNAT 之前"},
		{"192.0.1.1", false, "192.0.0.0/24 之后"},
		{"198.20.0.1", false, "198.18.0.0/15 之后"},
		{"198.17.255.255", false, "198.18.0.0/15 之前"},
		{"239.255.255.255", true, "multicast"},
		{"93.184.216.34", false, "公网"},
		{"8.8.8.8", false, "公网"},
		{"172.32.0.1", false, "172.16/12 之外"},
	}
	for _, tc := range cases {
		t.Run(tc.ip+"_"+tc.why, func(t *testing.T) {
			ip := net.ParseIP(tc.ip)
			require.NotNil(t, ip, "用例 IP 写错了")
			r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"probe.invalid"})
			svc := service.NewPluginNetService(r,
				service.WithPluginNetTimeout(200*time.Millisecond),
				service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
					return []net.IPAddr{{IP: ip}}, nil
				}))
			_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://probe.invalid/x"})
			if tc.blocked {
				require.ErrorIs(t, err, service.ErrPluginNetBlocked, "%s 应被 SSRF 判定拦下", tc.ip)
				return
			}
			// 放行的地址会真的去拨号（probe.invalid 解析不了），只断言「没被判定拦下、也没被白名单拒」。
			require.NotErrorIs(t, err, service.ErrPluginNetBlocked, "%s 不该被 SSRF 判定拦下", tc.ip)
			require.NotErrorIs(t, err, service.ErrInvalid, "%s 不该被主机白名单拒", tc.ip)
		})
	}
}

// TestPluginNet_DialTimePrivateIPBlocked（P2-6）：checkTarget 查到的记录是公网（放行），
// 但真正连上的 IP 是私网（DNS rebinding）—— 拨号期复核必须拦下，且上游一次都不能被打到。
func TestPluginNet_DialTimePrivateIPBlocked(t *testing.T) {
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"localhost"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetTimeout(2*time.Second),
		service.WithPluginNetResolver(publicIPResolver))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
		URL: strings.Replace(srv.URL, "127.0.0.1", "localhost", 1),
	})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
	require.Zero(t, hits.Load(), "拨号期就该拦下，上游不该被打到")
}

// TestPluginNet_DialGuardAllowsLoopbackProxy（P2-6 的配套回归）：拨的是用户自己配的 loopback 代理时
// 不做 SSRF 复核 —— 否则本机代理（Clash / Surge 之类）会被误判成「插件摸内网」而全部失败。
func TestPluginNet_DialGuardAllowsLoopbackProxy(t *testing.T) {
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "first.example", r.Host, "代理收到的应当是目标的绝对地址")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer proxy.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"first.example"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetTimeout(2*time.Second),
		service.WithPluginNetResolver(publicIPResolver),
		service.WithPluginNetProxy(proxy.URL, []string{"first.example"}))
	resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/x"})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.Status)
	require.Equal(t, `{"ok":true}`, resp.Body)
}

// TestPluginNet_RedirectToDeclaredButUngrantedHost（P2-8 ①）：先给已授权的域名，再 302 到
// **声明了但没授权**的域名 —— 每跳都要重过逐域名授权。
func TestPluginNet_RedirectToDeclaredButUngrantedHost(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Redirect(w, &http.Request{}, "http://declared.example/secret", http.StatusFound)
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true,
		[]string{"127.0.0.1", "declared.example"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true),
		service.WithPluginNetTimeout(2*time.Second),
		service.WithPluginNetAuthorizer(func(_ context.Context, _ string, host, _ string) error {
			if host == "declared.example" {
				return service.ErrPluginHostNotGranted
			}
			return nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/go"})
	require.ErrorIs(t, err, service.ErrPluginHostNotGranted)
}

// TestPluginNet_RedirectToPrivateIPBlocked（P2-8 ②）：先给公网，再 302 到私网 IP ——
// 每跳都要重跑 SSRF 判定，且不能靠 allowPrivate 把这一跳的判定跳过。
// 首跳走 loopback 代理（拨号期复核对代理放行），这样才能在不打开 allowPrivate 的前提下走到第二跳。
func TestPluginNet_RedirectToPrivateIPBlocked(t *testing.T) {
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Location", "http://127.0.0.1:1/secret")
		w.WriteHeader(http.StatusFound)
	}))
	defer proxy.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true,
		[]string{"first.example", "127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetTimeout(2*time.Second),
		service.WithPluginNetResolver(publicIPResolver),
		service.WithPluginNetProxy(proxy.URL, []string{"first.example"}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/go"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// TestPluginNet_ProxyLegPrivateResolutionRejected 走代理腿时，宿主本地解析命中回环/私网：
// 出网前在前置校验拦下，代理一次都不该被打到（代理腿拨号期看不到目标 IP，前置解析是唯一关口）。
func TestPluginNet_ProxyLegPrivateResolutionRejected(t *testing.T) {
	var hits atomic.Int64
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer proxy.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"first.example"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetTimeout(2*time.Second),
		service.WithPluginNetProxy(proxy.URL, []string{"first.example"}),
		service.WithPluginNetResolver(func(_ context.Context, _ string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("127.0.0.1")}}, nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
	require.Zero(t, hits.Load(), "前置校验拦下，代理不该被打到")
}

// TestPluginNet_ProxyLegUnresolvableFailClosed 代理腿上域名本机解析失败按 fail-closed 拒绝，
// 不把「查不到」当成公网放行。
func TestPluginNet_ProxyLegUnresolvableFailClosed(t *testing.T) {
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"first.example"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetProxy("http://127.0.0.1:1", []string{"first.example"}),
		service.WithPluginNetResolver(func(_ context.Context, _ string) ([]net.IPAddr, error) {
			return nil, errors.New("no such host")
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://first.example/x"})
	require.ErrorIs(t, err, service.ErrPluginNetFetchFailed)
}
