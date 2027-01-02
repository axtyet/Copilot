package service_test

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// originOf 从 httptest 服务 URL 取规范 origin（scheme://host[:port]），与 service 侧同口径。
func originOf(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		return raw
	}
	port := u.Port()
	if (u.Scheme == "http" && port == "80") || (u.Scheme == "https" && port == "443") {
		port = ""
	}
	host := u.Hostname()
	if port != "" {
		return u.Scheme + "://" + host + ":" + port
	}
	return u.Scheme + "://" + host
}

// 放行方法全放开：GET/POST/PUT/PATCH/DELETE/HEAD 都应打到上游。
func TestPluginNet_AllowedMethods(t *testing.T) {
	for _, method := range []string{http.MethodGet, http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodHead} {
		t.Run(method, func(t *testing.T) {
			var gotMethod string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				gotMethod = r.Method
				w.Header().Set("Content-Type", "text/plain")
				_, _ = w.Write([]byte("ok"))
			}))
			defer srv.Close()

			r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
			svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))
			resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{
				URL: srv.URL + "/x", Method: method,
			})
			require.NoError(t, err)
			require.Equal(t, http.StatusOK, resp.Status)
			require.Equal(t, method, gotMethod)
		})
	}
}

// 私网 / 回环地址：声明主机命中但没有用户主机放行，仍被 SSRF 拦。
func TestPluginNet_PrivateBlockedWithoutUserHost(t *testing.T) {
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("127.0.0.1")}}, nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://127.0.0.1:8080/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// 用户显式 origin 精确命中：回环地址经用户主机放行可达。
func TestPluginNet_UserHostOriginReleased(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	origin := originOf(srv.URL)
	userHosts := []string{origin}
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetUserHostsProvider(func(context.Context, string) []string { return userHosts }),
		service.WithPluginNetResolver(publicIPResolver))
	resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.Status)

	entries := svc.Audit("probe", 10)
	require.Len(t, entries, 1)
	require.True(t, entries[0].ViaUserHost, "走用户主机放行的记录应打 ViaUserHost 标记")
}

// 端口不匹配：用户主机带的端口与请求 origin 不一致，精确匹配失败 → 拦截。
func TestPluginNet_UserHostPortMismatchBlocked(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("should not reach"))
	}))
	defer srv.Close()

	userHosts := []string{"http://127.0.0.1:9999"}
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetUserHostsProvider(func(context.Context, string) []string { return userHosts }),
		service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("127.0.0.1")}}, nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// scheme 不匹配：用户主机是 https，请求走 http，精确匹配失败 → 拦截。
func TestPluginNet_UserHostSchemeMismatchBlocked(t *testing.T) {
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	userHosts := []string{"https://127.0.0.1"}
	svc := service.NewPluginNetService(r,
		service.WithPluginNetUserHostsProvider(func(context.Context, string) []string { return userHosts }),
		service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("127.0.0.1")}}, nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://127.0.0.1:8080/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// 云元数据地址永远拒绝：即使出现在用户主机里仍拦截。
func TestPluginNet_MetadataAlwaysDenied(t *testing.T) {
	metas := []string{"169.254.169.254", "169.254.170.2", "fd00:ec2::254"}
	for _, meta := range metas {
		t.Run(meta, func(t *testing.T) {
			userHosts := []string{"http://" + meta}
			r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{meta})
			svc := service.NewPluginNetService(r,
				service.WithPluginNetUserHostsProvider(func(context.Context, string) []string { return userHosts }),
				service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
					return []net.IPAddr{{IP: net.ParseIP(meta)}}, nil
				}))
			_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://" + meta + "/latest/meta-data"})
			require.ErrorIs(t, err, service.ErrPluginNetBlocked)
		})
	}
}

// 多 IP：公网 + 私网混合记录，未放行私网 → fail-closed 拦截。
func TestPluginNet_MultiIPMixedBlocked(t *testing.T) {
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"host.example"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetResolver(func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{
				{IP: net.ParseIP("93.184.216.34")},
				{IP: net.ParseIP("10.0.0.1")},
			}, nil
		}))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: "http://host.example/x"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// 重定向到私网：每跳重新校验，未放行的内网跳转被拦。
func TestPluginNet_RedirectToPrivateBlocked(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Location", "http://127.0.0.1:1/secret")
		w.WriteHeader(http.StatusFound)
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"first.example", "127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetResolver(publicIPResolver))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/go"})
	require.ErrorIs(t, err, service.ErrPluginNetBlocked)
}

// 重定向到用户主机放行的私网：第二 origin 命中用户主机，可达第二跳服务器。
func TestPluginNet_RedirectToUserHostReleased(t *testing.T) {
	second := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("second"))
	}))
	defer second.Close()
	secondOrigin := originOf(second.URL)

	first := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, second.URL+"/secret", http.StatusFound)
	}))
	defer first.Close()

	userHosts := []string{secondOrigin}
	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := service.NewPluginNetService(r,
		service.WithPluginNetAllowPrivate(true),
		service.WithPluginNetUserHostsProvider(func(context.Context, string) []string { return userHosts }))
	resp, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: first.URL + "/go"})
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.Status)
	require.Equal(t, "second", resp.Body)
}

