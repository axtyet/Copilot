package network

import (
	"context"
	"io"
	"net/http"
	"sync"
	"time"

	"krss/backend/pkg/logger"
)

// 智能代理（50 批 2.2 · 迁移 29）：先直连（短超时），不通走代理；结论按目标域记忆。
//
// 记忆形态：直连成功 → 记 direct，下次直接直连（不再探测）；直连确实不通（短探测 + 完整确认
// 都失败）而代理成功 → 记 proxy，下次直接走代理（不再白等一次超时）。只记「传输层通不通」，
// 不判断 HTTP 状态码 —— 403/404 是「通但被拒」，换代理也未必更好，不该因此翻转记忆。

// DomainMemory 域记忆的存取（由 repository 层实现，落 proxy_domain_memory 表；
// 这里只声明形状避免 pkg/network 依赖业务包）。实现必须自己容忍并发与失败。
type DomainMemory interface {
	// MemoryModeFor 查一个域的结论；没记过返回 ("", false)。
	MemoryModeFor(ctx context.Context, host string) (string, bool)
	// Remember 记一个域的结论（"direct" | "proxy"）；写失败只许记日志，不许影响请求。
	Remember(ctx context.Context, host, mode string)
}

// SmartProbeTimeout 直连探测的短超时：够 TCP+TLS 握手，又不至于让「不通」的源拖太久。
const SmartProbeTimeout = 4 * time.Second

// smartDirectConfirmTimeout 「确认直连」重试窗口默认值：比 4s 短探测长，够「慢但能通」的直连露头；
// 又不无限拖，给代理腿留预算，避免静默黑洞域把整段请求预算耗光、连代理都轮不上。
// 实际窗口还会按请求剩余预算减半（见 confirmWindow），保证代理腿至少有一半时间。
const smartDirectConfirmTimeout = 8 * time.Second

// smartMarker 智能档的 URL 前缀：解析层把「智能」编码成 smart:<代理URL>，冒号后为空 = 没配代理。
const smartMarker = "smart:"

// SmartTransport http.RoundTripper：按目标域决定直连或代理，并学习。
type SmartTransport struct {
	direct   http.RoundTripper // 直连腿（永远有）
	viaProxy http.RoundTripper // 代理腿；nil = 没配代理（智能退化成「只直连」）
	memory   DomainMemory      // nil = 不学习不查询（纯直连）
	probe    time.Duration     // 直连探测超时；0 = SmartProbeTimeout
	confirm  time.Duration     // 直连确认重试窗口；0 = smartDirectConfirmTimeout
}

func NewSmartTransport(direct, viaProxy http.RoundTripper, memory DomainMemory) *SmartTransport {
	return &SmartTransport{direct: direct, viaProxy: viaProxy, memory: memory}
}

func (t *SmartTransport) memoryMode(ctx context.Context, host string) (string, bool) {
	if t.memory == nil {
		return "", false
	}
	return t.memory.MemoryModeFor(ctx, host)
}

func (t *SmartTransport) remember(ctx context.Context, host, mode string) {
	if t.memory == nil {
		return
	}
	// 同步写：每域只写一次（之后的请求走记忆短路），SQLite 单行 upsert 开销可忽略；
	// 同步保证「这一轮成功、下一轮就走记住的那条」语义确定。写失败由适配器记日志，不影响响应。
	t.memory.Remember(ctx, host, mode)
}

