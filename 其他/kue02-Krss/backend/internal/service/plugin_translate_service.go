package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service/ai"
)

// 插件翻译通道宿主侧（translate.text）：
// 把「内置免 key 通道」与「插件翻译 Provider（如 DeepL）」按用户在 AI 设置里的顺序统一轮询。
//
// 设计要点：
//   - 通道引用语法 plugin:<pluginId>.<providerId>（见 ai.ParsePluginTranslateChannel）；
//   - 插件进程只通过通用 InvokeCapability 调用，宿主不 import 任何具体插件包；
//   - 插件停用 / 卸载 / 未授权 / 进程不可达 ⇒ 该通道失败并继续尝试后续通道，
//     全部失败后由上层决定是否回退到模型（与内置通道失败同一条路径）。

// PluginTextTranslator 一次插件文本翻译调用。
type PluginTextTranslator func(ctx context.Context, pluginID, providerID string, req plugin.TranslateRequest) (plugin.TranslateResponse, error)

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
	resp, err := fn(ctx, pluginID, providerID, plugin.TranslateRequest{
		ProviderID: providerID,
		Texts:      texts,
		TargetLang: targetLang,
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

// translateFreeTextChannelsMixed 单段文本的混合通道轮询：按用户配置顺序依次尝试
// 内置通道组与插件通道，第一个成功即返回；全部失败返回汇总错误。
func translateFreeTextChannelsMixed(ctx context.Context, client *http.Client, channels []string, text, targetLang string) (string, string, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return "", "", nil
	}
	normalized := ai.NormalizeTranslateChannels(channels)
	if len(normalized) == 0 {
		return "", "", fmt.Errorf("no translate channel configured")
	}
	var errs []string
	for i := 0; i < len(normalized); {
		channel := normalized[i]
		if pluginID, providerID, ok := ai.ParsePluginTranslateChannel(channel); ok {
			out, err := translateViaPluginChannel(ctx, pluginID, providerID, []string{text}, targetLang)
			if err == nil {
				return out[0], channel, nil
			}
			errs = append(errs, fmt.Sprintf("%s: %v", channel, err))
			i++
			continue
		}
		// 连续的内置通道交给内置调度器（它负责冷却 / 限速 / 回退）。
		j := i
		group := make([]string, 0, len(normalized)-i)
		for j < len(normalized) && ai.IsFreeTranslateChannel(normalized[j]) {
			group = append(group, normalized[j])
			j++
		}
		if len(group) == 0 {
			i++
			continue
		}
		translated, used, err := ai.TranslateFreeTextChannelsWithChannel(ctx, client, group, text, targetLang)
		if err == nil {
			return translated, used, nil
		}
		errs = append(errs, err.Error())
		i = j
	}
	return "", "", fmt.Errorf("all translate channels failed (%s)", strings.Join(errs, "; "))
}

// translateFreeTextsChannelsMixed 批量文本的混合通道轮询（播客翻译等批量路径使用）：
// 与单段版同顺序；插件通道一次请求接收全部非空文本并返回逐项对应译文。
func translateFreeTextsChannelsMixed(ctx context.Context, client *http.Client, channels []string, texts []string, targetLang string) ([]string, string, error) {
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

	var errs []string
	for i := 0; i < len(normalized); {
		channel := normalized[i]
		if pluginID, providerID, ok := ai.ParsePluginTranslateChannel(channel); ok {
			translated, err := translateViaPluginChannel(ctx, pluginID, providerID, nonEmpty, targetLang)
			if err == nil {
				if fillErr := fill(translated); fillErr == nil {
					return out, channel, nil
				} else {
					err = fillErr
				}
			}
			errs = append(errs, fmt.Sprintf("%s: %v", channel, err))
			i++
			continue
		}
		j := i
		group := make([]string, 0, len(normalized)-i)
		for j < len(normalized) && ai.IsFreeTranslateChannel(normalized[j]) {
			group = append(group, normalized[j])
			j++
		}
		if len(group) == 0 {
			i++
			continue
		}
		translated, used, err := ai.TranslateFreeTextsChannelsWithChannel(ctx, client, group, nonEmpty, targetLang)
		if err == nil {
			if fillErr := fill(translated); fillErr == nil {
				return out, used, nil
			} else {
				err = fillErr
			}
		}
		errs = append(errs, err.Error())
		i = j
	}
	return nil, "", fmt.Errorf("all translate channels failed (%s)", strings.Join(errs, "; "))
}
