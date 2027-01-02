package service

import (
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件间互调（A 调 B）：宿主侧通道。
//
// 调用链守卫：
//   - 深度上限：一次互调链最多 maxInteropDepth 跳，超限 ErrPluginInteropDepthExceeded；
//   - 成环检测：链路上已经出现过的插件再被调 ⇒ ErrPluginInteropCycle（含 A 调 A 的自调用）；
//   - 超时：每跳派发包一层 interopTimeout 有界预算，ctx 自带 deadline 同样生效；
//   - 错误：目标侧错误原样带回（errors.Is 仍可命中 sentinel），消息里附带 target 便于诊断。
//
// 链状态跨跳传递：插件进程经 HTTP 互调时，SDK Host 在请求体里带 chain（depth + seen），
// 宿主 handler 校验后重建进 ctx；host→插件进程的 socket 派发随 CapabilityRequest.Chain 透传。
// 旧插件不传 chain，宿主按零值（单跳）处理。

// 用 var 而不是 const：测试可临时下调深度 / 超时阈值跑边界分支（生产默认值见下）。
var (
	// maxInteropDepth 互调链最大跳数（0 = 宿主直接派发插件，不算入链）。
	maxInteropDepth = 5
	// interopTimeout 单跳派发兜底超时；上游 ctx 更早到期以 ctx 为准。
	interopTimeout = 15 * time.Second
)

// 链上插件 id 的字符集与长度上限（与 manifest 加载口径一致：首字符字母数字，其余字母数字 . _ -）。
var interopPluginIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

// maxInteropChainPluginIDLen 链上单个插件 id 的长度上限。
const maxInteropChainPluginIDLen = 64

// maxInteropChainSeen 链上 seen 列表的条数上限（深度有界，seen 不应比跳数更长）。
// 跟随 maxInteropDepth var，测试下调深度时同步收紧。
var maxInteropChainSeen = maxInteropDepth + 1

// InteropChainContext 校验上游链状态并挂进 ctx，供 HTTP 跳重建调用链用。
//
// 防伪造：depth 不允许为负、不得超过生产深度上限；seen 每项必须是合法插件 id（字符集 / 长度），
// 去重后条数有上限。校验失败返回错误，调用方按 400 拒绝；chain 为零值（旧插件）时原样返回 ctx。
func InteropChainContext(ctx context.Context, chain plugin.InteropChain) (context.Context, error) {
	if chain.Empty() {
		return ctx, nil
	}
	if chain.Depth < 0 || chain.Depth > maxInteropDepth {
		return ctx, fmt.Errorf("interop chain depth %d 越界（上限 %d）", chain.Depth, maxInteropDepth)
	}
	seen := make([]string, 0, len(chain.Seen))
	have := make(map[string]bool, len(chain.Seen))
	for _, raw := range chain.Seen {
		id := strings.TrimSpace(raw)
		if id == "" || len(id) > maxInteropChainPluginIDLen || !interopPluginIDPattern.MatchString(id) {
			return ctx, fmt.Errorf("interop chain 含非法插件 id: %q", raw)
		}
		if have[id] {
			continue
		}
		have[id] = true
		seen = append(seen, id)
	}
	if len(seen) > maxInteropChainSeen {
		return ctx, fmt.Errorf("interop chain seen 条数 %d 越界（上限 %d）", len(seen), maxInteropChainSeen)
	}
	return plugin.InteropChainIntoContext(ctx, plugin.InteropChain{Depth: chain.Depth, Seen: seen}), nil
}

// InvokePluginCapabilityFrom 跨插件调用入口：caller 调用 target 的能力。
//
// 门禁顺序：
//  1. 调用方存在且启用；
//  2. 调用方声明并被授予 plugin.invoke 权限（内置插件同信任域放行）；
//  3. 链路守卫：深度上限 / 自调用 / 成环；
//  4. 目标侧全部门禁（存在、启用、声明、授权、命名空间）走 InvokeCapability，与通用派发入口同一套。
//
// 每次调用（每跳）落一条互调审计：调用方 / 目标 / 能力 key / 链深度 / 结果 / 原因码 / 耗时 /
// 载荷长度；不落 payload 内容、headers、token 或设置值。跨跳链上每跳各记一条，depth 标位置，
// 不在入口重复落整条链。
func (s *pluginService) InvokePluginCapabilityFrom(ctx context.Context, callerID, targetID, key string, payload json.RawMessage) (result plugin.CapabilityResult, err error) {
	start := time.Now()
	chain := plugin.InteropChainFromContext(ctx)
	entry := InteropAuditEntry{
		Time:         start.UTC().Format(time.RFC3339),
		Caller:       callerID,
		Target:       targetID,
		Key:          key,
		Depth:        chain.Depth,
		PayloadBytes: len(payload),
	}
	audit := s.interopAudit
	if audit == nil {
		audit = newInteropAuditRecorder()
	}
	defer func() {
		entry.ElapsedMs = time.Since(start).Milliseconds()
		switch {
		case err == nil:
			entry.Outcome = interopAuditOutcomeOK
		case entry.Outcome == "":
			// 目标侧错误：哨兵归类成稳定原因码（不读错误消息文本）。
			entry.Outcome, entry.Reason = classifyInteropTargetError(err)
		}
		audit.record(entry)
	}()

	callerMeta, ok := s.registry.Meta(callerID)
	if !ok {
		err = ErrPluginNotFound
		entry.Outcome = interopAuditOutcomeRejected
		entry.Reason = reasonCallerNotFound
		return plugin.CapabilityResult{}, err
	}
	if !s.registry.Enabled(callerID) {
		err = ErrPluginDisabled
		entry.Outcome = interopAuditOutcomeRejected
		entry.Reason = reasonCallerDisabled
		return plugin.CapabilityResult{}, err
	}
	// 调用方权限：没声明 / 没授权 plugin.invoke 一律不放行。
	if !callerMeta.Builtin && !s.permissionsSatisfied(ctx, callerMeta, []string{plugin.PermissionPluginInvoke}) {
		err = fmt.Errorf("%w: 调用方 %s 未获授权 plugin.invoke", ErrPluginInteropForbidden, callerID)
		entry.Outcome = interopAuditOutcomeRejected
		entry.Reason = reasonCallerForbidden
		return plugin.CapabilityResult{}, err
	}

	if chain.Depth >= maxInteropDepth {
		err = ErrPluginInteropDepthExceeded
		entry.Outcome = interopAuditOutcomeRejected
		entry.Reason = reasonDepthExceeded
		return plugin.CapabilityResult{}, err
	}
	if targetID == callerID {
		err = ErrPluginInteropCycle
		entry.Outcome = interopAuditOutcomeRejected
		entry.Reason = reasonCycle
		return plugin.CapabilityResult{}, err
	}
	for _, seen := range chain.Seen {
		if seen == targetID {
			err = ErrPluginInteropCycle
			entry.Outcome = interopAuditOutcomeRejected
			entry.Reason = reasonCycle
			return plugin.CapabilityResult{}, err
		}
	}

	nextChain := plugin.InteropChain{
		Depth: chain.Depth + 1,
		Seen:  append(append([]string{}, chain.Seen...), callerID, targetID),
	}
	stepCtx := plugin.InteropChainIntoContext(ctx, nextChain)

	dispatchCtx, cancel := context.WithTimeout(stepCtx, interopTimeout)
	defer cancel()

	result, err = s.InvokeCapability(dispatchCtx, targetID, key, payload)
	if err != nil {
		// 保留 errors.Is 链：%w 展开后仍能命中 ErrPluginDisabled / NotGranted / Unknown 等 sentinel。
		err = fmt.Errorf("%w (target=%s)", err, targetID)
	}
	return result, err
}