func (t *SmartTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	host := req.URL.Hostname()

	// 有记忆：直接走记住的那条，不再探测
	if mode, ok := t.memoryMode(req.Context(), host); ok {
		if mode == "proxy" && t.viaProxy != nil {
			resp, err := t.viaProxy.RoundTrip(req)
			if err == nil {
				return resp, nil
			}
			// 连接守卫拒绝（策略问题，不是线路不通）：不换腿、不记记忆，直接失败。
			if IsConnGuardRejection(err) {
				return nil, err
			}
			// 代理腿这次挂了（节点抖动/断网恢复）：立刻改用直连，成功就把记忆翻回 direct。
			// 不能死守记忆把一次代理故障变成整站不可用。
			if directResp, directErr := t.direct.RoundTrip(req); directErr == nil {
				t.remember(req.Context(), host, "direct")
				return directResp, nil
			}
			return nil, err
		}
		// 记住 direct 但直连这次失败（网络切换、临时故障、线路抽风）：
		// 有代理腿就立刻改走代理，成功则把记忆翻成 proxy。否则「直连永久有效」
		// 会变成一次故障后整站不可用。
		directResp, directErr := t.direct.RoundTrip(req)
		if directErr == nil {
			return directResp, nil
		}
		// 连接守卫拒绝：不换腿、不记记忆，直接失败。
		if IsConnGuardRejection(directErr) {
			return nil, directErr
		}
		if t.viaProxy != nil {
			if proxyResp, proxyErr := t.viaProxy.RoundTrip(req); proxyErr == nil {
				t.remember(req.Context(), host, "proxy")
				return proxyResp, nil
			} else {
				logger.Warn("smart proxy both legs failed", "module", "network", "action", "fetch", "resource", "smart-proxy", "host", host, "proxy_error", proxyErr.Error())
			}
		}
		return nil, directErr
	}

	// 没记忆：先直连（短超时探测）。
	//
	// N7：探测超时只该约束「多久拿到响应头」，不该约束「读 body」。以前用
	// context.WithTimeout + defer cancel() —— 函数一返回 cancel 就执行，直连腿成功后
	// 返回的 body 会在读取途中断掉（长视频必现）。这里改成：用 WithCancel + 定时器
	// 只掐「等响应头」的阶段；拿到响应头就停表，cancel 绑到 body 的 Close 上，
	// body 读多久都不受影响。
	probeCtx, cancel := context.WithCancel(req.Context())
	timer := time.AfterFunc(t.probeOr(SmartProbeTimeout), cancel)
	directResp, directErr := t.direct.RoundTrip(req.WithContext(probeCtx))
	timer.Stop()
	if directErr == nil {
		t.remember(req.Context(), host, "direct")
		directResp.Body = &cancelOnCloseBody{ReadCloser: directResp.Body, cancel: cancel}
		return directResp, nil
	}
	cancel()
	// 连接守卫拒绝：不确认重试、不走代理腿、不记域记忆 —— 换腿等于绕过守卫。
	if IsConnGuardRejection(directErr) {
		return nil, directErr
	}

	// 直连短探测失败（超时或硬失败）。这时**还不能**断定直连不通 —— 可能只是「慢但能通」。
	//
	// 所以先不急着记 proxy：用「完整但有限」的窗口补一次直连（只掐等响应头，不掐读 body，
	// 与 N7 同理）。成功 → 记 direct。这样「直连慢但最终能通」的域（B 站视频分片、慢路由订阅等）
	// 不会被一次 4s 探测误判成不通、更不会被域记忆钉死在代理上（proxy 记忆的 TTL 指数退避会让
	// 「持续慢」的域越拖越久，封顶 24h）。
	//
	// 只有这次确认也失败，才说明直连确实不通，才有资格走代理并记 proxy。窗口默认 8s，并按请求
	// 剩余预算减半，保证代理腿至少有一半时间（避免小超时客户端把预算全耗在直连、代理轮不上）。
	var proxyErr error
	lastDirectErr := directErr
	if window := t.confirmWindow(req); window > 0 {
		confirmCtx, cancelConfirm := context.WithCancel(req.Context())
		confirmTimer := time.AfterFunc(window, cancelConfirm)
		if retryReq, ok := replayableReq(req); ok {
			retryResp, retryErr := t.direct.RoundTrip(retryReq.WithContext(confirmCtx))
			confirmTimer.Stop()
			if retryErr == nil {
				// 只掐「等响应头」：拿到头就停表，cancel 绑到 body Close，body 读多久都行。
				retryResp.Body = &cancelOnCloseBody{ReadCloser: retryResp.Body, cancel: cancelConfirm}
				t.remember(req.Context(), host, "direct")
				return retryResp, nil
			}
			lastDirectErr = retryErr
		}
		confirmTimer.Stop()
		cancelConfirm()
	}

	// 直连两轮都不通：才走代理。代理腿同样要求可重放（GET 直接复用；有 body 必须能 GetBody），
	// 拿不到可重放 body 就不发空请求打代理。只有「直连确实不通 + 代理能通」才记 proxy。
	if t.viaProxy != nil {
		if proxyReq, ok := replayableReq(req); ok {
			if proxyResp, perr := t.viaProxy.RoundTrip(proxyReq); perr == nil {
				t.remember(req.Context(), host, "proxy")
				return proxyResp, nil
			} else {
				proxyErr = perr
			}
		}
	}
	if proxyErr != nil {
		logger.Warn("smart proxy both legs failed", "module", "network", "action", "fetch", "resource", "smart-proxy", "host", host, "direct_error", lastDirectErr.Error(), "proxy_error", proxyErr.Error())
	}
	return nil, lastDirectErr
}

// confirmWindow 计算「确认直连」的窗口：默认 smartDirectConfirmTimeout；若请求带截止时间，
// 取剩余预算的一半与默认值的较小者，保证代理腿至少还能分到一半时间。剩余预算已耗尽则返回 0（跳过确认）。
func (t *SmartTransport) confirmWindow(req *http.Request) time.Duration {
	w := t.confirmOr(smartDirectConfirmTimeout)
	// 没有代理腿：没有「要给代理预留预算」这回事，尽量用满默认窗口（仍受请求自身 deadline
	// 约束，因为 confirmCtx 派生自 req.Context()）。这里若也减半，会误杀「慢但在客户端预算内能通」
	// 的直连，把本可成功的请求变成失败。
	if t.viaProxy == nil {
		return w
	}
	if dl, ok := req.Context().Deadline(); ok {
		rem := time.Until(dl)
		if rem <= 0 {
			return 0
		}
		if half := rem / 2; half < w {
			w = half
		}
	}
	return w
}

// replayableReq 为「确认直连」/「代理腿」准备一个可安全重放的请求：
// GET / 无 body 直接复用原请求；有 body 时必须能从 GetBody 重新取一份（否则原 Body 已被
// 探测腿或代理腿读空，再打等于把空请求发到源站）。拿不到可重放的 body 就返回 ok=false。
func replayableReq(req *http.Request) (*http.Request, bool) {
	if req.Body == nil || req.Body == http.NoBody {
		return req, true
	}
	if req.GetBody == nil {
		return nil, false
	}
	body, err := req.GetBody()
	if err != nil {
		return nil, false
	}
	clone := req.Clone(req.Context())
	clone.Body = body
	return clone, true
}

// cancelOnCloseBody 把探测/确认 ctx 的 cancel 绑到 body 的 Close：body 读多久都行，
// 读完/关闭时才释放上下文（避免 context 泄漏）。
type cancelOnCloseBody struct {
	io.ReadCloser
	cancel context.CancelFunc
	once   sync.Once
}

func (b *cancelOnCloseBody) Close() error {
	err := b.ReadCloser.Close()
	b.once.Do(b.cancel)
	return err
}

func (t *SmartTransport) probeOr(d time.Duration) time.Duration {
	if t.probe > 0 {
		return t.probe
	}
	return d
}

func (t *SmartTransport) confirmOr(d time.Duration) time.Duration {
	if t.confirm > 0 {
		return t.confirm
	}
	return d
}
