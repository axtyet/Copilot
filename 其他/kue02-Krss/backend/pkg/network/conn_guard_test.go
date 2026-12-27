package network

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// 连接守卫（出网层通用设施）的测试：每条腿建连成功后都要跑一次守卫，
// 且「直连腿 / 代理腿」必须如实告诉守卫；守卫拒绝时请求失败、不换腿、不记域记忆。

type guardCall struct {
	network  string
	addr     string
	remote   string
	viaProxy bool
}

// recordingGuard 记下每次守卫调用；rejectsDirect / rejectsProxy 决定拒绝哪条腿（都不拒绝 = 全放行）。
func recordingGuard(calls *[]guardCall, rejectsDirect, rejectsProxy bool) ConnGuard {
	return func(_ context.Context, network, addr string, conn net.Conn, viaProxy bool) error {
		*calls = append(*calls, guardCall{network: network, addr: addr, remote: conn.RemoteAddr().String(), viaProxy: viaProxy})
		if viaProxy && rejectsProxy {
			return errors.New("guard rejected proxy leg")
		}
		if !viaProxy && rejectsDirect {
			return errors.New("guard rejected direct leg")
		}
		return nil
	}
}

// 没挂守卫：老行为零变化（直连照常成功）。
func TestConnGuard_AbsentKeepsLegacyBehavior(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	provider := &mockProvider{ipStack: "default"}
	client := NewClientFactory(provider, provider).NewHTTPClientGlobal(context.Background(), 2*time.Second)
	resp, err := client.Get(srv.URL)
	require.NoError(t, err)
	defer resp.Body.Close()
	require.Equal(t, http.StatusOK, resp.StatusCode)
	require.Nil(t, ConnGuardFromContext(context.Background()))
}

// 直连腿：守卫跑一次，viaProxy=false，看到的是实际连上的远端。
func TestConnGuard_DirectLegRunsGuard(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	var calls []guardCall
	provider := &mockProvider{ipStack: "default"}
	client := NewClientFactory(provider, provider).NewHTTPClientGlobal(context.Background(), 2*time.Second)
	req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, false, false)), http.MethodGet, srv.URL, nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	require.Len(t, calls, 1)
	require.False(t, calls[0].viaProxy)
	require.Equal(t, srv.Listener.Addr().String(), calls[0].remote)
}

// 守卫拒绝：连接在发出任何字节之前就被关掉，上游一次都打不到；错误能穿透 http.Client 的包装。
func TestConnGuard_RejectionFailsRequestBeforeAnyByte(t *testing.T) {
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	var calls []guardCall
	provider := &mockProvider{ipStack: "default"}
	client := NewClientFactory(provider, provider).NewHTTPClientGlobal(context.Background(), 2*time.Second)
	req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, true, true)), http.MethodGet, srv.URL, nil)
	require.NoError(t, err)
	_, err = client.Do(req)
	require.Error(t, err)
	require.True(t, IsConnGuardRejection(err), "应当能认出这是守卫拒绝：%v", err)
	require.Contains(t, err.Error(), "guard rejected direct leg")
	require.Zero(t, hits.Load(), "守卫拒绝时上游不该被打到")
}

// HTTP 代理腿：连上的是代理主机，守卫必须看到 viaProxy=true。
func TestConnGuard_HTTPProxyLegMarkedViaProxy(t *testing.T) {
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "target.example", r.Host, "代理收到的应当是目标的绝对地址")
		_, _ = io.WriteString(w, "via proxy")
	}))
	defer proxy.Close()

	var calls []guardCall
	provider := &mockProvider{proxyURL: proxy.URL, ipStack: "default"}
	client := NewClientFactory(provider, provider).NewHTTPClientGlobal(context.Background(), 2*time.Second)
	req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, false, false)), http.MethodGet, "http://target.example/x", nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.Equal(t, "via proxy", string(body))

	require.Len(t, calls, 1)
	require.True(t, calls[0].viaProxy)
	require.Equal(t, proxy.Listener.Addr().String(), calls[0].remote)
	require.Equal(t, proxy.Listener.Addr().String(), calls[0].addr, "HTTP 代理腿拨的就是代理主机")
}

// SOCKS 代理腿：拨号目标写的是目标站、连上的却是代理主机，守卫仍必须看到 viaProxy=true。
func TestConnGuard_SocksLegMarkedViaProxy(t *testing.T) {
	socksAddr := startSocks5Server(t, "via socks")

	var calls []guardCall
	provider := &mockProvider{proxyURL: "socks5://" + socksAddr, ipStack: "default"}
	client := NewClientFactory(provider, provider).NewHTTPClientGlobal(context.Background(), 2*time.Second)
	req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, false, false)), http.MethodGet, "http://target.example/x", nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.Equal(t, "via socks", string(body))

	require.Len(t, calls, 1)
	require.True(t, calls[0].viaProxy)
	require.Equal(t, socksAddr, calls[0].remote)
	require.Equal(t, "target.example:80", calls[0].addr, "SOCKS 腿的 addr 是目标站，连上的却是代理")
}

