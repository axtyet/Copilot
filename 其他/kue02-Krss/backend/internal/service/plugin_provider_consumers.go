package service

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"

	"krss/backend/pkg/logger"
)

// 扩展 Provider 类别（classify / asr / theme / notify）的宿主侧消费封装。
//
// 与 summary / quality 同一套纪律：
//   - 选中 Provider 才经通用派发入口调插件；未选中 / 描述符缺失返回 ok=false，调用方回落内置逻辑；
//   - 单调用带超时，插件失败 / 超时 / 报文坏都隔离记日志，不向上抛、不影响主流程；
//   - 权限门禁由 ProviderInvoker → InvokeCapability 统一做（注册表启用、能力声明、授权词）。
//
// 读路径超时取 3s，后台推送 / 转写放宽到 10s / 30s。

const (
	providerReadTimeout   = 3 * time.Second
	providerNotifyTimeout = 10 * time.Second
	providerASRTimeout    = 30 * time.Second
)

// classify 结果在流水线上下文 Payload 里的稳定键名（下游阶段 / 事件读取）。
const (
	classifyTagsPayloadKey = "plugin.classify.tags"
	classifyKeepPayloadKey = "plugin.classify.keep"
)

// classifyResult 条目分类结果（插件回填的标签与保留 / 丢弃建议）。
type classifyResult struct {
	Tags []string
	Keep *bool
}

// classifyEntryWithProvider 调选中的 classify Provider 给条目分类。
// 未选中 / 失败 / 超时返回 ok=false，调用方按无分类处理（零回归）。
func classifyEntryWithProvider(ctx context.Context, feed model.Feed, entry model.Entry) (classifyResult, bool) {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindClassify) {
		return classifyResult{}, false
	}
	callCtx, cancel := context.WithTimeout(ctx, providerReadTimeout)
	defer cancel()
	res, err := inv.Invoke(callCtx, plugin.ProviderKindClassify, plugin.ClassifyRequest{Feed: feed, Entry: entry})
	if err != nil {
		logger.Warn("classify provider failed, fallback builtin",
			"module", "service", "action", "classify", "entry_id", entry.ID, "error", err)
		return classifyResult{}, false
	}
	var resp plugin.ClassifyResponse
	if !decodeProviderPayload(res.Payload, &resp) {
		return classifyResult{}, false
	}
	if strings.TrimSpace(resp.Error) != "" {
		logger.Warn("classify provider reported error",
			"module", "service", "action", "classify", "entry_id", entry.ID, "error", resp.Error)
		return classifyResult{}, false
	}
	if len(resp.Tags) == 0 && resp.Keep == nil {
		return classifyResult{}, false
	}
	return classifyResult{Tags: resp.Tags, Keep: resp.Keep}, true
}

// asrResult 音频转写结果。
type asrResult struct {
	Transcript string
	Language   string
}

// transcribeWithProvider 调选中的 asr Provider 转写一段音频。
// 未选中 / 失败 / 超时返回 ok=false，调用方回落到既有云端 / 本机识别路径。
func transcribeWithProvider(ctx context.Context, audioURL, language string) (asrResult, bool) {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindASR) {
		return asrResult{}, false
	}
	callCtx, cancel := context.WithTimeout(ctx, providerASRTimeout)
	defer cancel()
	res, err := inv.Invoke(callCtx, plugin.ProviderKindASR, plugin.ASRRequest{AudioURL: audioURL, Language: language})
	if err != nil {
		logger.Warn("asr provider failed, fallback builtin",
			"module", "service", "action", "asr", "error", err)
		return asrResult{}, false
	}
	var resp plugin.ASRResponse
	if !decodeProviderPayload(res.Payload, &resp) {
		return asrResult{}, false
	}
	if strings.TrimSpace(resp.Error) != "" || strings.TrimSpace(resp.Transcript) == "" {
		logger.Warn("asr provider reported empty transcript",
			"module", "service", "action", "asr", "error", resp.Error)
		return asrResult{}, false
	}
	return asrResult{Transcript: strings.TrimSpace(resp.Transcript), Language: strings.TrimSpace(resp.Language)}, true
}

// notifyWithProvider 把一条通知转发给选中的 notify Provider。
// 未选中 / 失败 / 超时只记日志，不影响既有发送路径（零回归）。返回是否成功送达。
func notifyWithProvider(ctx context.Context, title, body string, entryID int64) bool {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindNotify) {
		return false
	}
	callCtx, cancel := context.WithTimeout(ctx, providerNotifyTimeout)
	defer cancel()
	res, err := inv.Invoke(callCtx, plugin.ProviderKindNotify, plugin.NotifyRequest{
		Title:   title,
		Body:    body,
		EntryID: entryID,
	})
	if err != nil {
		logger.Warn("notify provider failed",
			"module", "service", "action", "notify", "entry_id", entryID, "error", err)
		return false
	}
	var resp plugin.NotifyResponse
	if !decodeProviderPayload(res.Payload, &resp) {
		return false
	}
	if strings.TrimSpace(resp.Error) != "" {
		logger.Warn("notify provider reported error",
			"module", "service", "action", "notify", "entry_id", entryID, "error", resp.Error)
		return false
	}
	return resp.Delivered
}

// themeWithProvider 调选中的 theme Provider 供给 / 应用一个主题。
// 既有 theme.write 插件动作 host-effect 路径不变；本通道供 Provider 形态的主题来源使用，
// 未选中 / 失败返回 ok=false，调用方回落既有主题逻辑。
func themeWithProvider(ctx context.Context, req plugin.ThemeRequest) (plugin.ThemeResponse, bool) {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindTheme) {
		return plugin.ThemeResponse{}, false
	}
	callCtx, cancel := context.WithTimeout(ctx, providerReadTimeout)
	defer cancel()
	res, err := inv.Invoke(callCtx, plugin.ProviderKindTheme, req)
	if err != nil {
		logger.Warn("theme provider failed, fallback builtin",
			"module", "service", "action", "theme", "error", err)
		return plugin.ThemeResponse{}, false
	}
	var resp plugin.ThemeResponse
	if !decodeProviderPayload(res.Payload, &resp) {
		return plugin.ThemeResponse{}, false
	}
	if strings.TrimSpace(resp.Error) != "" {
		logger.Warn("theme provider reported error",
			"module", "service", "action", "theme", "error", resp.Error)
		return plugin.ThemeResponse{}, false
	}
	return resp, true
}

// decodeProviderPayload 解析 Provider 响应载荷；空载荷 / 报文坏返回 false。
func decodeProviderPayload(payload json.RawMessage, out any) bool {
	if len(payload) == 0 {
		return true
	}
	if err := json.Unmarshal(payload, out); err != nil {
		logger.Warn("provider response payload decode failed",
			"module", "service", "action", "provider", "error", err)
		return false
	}
	return true
}
