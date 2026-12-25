package network

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// 50 批 2.2：智能传输 —— 没记忆先直连（短探测），直连成功记 direct；
// 直连确实不通（短探测 + 完整超时都失败）而代理成功记 proxy；有记忆直接走记住的那条，不再探测。
type fakeMemory struct {
	mu     sync.Mutex
	store  map[string]string
	gets   int
	failed error
}

func (f *fakeMemory) MemoryModeFor(_ context.Context, host string) (string, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.gets++
	if f.failed != nil {
		return "", false
	}
	mode, ok := f.store[host]
	return mode, ok
}

func (f *fakeMemory) Remember(_ context.Context, host, mode string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.store[host] = mode
}

func TestSmartTransport_DirectSucceedsRemembersDirect(t *testing.T) {
	var directHits, proxyHits int
	directSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		directHits++
		w.WriteHeader(200)
	}))
	defer directSrv.Close()
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		proxyHits++
		w.WriteHeader(200)
	}))
	defer proxySrv.Close()

	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(roundTripperOf(directSrv.URL), roundTripperOf(proxySrv.URL), mem)

	req, _ := http.NewRequest(http.MethodGet, directSrv.URL, nil)
	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	require.Equal(t, "direct", mem.store[req.URL.Hostname()], "直连成功要记 direct")
	require.Equal(t, 1, directHits)
	require.Equal(t, 0, proxyHits)

	// 第二次：走记忆，不再探测直连
	resp, err = tr.RoundTrip(req)
	require.NoError(t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	require.Equal(t, 2, directHits)
	require.Equal(t, 0, proxyHits)
}

// 直连硬失败（快速拒绝）→ 完整重试仍失败 → 代理成功：记 proxy。
func TestSmartTransport_DirectFailsTwiceThenProxyRemembersProxy(t *testing.T) {
	mem := &fakeMemory{store: map[string]string{}}
	var directCalls, proxyCalls int
	directRT := roundTripperFunc(func(_ *http.Request) (*http.Response, error) {
		directCalls++
		return nil, errors.New("connection refused")
	})
	proxyRT := roundTripperFunc(func(*http.Request) (*http.Response, error) {
		proxyCalls++
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	tr := NewSmartTransport(directRT, proxyRT, mem)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodGet, srv.URL, nil)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	require.Equal(t, 2, directCalls, "短探测 + 完整超时两次都试过直连")
	require.Equal(t, 1, proxyCalls)
	require.Equal(t, "proxy", mem.store[req.URL.Hostname()], "直连确实不通才记 proxy")

	// 有记忆：直接走代理，直连腿不再被探测
	directRT2 := roundTripperFunc(func(_ *http.Request) (*http.Response, error) {
		return nil, errors.New("should not be called")
	})
	tr2 := NewSmartTransport(directRT2, proxyRT, mem)
	resp, err = tr2.RoundTrip(req)
	require.NoError(t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	require.Equal(t, 2, proxyCalls)
}

func TestSmartTransport_NoProxyLegDirectFailurePropagates(t *testing.T) {
	mem := &fakeMemory{store: map[string]string{}}
	directErr := errors.New("dial timeout")
	directRT := roundTripperFunc(func(_ *http.Request) (*http.Response, error) {
		return nil, directErr
	})
	tr := NewSmartTransport(directRT, nil, mem)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodGet, srv.URL, nil)
	_, err := tr.RoundTrip(req)
	require.ErrorIs(t, err, directErr)
}

// roundTripperOf 打到给定 base URL 的请求直接由该服务器处理（模拟「腿」）。
func roundTripperOf(baseURL string) http.RoundTripper {
	return roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		outReq, err := http.NewRequestWithContext(req.Context(), http.MethodGet, baseURL, nil)
		if err != nil {
			return nil, err
		}
		return http.DefaultTransport.RoundTrip(outReq)
	})
}

type roundTripperFunc func(*http.Request) (*http.Response, error)

func (f roundTripperFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

type nil_reader struct{}

func (nil_reader) Read([]byte) (int, error) { return 0, io.EOF }

// 记住 proxy 后代理腿这次失败：必须立刻改用直连，并把记忆翻回 direct
// （不能让一次代理抖动把整站变成不可用，也不能永久钉死在代理上）。
func TestSmartTransport_RememberedProxyFailsFallsBackToDirect(t *testing.T) {
	directSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(200)
	}))
	defer directSrv.Close()

	mem := &fakeMemory{store: map[string]string{}}
	req, _ := http.NewRequest(http.MethodGet, directSrv.URL, nil)
	mem.store[req.URL.Hostname()] = "proxy"

	tr := NewSmartTransport(roundTripperOf(directSrv.URL), roundTripperFunc(func(*http.Request) (*http.Response, error) {
		return nil, errors.New("proxy down")
	}), mem)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	resp.Body.Close()
	require.Equal(t, "direct", mem.store[req.URL.Hostname()], "代理腿失败后要把记忆改成 direct")
}