// 声明主机放行的记录不应打 ViaUserHost 标记（审计区分两套允许集）。
func TestPluginNet_AuditDeclaredHostFlagFalse(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
	svc := service.NewPluginNetService(r, service.WithPluginNetAllowPrivate(true))
	_, err := svc.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"})
	require.NoError(t, err)
	entries := svc.Audit("probe", 10)
	require.Len(t, entries, 1)
	require.False(t, entries[0].ViaUserHost)
}

// 限速分支：授予 sync.source 的插件放宽到 600/min、突发 120；其余 60/20。
// 快速连发 25 次：放宽档全部放行，普通档在突发 20 之后被拒。
func TestPluginNet_RateLimitBranch(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	newSvc := func(granted string) *service.PluginNetService {
		r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
		return service.NewPluginNetService(r,
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetPermissionProbe(func(_ context.Context, _ string, perm string) bool { return perm == granted }))
	}

	// 放宽档（sync.source）：25 连发全部成功。
	relaxed := newSvc(plugin.PermissionSyncSource)
	relaxedOK := 0
	for i := 0; i < 25; i++ {
		if _, err := relaxed.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"}); err == nil {
			relaxedOK++
		}
	}
	require.Equal(t, 25, relaxedOK)

	// 放宽档（favorites.sync）：收藏来源插件批量补全时同样放宽，25 连发全部成功。
	favorites := newSvc(plugin.PermissionFavoritesSync)
	favoritesOK := 0
	for i := 0; i < 25; i++ {
		if _, err := favorites.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"}); err == nil {
			favoritesOK++
		}
	}
	require.Equal(t, 25, favoritesOK)

	// 普通档：突发 20，第 21 次起被限速。
	normal := newSvc("")
	normalOK := 0
	for i := 0; i < 25; i++ {
		if _, err := normal.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"}); err == nil {
			normalOK++
		}
	}
	require.LessOrEqual(t, normalOK, 20)
	require.Greater(t, relaxedOK, normalOK)
}

// 限速分支：授予 translate.text 的翻译插件同样放宽到 600/min、突发 120；
// 探测命中其它能力词（ui:custom 等）的仍走普通档。只声明 translate.text、没 network 能力的
// 插件根本进不到代抓（ErrPluginNoNetworkPermission），限速分支自然不影响它。
func TestPluginNet_RateLimitBranch_TranslateTextRelaxed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	newSvc := func(grantedPerm string) *service.PluginNetService {
		r := newNetRegistryWithHosts(t, "probe", []string{plugin.PermissionNetwork}, true, []string{"127.0.0.1"})
		return service.NewPluginNetService(r,
			service.WithPluginNetAllowPrivate(true),
			service.WithPluginNetPermissionProbe(func(_ context.Context, _, p string) bool { return p == grantedPerm }))
	}

	// translate.text 放宽档：25 连发全部成功。
	relaxed := newSvc(plugin.PermissionTranslateText)
	relaxedOK := 0
	for i := 0; i < 25; i++ {
		if _, err := relaxed.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"}); err == nil {
			relaxedOK++
		}
	}
	require.Equal(t, 25, relaxedOK)

	// 未命中放宽词：普通档，突发 20，第 21 次起被限速。
	normal := newSvc(plugin.PermissionUICustom)
	normalOK := 0
	for i := 0; i < 25; i++ {
		if _, err := normal.Fetch(context.Background(), "probe", service.PluginNetRequest{URL: srv.URL + "/x"}); err == nil {
			normalOK++
		}
	}
	require.LessOrEqual(t, normalOK, 20)
	require.Greater(t, relaxedOK, normalOK)
}

// NormalizePluginNetOrigin 归一化与非法形态拦截。
func TestNormalizePluginNetOrigin(t *testing.T) {
	cases := []struct {
		in      string
		want    string
		invalid bool
	}{
		{"http://example.com", "http://example.com", false},
		{"https://EXAMPLE.com.", "https://example.com", false},
		{"http://example.com:8080", "http://example.com:8080", false},
		{"http://example.com:80", "http://example.com", false},
		{"https://example.com:443", "https://example.com", false},
		{"http://10.0.0.2:8080", "http://10.0.0.2:8080", false},
		{"ftp://example.com", "", true},
		{"http://user:pass@example.com", "", true},
		{"http://*.example.com", "", true},
		{"http://example.com/x", "", true},
		{"http://example.com?q=1", "", true},
		{"http://example.com#frag", "", true},
		{"http://", "", true},
	}
	for _, tc := range cases {
		t.Run(strings.TrimSpace(tc.in), func(t *testing.T) {
			got, err := service.NormalizePluginNetOrigin(tc.in)
			if tc.invalid {
				require.ErrorIs(t, err, service.ErrInvalid)
				return
			}
			require.NoError(t, err)
			require.Equal(t, tc.want, got)
		})
	}
}
