package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service/ai"
)

// 插件翻译通道宿主侧（translate.text）：
// 翻译通道全部由插件 Provider 提供（内置免 key 通道已整体插件化），宿主不自带任何
// HTTP 翻译实现。设置里的通道引用语法 plugin:<pluginId>.<providerId>（见 ai 包工具函数），
// 按用户配置顺序轮询；插件停用 / 卸载 / 未授权 / 进程不可达 ⇒ 该通道失败并继续尝试后续通道。

// PluginTextTranslator 一次插件文本翻译调用。
type PluginTextTranslator func(ctx context.Context, pluginID, providerID string, req plugin.TranslateRequest) (plugin.TranslateResponse, error)

// 插件翻译超时预算（沿用旧内置免费通道的调度口径，防止某个上游挂起拖死整次翻译）：
// 单段每次尝试 8s、批量每次尝试 14s、整轮所有通道合计最多 30s。
// 变量形式便于测试缩小超时验证行为，生产不改。
var (
	pluginTranslateAttemptTimeout      = 8 * time.Second
	pluginTranslateBatchAttemptTimeout = 14 * time.Second
	pluginTranslateTotalBudget         = 30 * time.Second
)

var (
	pluginTextTranslatorMu sync.RWMutex
	pluginTextTranslator   PluginTextTranslator
)

// SetPluginTextTranslator 装配宿主侧插件翻译执行器（main.go 启动时调用一次；传 nil 可复位，供测试用）。
func SetPluginTextTranslator(fn PluginTextTranslator) {
	pluginTextTranslatorMu.Lock()
	pluginTextTranslator = fn
	pluginTextTranslatorMu.Unlock()
}

// NewPluginCapabilityTextTranslator 用通用能力派发函数构造插件翻译执行器。
// invoke 的签名对齐 PluginService.InvokeCapability（pluginService 具体类型实现，接口里不一定暴露）。
func NewPluginCapabilityTextTranslator(
	invoke func(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error),
) PluginTextTranslator {
	return func(ctx context.Context, pluginID, providerID string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		if invoke == nil {
			return plugin.TranslateResponse{}, errors.New("plugin capability invoker unavailable")
		}
		req.ProviderID = providerID
		payload, err := json.Marshal(req)
		if err != nil {
			return plugin.TranslateResponse{}, fmt.Errorf("encode translate request: %w", err)
		}
		res, err := invoke(ctx, pluginID, plugin.PermissionTranslateText, payload)
		if err != nil {
			return plugin.TranslateResponse{}, err
		}
		var out plugin.TranslateResponse
		if len(res.Payload) > 0 {
			if err := json.Unmarshal(res.Payload, &out); err != nil {
				return plugin.TranslateResponse{}, fmt.Errorf("decode translate response: %w", err)
			}
		}
		if strings.TrimSpace(out.Error) != "" {
			return out, errors.New(strings.TrimSpace(out.Error))
		}
		return out, nil
	}
}

// --- 条目上下文（EntryID / FeedID）经 ctx 携带 ---------------------------------

type translateEntryContext struct {
	EntryID int64
	FeedID  int64
}

type translateEntryContextKey struct{}

// WithTranslateEntryContext 把条目 ID / 所属订阅 ID 绑进翻译调用的 ctx。
// feedID 传 0 表示未知，宿主 lookup 会再解析一次。
func WithTranslateEntryContext(ctx context.Context, entryID, feedID int64) context.Context {
	if entryID <= 0 && feedID <= 0 {
		return ctx
	}
	return context.WithValue(ctx, translateEntryContextKey{}, translateEntryContext{EntryID: entryID, FeedID: feedID})
}

// translateEntryFromCtx 取出 ctx 里携带的条目上下文；没有时两个值都是 0。
func translateEntryFromCtx(ctx context.Context) (entryID, feedID int64) {
	if v, ok := ctx.Value(translateEntryContextKey{}).(translateEntryContext); ok {
		return v.EntryID, v.FeedID
	}
	return 0, 0
}