// 记住 direct 后直连这次失败：有代理腿就立刻改走代理，并把记忆翻成 proxy。
func TestSmartTransport_RememberedDirectFailsFallsBackToProxy(t *testing.T) {
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(200)
	}))
	defer proxySrv.Close()

	mem := &fakeMemory{store: map[string]string{}}
	req, _ := http.NewRequest(http.MethodGet, proxySrv.URL, nil)
	mem.store[req.URL.Hostname()] = "direct"

	tr := NewSmartTransport(roundTripperFunc(func(*http.Request) (*http.Response, error) {
		return nil, errors.New("direct down")
	}), roundTripperOf(proxySrv.URL), mem)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	resp.Body.Close()
	require.Equal(t, "proxy", mem.store[req.URL.Hostname()], "直连失败后要把记忆改成 proxy")
}

// 核心需求：直连「慢但能通」（短探测 4s 超时，但完整超时内能返回）→ 必须用直连并记 direct，
// 不能被一次探测超时误判成不通、更不能被钉到代理上（这是用户报的坑）。
func TestSmartTransport_ProbeTimeoutSlowDirectSucceedsRemembersDirectAndSkipsProxy(t *testing.T) {
	var directCalls, proxyCalls int
	var secondCtxErrAtEntry error
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		directCalls++
		if directCalls == 1 {
			// 第一次（短探测）：模拟直连慢，直到探测超时被取消。
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		// 第二次（完整超时）：必须拿到未被探测截止取消的 context，且能等到超过探测窗口。
		secondCtxErrAtEntry = req.Context().Err()
		time.Sleep(50 * time.Millisecond) // > probe(20ms)：若误用探测 ctx 会在这里被打断
		if err := req.Context().Err(); err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	proxyRT := roundTripperFunc(func(*http.Request) (*http.Response, error) {
		proxyCalls++
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, proxyRT, mem)
	tr.probe = 20 * time.Millisecond

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodGet, srv.URL, nil)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	require.Equal(t, 2, directCalls, "短探测超时后要用完整超时再补一次直连")
	require.NoError(t, secondCtxErrAtEntry, "重试直连必须用原始完整超时的 context，不能套探测截止")
	require.Equal(t, 0, proxyCalls, "慢直连能通时不该落到代理")
	require.Equal(t, "direct", mem.store[req.URL.Hostname()], "慢直连最终成功要记 direct，不能记 proxy")
}

// 智能档但未配代理（viaProxy==nil）：直连探测超时后也要用「完整超时」再补一次直连，
// 否则慢直连源在「智能但无代理」下必失败。
func TestSmartTransport_NoProxyLegProbeTimeoutRetriesDirectWithFullTimeout(t *testing.T) {
	var directCalls int
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		directCalls++
		if directCalls == 1 {
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		time.Sleep(50 * time.Millisecond)
		if err := req.Context().Err(); err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, nil, mem)
	tr.probe = 20 * time.Millisecond

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodGet, srv.URL, nil)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	require.Equal(t, 2, directCalls)
	require.Equal(t, "direct", mem.store[req.URL.Hostname()])
}

