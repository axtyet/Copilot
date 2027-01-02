package service

import (
	"context"
	"errors"
	"sync"

	"krss/backend/pkg/logger"
)

// 插件间互调审计（A 调 B 的每跳记录）。
//
// 持久化口径对齐插件代抓审计（PluginNetAuditEntry）：内存环形缓冲保留最近 N 条（重启即清）
// + 结构化 slog 落盘到 stdout；不进 DB 表，避免为排障审计扩张大表。查询复用同一环形缓冲
// （见 InteropAudit），清理随缓冲上限淘汰。
//
// 只记录结构化元数据：调用方 / 目标 / 能力 key / 链深度 / 结果 / 拒绝原因码 / 载荷字节长度 / 耗时。
// 严禁记录 payload 内容、headers、token、设置值；错误摘要只取按哨兵归类的稳定原因码，
// 不把插件回传的原始错误消息写进审计（避免错误消息夹带请求里的敏感串）。

// interopAuditSize 互调审计在内存里留多少条（最近的；给插件排障用，不落库）。
const interopAuditSize = 200

// 审计结果分类。
const (
	// interopAuditOutcomeOK 目标能力成功返回。
	interopAuditOutcomeOK = "ok"
	// interopAuditOutcomeRejected 宿主门禁拒绝：调用方未授权、成环、深度超限、目标未注册 /
	// 停用 / 未声明 / 未授权等拦截，请求没有进入目标能力执行。
	interopAuditOutcomeRejected = "rejected"
	// interopAuditOutcomeError 目标侧执行失败：插件返回错误、进程不可达、超时 / 取消。
	interopAuditOutcomeError = "error"
)

// 拒绝 / 失败原因码（稳定字符串，跨版本可检索；不要改成带变量的句子）。
const (
	reasonCallerNotFound       = "caller_not_found"      // 调用方插件未注册
	reasonCallerDisabled       = "caller_disabled"       // 调用方插件已停用
	reasonCallerForbidden      = "caller_forbidden"      // 调用方未声明 / 未授权 plugin.invoke
	reasonDepthExceeded        = "depth_exceeded"        // 调用链深度超限
	reasonCycle                = "cycle"                 // 成环（含自调用）
	reasonTargetNotFound       = "target_not_found"      // 目标插件未注册
	reasonTargetDisabled       = "target_disabled"       // 目标插件已停用
	reasonCapabilityUnknown    = "capability_unknown"    // 目标没有这个能力（未注册 / 命名空间不符 / 非法 key）
	reasonCapabilityUndeclared = "capability_undeclared" // 目标 manifest 未声明该能力
	reasonTargetNotGranted     = "target_not_granted"    // 目标能力未获授权
	reasonUnreachable          = "unreachable"           // 联系不上插件进程
	reasonTimeout              = "timeout"               // 等待目标超时
	reasonCanceled             = "canceled"              // 上游 ctx 被取消
	reasonTargetError          = "target_error"          // 目标插件返回的其他错误
)

// InteropAuditEntry 一条互调审计记录（JSON 形状对前端 / 日志稳定，新增字段只能追加）。
type InteropAuditEntry struct {
	Time         string `json:"time"`
	Caller       string `json:"caller"`
	Target       string `json:"target"`
	Key          string `json:"key"`
	Depth        int    `json:"depth"`
	Outcome      string `json:"outcome"`
	Reason       string `json:"reason,omitempty"`
	PayloadBytes int    `json:"payloadBytes,omitempty"`
	ElapsedMs    int64  `json:"elapsedMs"`
}

// interopAuditRecorder 互调审计环形缓冲 + 结构化日志。并发安全：record / audit 互斥。
type interopAuditRecorder struct {
	mu    sync.Mutex
	items []InteropAuditEntry
}

func newInteropAuditRecorder() *interopAuditRecorder {
	return &interopAuditRecorder{}
}

// record 记一条审计：先入环形缓冲（超上限淘汰最旧），再打结构化日志。两条路径互不阻塞。
func (r *interopAuditRecorder) record(entry InteropAuditEntry) {
	r.mu.Lock()
	r.items = append(r.items, entry)
	if len(r.items) > interopAuditSize {
		r.items = append([]InteropAuditEntry(nil), r.items[len(r.items)-interopAuditSize:]...)
	}
	r.mu.Unlock()

	common := []any{
		"module", "service", "action", "invoke", "resource", "plugin-interop",
		"caller", entry.Caller, "target", entry.Target, "key", entry.Key,
		"depth", entry.Depth, "elapsed_ms", entry.ElapsedMs,
	}
	if entry.Outcome == interopAuditOutcomeOK {
		logger.Info("plugin interop invoke", common...)
		return
	}
	logger.Warn("plugin interop invoke rejected/failed",
		append(common, "outcome", entry.Outcome, "reason", entry.Reason)...)
}

// audit 最近的互调审计记录（新的在前；caller / target 为空 = 不过滤），最多 limit 条。
func (r *interopAuditRecorder) audit(callerID, targetID string, limit int) []InteropAuditEntry {
	if limit <= 0 {
		limit = 50
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]InteropAuditEntry, 0, limit)
	for i := len(r.items) - 1; i >= 0 && len(out) < limit; i-- {
		if callerID != "" && r.items[i].Caller != callerID {
			continue
		}
		if targetID != "" && r.items[i].Target != targetID {
			continue
		}
		out = append(out, r.items[i])
	}
	return out
}

// classifyInteropTargetError 把目标侧回传的错误归一成审计结果与稳定原因码。
// 只做哨兵归类，不读取错误消息文本，避免夹带请求 / 载荷里的敏感串。
func classifyInteropTargetError(err error) (outcome, reason string) {
	switch {
	case errors.Is(err, ErrPluginNotFound):
		return interopAuditOutcomeRejected, reasonTargetNotFound
	case errors.Is(err, ErrPluginDisabled):
		return interopAuditOutcomeRejected, reasonTargetDisabled
	case errors.Is(err, ErrPluginCapabilityUnknown):
		return interopAuditOutcomeRejected, reasonCapabilityUnknown
	case errors.Is(err, ErrPluginCapabilityUndeclared):
		return interopAuditOutcomeRejected, reasonCapabilityUndeclared
	case errors.Is(err, ErrPluginCapabilityNotGranted):
		return interopAuditOutcomeRejected, reasonTargetNotGranted
	case errors.Is(err, ErrPluginUnreachable):
		return interopAuditOutcomeError, reasonUnreachable
	case errors.Is(err, context.DeadlineExceeded):
		return interopAuditOutcomeError, reasonTimeout
	case errors.Is(err, context.Canceled):
		return interopAuditOutcomeError, reasonCanceled
	default:
		return interopAuditOutcomeError, reasonTargetError
	}
}