// entryFeedLookup 由宿主装配：把 entryID 解析成 feedID；解析不到 ok=false。
type entryFeedLookup func(ctx context.Context, entryID int64) (feedID int64, ok bool)

var (
	entryFeedLookupMu sync.RWMutex
	entryFeedLookupFn entryFeedLookup
)

// SetPluginTranslateEntryFeedLookup 装配 entryID → feedID 解析器（main.go 启动时调用；传 nil 复位）。
func SetPluginTranslateEntryFeedLookup(fn entryFeedLookup) {
	entryFeedLookupMu.Lock()
	entryFeedLookupFn = fn
	entryFeedLookupMu.Unlock()
}

// --- 翻译通道目录（当前可用插件翻译 Provider） -------------------------------

// PluginTranslateProvider 一个当前可用的插件翻译通道（设置页 / 默认通道 / 展示名解析共用）。
type PluginTranslateProvider struct {
	PluginID   string
	ProviderID string
	Label      string
	Channel    string
}

// PluginTranslateCatalog 宿主侧翻译通道目录解析器（由 pluginService 实现，经 main.go 装配）。
type PluginTranslateCatalog interface {
	// PluginTranslateProviders 列出当前可用（已启用 + 已授权 translate.text + 已声明 translate kind）的通道。
	PluginTranslateProviders(ctx context.Context) []PluginTranslateProvider
}

var (
	translateCatalogMu sync.RWMutex
	translateCatalog   PluginTranslateCatalog
)

// SetPluginTranslateCatalog 装配翻译通道目录（main.go 启动时调用；传 nil 复位）。
func SetPluginTranslateCatalog(c PluginTranslateCatalog) {
	translateCatalogMu.Lock()
	translateCatalog = c
	translateCatalogMu.Unlock()
}

// pluginTranslateProviders 读当前目录；未装配时返回 nil。
func pluginTranslateProviders(ctx context.Context) []PluginTranslateProvider {
	translateCatalogMu.RLock()
	cat := translateCatalog
	translateCatalogMu.RUnlock()
	if cat == nil {
		return nil
	}
	return cat.PluginTranslateProviders(ctx)
}

// pluginTranslateChannelLabel 解析通道引用的展示名；目录里查不到时回退原始通道串。
func pluginTranslateChannelLabel(channel string) string {
	for _, p := range pluginTranslateProviders(context.Background()) {
		if p.Channel == channel {
			if strings.TrimSpace(p.Label) != "" {
				return p.Label
			}
			break
		}
	}
	return channel
}

// translateViaPluginChannel 调用插件翻译通道；要求返回与入参同长度的译文数组。
func translateViaPluginChannel(ctx context.Context, pluginID, providerID string, texts []string, targetLang string) ([]string, error) {
	pluginTextTranslatorMu.RLock()
	fn := pluginTextTranslator
	pluginTextTranslatorMu.RUnlock()
	if fn == nil {
		return nil, fmt.Errorf("plugin translate channel unavailable (no translator wired)")
	}
	if len(texts) == 0 {
		return []string{}, nil
	}
	attemptTimeout := pluginTranslateAttemptTimeout
	if len(texts) > 1 {
		attemptTimeout = pluginTranslateBatchAttemptTimeout
	}
	attemptCtx, cancel := context.WithTimeout(ctx, attemptTimeout)
	defer cancel()
	entryID, feedID := translateEntryFromCtx(attemptCtx)
	if entryID > 0 && feedID == 0 {
		entryFeedLookupMu.RLock()
		lookup := entryFeedLookupFn
		entryFeedLookupMu.RUnlock()
		if lookup != nil {
			if fid, ok := lookup(attemptCtx, entryID); ok {
				feedID = fid
			}
		}
	}
	resp, err := fn(attemptCtx, pluginID, providerID, plugin.TranslateRequest{
		ProviderID: providerID,
		Texts:      texts,
		TargetLang: targetLang,
		EntryID:    entryID,
		FeedID:     feedID,
	})
	if err != nil {
		return nil, err
	}
	if len(resp.Texts) != len(texts) {
		return nil, fmt.Errorf("plugin translate returned %d results for %d inputs", len(resp.Texts), len(texts))
	}
	out := make([]string, len(texts))
	for i, text := range resp.Texts {
		out[i] = strings.TrimSpace(text)
	}
	return out, nil
}