// 带 body 的请求要重试直连时必须能从 GetBody 重新取回 body，
// 不能把探测/代理腿读空的 body 再打到源站。
func TestSmartTransport_PostBodyReplayedOnDirectRetryWithGetBody(t *testing.T) {
	const payload = "hello-body"
	var mu sync.Mutex
	var bodies []string
	var directCalls int
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		directCalls++
		b, _ := io.ReadAll(req.Body)
		mu.Lock()
		bodies = append(bodies, string(b))
		mu.Unlock()
		if directCalls == 1 {
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	proxyRT := roundTripperFunc(func(*http.Request) (*http.Response, error) {
		return nil, errors.New("proxy down")
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, proxyRT, mem)
	tr.probe = 20 * time.Millisecond

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodPost, srv.URL, strings.NewReader(payload))
	req.GetBody = func() (io.ReadCloser, error) {
		return io.NopCloser(strings.NewReader(payload)), nil
	}

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	resp.Body.Close()

	require.Equal(t, 2, directCalls)
	mu.Lock()
	defer mu.Unlock()
	require.Equal(t, []string{payload, payload}, bodies, "重试直连要带上完整 body，不能是空串")
}

// 带 body 但拿不到 GetBody（不可重放）时，不能重试直连；代理也失败则返回错误。
func TestSmartTransport_PostBodyWithoutGetBodySkipsRetry(t *testing.T) {
	var directCalls, proxyCalls int
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		directCalls++
		_, _ = io.ReadAll(req.Body)
		<-req.Context().Done()
		return nil, req.Context().Err()
	})
	proxyRT := roundTripperFunc(func(*http.Request) (*http.Response, error) {
		proxyCalls++
		return nil, errors.New("proxy down")
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, proxyRT, mem)
	tr.probe = 20 * time.Millisecond

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	req, _ := http.NewRequest(http.MethodPost, srv.URL, strings.NewReader("x"))
	req.GetBody = nil // 不可重放

	_, err := tr.RoundTrip(req)
	require.Error(t, err)
	require.Equal(t, 1, directCalls, "不可重放 body 不应再用空 body 重试直连")
	require.Equal(t, 0, proxyCalls, "不可重放 body 也不应用空 body 打代理（P2-1）")
}

// confirm 成功返回后，body 若读取超过 confirm 窗口仍必须完整读完、不被掐断
// （confirm 只该约束「等响应头」，不能约束「读 body」，与 N7 同理）。
// 用真实 http.Transport + 慢流式响应，body 真正绑定 req context，才能证伪「WithTimeout 在窗口处掐断 body」。
func TestSmartTransport_ConfirmRetryBodySurvivesConfirmTimeout(t *testing.T) {
	const want = 6
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(200)
		fl, _ := w.(http.Flusher)
		if fl != nil {
			fl.Flush()
		}
		for i := 0; i < want; i++ {
			select {
			case <-r.Context().Done():
				return
			case <-time.After(15 * time.Millisecond):
			}
			_, _ = w.Write([]byte("x"))
			if fl != nil {
				fl.Flush()
			}
		}
	}))
	defer srv.Close()

	var calls int
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		if calls == 1 {
			// 探测腿：模拟响应头慢，等探测截止取消。
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		// 确认腿：真实请求，body 真正绑定 confirmCtx。
		return http.DefaultTransport.RoundTrip(req)
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, nil, mem)
	tr.probe = 20 * time.Millisecond
	tr.confirm = 30 * time.Millisecond // 窗口 ≪ body 读取总时长(6×15=90ms)

	req, _ := http.NewRequest(http.MethodGet, srv.URL, nil)
	resp, err := tr.RoundTrip(req)
	require.NoError(t, err)
	require.Equal(t, 200, resp.StatusCode)
	body, rerr := io.ReadAll(resp.Body)
	resp.Body.Close()
	require.NoError(t, rerr, "confirm 成功后 body 读取不应被 confirm 窗口掐断")
	require.Len(t, body, want, "body 要完整读完")
	require.Equal(t, "direct", mem.store[req.URL.Hostname()])
}

// viaProxy==nil（智能但未配代理）+ 请求有 deadline：confirm 窗口不能被减半，
// 「慢但仍在客户端预算内能通」的直连必须成功（锁 P1-2 回归）。
func TestSmartTransport_NoProxyLegConfirmUsesFullWindowUnderDeadline(t *testing.T) {
	var directCalls int
	directRT := roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		directCalls++
		if directCalls == 1 {
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		time.Sleep(400 * time.Millisecond) // 在 600ms 预算内，但大于「减半=300ms」
		if err := req.Context().Err(); err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(nil_reader{})}, nil
	})
	mem := &fakeMemory{store: map[string]string{}}
	tr := NewSmartTransport(directRT, nil, mem) // 无代理腿
	tr.probe = 20 * time.Millisecond            // confirm 默认 8s，应受 600ms 预算约束但不减半

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }))
	defer srv.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 600*time.Millisecond)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, srv.URL, nil)

	resp, err := tr.RoundTrip(req)
	require.NoError(t, err, "viaProxy==nil 时慢直连（预算内）不应被减半窗口误杀")
	require.Equal(t, 200, resp.StatusCode)
	resp.Body.Close()
	require.Equal(t, 2, directCalls)
	require.Equal(t, "direct", mem.store[req.URL.Hostname()])
}
