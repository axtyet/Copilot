package service

import "sync"

// 同 URL 并发去重（singleflight，fix/proxy-image-resilience）。
//
// 只作用于「图片整段缓冲路径」：同一 URL 并发请求只出网一次，后来者等首个请求的结果。
// 共享抓取用独立有界 context（见 fetchImageShared），任一等待者断开不会拖死共享请求；
// 等待者各自监听自己的请求 ctx，取消时直接返回 ctx 错误。流式 body 不共享。

// proxyFlightCall 一次在途的共享抓取：done 关闭后 result/err 对所有等待者可见。
type proxyFlightCall struct {
	done   chan struct{}
	result *ProxyResult
	err    error
}

// proxyFlightGroup 按 URL 合并在途请求。
type proxyFlightGroup struct {
	mu    sync.Mutex
	calls map[string]*proxyFlightCall
}

func newProxyFlightGroup() *proxyFlightGroup {
	return &proxyFlightGroup{calls: map[string]*proxyFlightCall{}}
}

// acquire 返回 (调用记录, 是否为首领)。首领负责真正出网并在结束后 release。
func (g *proxyFlightGroup) acquire(key string) (*proxyFlightCall, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if call, ok := g.calls[key]; ok {
		return call, false
	}
	call := &proxyFlightCall{done: make(chan struct{})}
	g.calls[key] = call
	return call, true
}

// release 首领在抓取结束后调用，移除登记并放行等待者。
func (g *proxyFlightGroup) release(key string, call *proxyFlightCall) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.calls[key] == call {
		delete(g.calls, key)
	}
}