// translateFreeTextChannelsMixed 单段文本的插件通道轮询：按用户配置顺序依次尝试，
// 第一个成功即返回；全部失败返回汇总错误。
func translateFreeTextChannelsMixed(ctx context.Context, _ *http.Client, channels []string, text, targetLang string) (string, string, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return "", "", nil
	}
	normalized := ai.NormalizeTranslateChannels(channels)
	if len(normalized) == 0 {
		return "", "", fmt.Errorf("no translate channel configured")
	}
	budgetCtx, cancel := context.WithTimeout(ctx, pluginTranslateTotalBudget)
	defer cancel()
	var errs []string
	for _, channel := range normalized {
		pluginID, providerID, ok := ai.ParsePluginTranslateChannel(channel)
		if !ok {
			continue
		}
		out, err := translateViaPluginChannel(budgetCtx, pluginID, providerID, []string{text}, targetLang)
		if err == nil {
			return out[0], channel, nil
		}
		errs = append(errs, fmt.Sprintf("%s: %v", channel, err))
	}
	return "", "", fmt.Errorf("all translate channels failed (%s)", strings.Join(errs, "; "))
}

// translateFreeTextsChannelsMixed 批量文本的插件通道轮询（播客翻译等批量路径使用）：
// 与单段版同顺序；插件通道一次请求接收全部非空文本并返回逐项对应译文，空文本位置回填空串。
func translateFreeTextsChannelsMixed(ctx context.Context, _ *http.Client, channels []string, texts []string, targetLang string) ([]string, string, error) {
	if len(texts) == 0 {
		return []string{}, "", nil
	}
	normalized := ai.NormalizeTranslateChannels(channels)
	if len(normalized) == 0 {
		return nil, "", fmt.Errorf("no translate channel configured")
	}
	out := make([]string, len(texts))
	nonEmpty := make([]string, 0, len(texts))
	positions := make([]int, 0, len(texts))
	for i, text := range texts {
		trimmed := strings.TrimSpace(text)
		if trimmed == "" {
			continue
		}
		nonEmpty = append(nonEmpty, trimmed)
		positions = append(positions, i)
	}
	if len(nonEmpty) == 0 {
		return out, "", nil
	}
	fill := func(translated []string) error {
		if len(translated) != len(nonEmpty) {
			return fmt.Errorf("translate batch returned %d results for %d inputs", len(translated), len(nonEmpty))
		}
		for i, pos := range positions {
			out[pos] = strings.TrimSpace(translated[i])
		}
		return nil
	}

	budgetCtx, cancel := context.WithTimeout(ctx, pluginTranslateTotalBudget)
	defer cancel()
	var errs []string
	for _, channel := range normalized {
		pluginID, providerID, ok := ai.ParsePluginTranslateChannel(channel)
		if !ok {
			continue
		}
		translated, err := translateViaPluginChannel(budgetCtx, pluginID, providerID, nonEmpty, targetLang)
		if err == nil {
			if fillErr := fill(translated); fillErr == nil {
				return out, channel, nil
			} else {
				err = fillErr
			}
		}
		errs = append(errs, fmt.Sprintf("%s: %v", channel, err))
	}
	return nil, "", fmt.Errorf("all translate channels failed (%s)", strings.Join(errs, "; "))
}