// 域名路由（生产用的 RouteTransport）：按域解析成直连后，同样要过守卫。
func TestConnGuard_RouteTransportRunsGuard(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "ok")
	}))
	defer srv.Close()

	var calls []guardCall
	route := &fakeRouteProvider{routes: map[string]string{"127.0.0.1": ""}}
	factory := NewClientFactory(&mockProvider{ipStack: "default"}, &mockProvider{ipStack: "default"}).WithSourceProxy(route)
	client := factory.NewHTTPClientGlobal(context.Background(), 2*time.Second)
	req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, false, false)), http.MethodGet, srv.URL, nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	require.Len(t, calls, 1)
	require.False(t, calls[0].viaProxy)
}

// 智能档：直连腿被守卫拒绝是**策略拒绝**，不是线路不通 —— 不确认重试、不换代理腿、不记域记忆。
func TestConnGuard_SmartRejectionIsFinal(t *testing.T) {
	for _, tc := range []struct {
		name    string
		preset  string // 预先记住的域结论（空 = 没记过）
		rejects bool   // 守卫是否拒绝直连腿
	}{
		{name: "无记忆", preset: "", rejects: true},
		{name: "记住直连", preset: "direct", rejects: true},
		{name: "记住代理_代理腿放行", preset: "proxy", rejects: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var directHits, proxyHits atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				directHits.Add(1)
				_, _ = io.WriteString(w, "direct")
			}))
			defer srv.Close()
			proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				proxyHits.Add(1)
				_, _ = io.WriteString(w, "proxy")
			}))
			defer proxy.Close()

			memory := &fakeMemory{store: map[string]string{}}
			if tc.preset != "" {
				memory.store["127.0.0.1"] = tc.preset
			}
			provider := &mockProvider{proxyURL: "smart:" + proxy.URL, ipStack: "default"}
			client := NewClientFactory(provider, provider).WithDomainMemory(memory).
				NewHTTPClientGlobal(context.Background(), 5*time.Second)

			var calls []guardCall
			req, err := http.NewRequestWithContext(WithConnGuard(context.Background(), recordingGuard(&calls, tc.rejects, false)), http.MethodGet, srv.URL, nil)
			require.NoError(t, err)
			resp, err := client.Do(req)

			if tc.preset == "proxy" {
				// 记住的是代理：走代理腿，守卫看到 viaProxy=true 放行。
				require.NoError(t, err)
				defer resp.Body.Close()
				require.Zero(t, directHits.Load())
				require.Equal(t, int64(1), proxyHits.Load())
				require.Len(t, calls, 1)
				require.True(t, calls[0].viaProxy)
				return
			}

			require.Error(t, err)
			require.True(t, IsConnGuardRejection(err), "应当能认出这是守卫拒绝：%v", err)
			require.Zero(t, directHits.Load(), "直连腿不该打到上游")
			require.Zero(t, proxyHits.Load(), "守卫拒绝后不许换代理腿绕过")
			require.Equal(t, tc.preset, memory.store["127.0.0.1"], "守卫拒绝不许改写域记忆")
			for _, call := range calls {
				require.False(t, call.viaProxy, "只该试直连腿")
			}
		})
	}
}

// startSocks5Server 起一个最小的 SOCKS5 服务端（无认证、只支持 CONNECT），握手完成后直接回一段固定 HTTP 响应。
func startSocks5Server(t *testing.T, body string) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = ln.Close() })
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				serveSocks5(conn, body)
			}()
		}
	}()
	return ln.Addr().String()
}

func serveSocks5(conn net.Conn, body string) {
	head := make([]byte, 2)
	if _, err := io.ReadFull(conn, head); err != nil || head[0] != 5 {
		return
	}
	if _, err := io.ReadFull(conn, make([]byte, int(head[1]))); err != nil {
		return
	}
	if _, err := conn.Write([]byte{5, 0}); err != nil {
		return
	}
	req := make([]byte, 4)
	if _, err := io.ReadFull(conn, req); err != nil || req[0] != 5 || req[1] != 1 {
		return
	}
	rest := 0
	switch req[3] {
	case 1:
		rest = 4 + 2
	case 3:
		l := make([]byte, 1)
		if _, err := io.ReadFull(conn, l); err != nil {
			return
		}
		rest = int(l[0]) + 2
	case 4:
		rest = 16 + 2
	default:
		return
	}
	if _, err := io.ReadFull(conn, make([]byte, rest)); err != nil {
		return
	}
	if _, err := conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0}); err != nil {
		return
	}
	// 先把客户端的请求读完整再回响应：提前写会被客户端当成「空闲连接上的 unsolicited response」。
	if _, err := http.ReadRequest(bufio.NewReader(conn)); err != nil {
		return
	}
	_, _ = fmt.Fprintf(conn, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", len(body), body)
}
