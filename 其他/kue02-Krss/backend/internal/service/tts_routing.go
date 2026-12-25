package service

import (
	"net/url"
	"strings"
)

// TTS Realtime 路由判定（issue #16）。
//
// 背景：OpenAI 官方端点（api.openai.com）的 tts-1、tts-1-hd、gpt-4o-mini-tts
// 及快照模型将于 2027-01-06 从标准 API 下线，/v1/audio/speech 不再提供替代模型；
// 唯一官方迁移路径是 Realtime API 的 gpt-realtime-2.1-mini（不支持 /audio/speech）。
// 自建或第三方兼容 /audio/speech 的服务不受影响，继续沿用 tts-1 等旧模型。
//
// 本文件只做纯判定，不发请求；handler 复用这里的默认模型与路由结果。

// RealtimeDefaultModel 是 OpenAI 官方端点在 Realtime API 上的默认 TTS 模型。
const RealtimeDefaultModel = "gpt-realtime-2.1-mini"

// DefaultTTSVoice 是云端朗读缺省音色（/audio/speech 与 Realtime API 都支持）。
const DefaultTTSVoice = "alloy"

// RealtimeVoices 是 Realtime API 内置可用音色；nova/onyx/fable 等旧 /audio/speech 音色在 Realtime 上不可用。
var RealtimeVoices = []string{
	"alloy", "ash", "ballad", "coral", "echo",
	"sage", "shimmer", "verse", "marin", "cedar",
}

// IsRealtimeVoice 判断音色是否在 Realtime API 内置音色清单内（大小写不敏感）。
func IsRealtimeVoice(voice string) bool {
	v := strings.ToLower(strings.TrimSpace(voice))
	for _, allowed := range RealtimeVoices {
		if v == allowed {
			return true
		}
	}
	return false
}

// legacySpeechModels 是 2027-01-06 从 OpenAI 标准 API 下线的 /audio/speech 模型清单。
// 命中清单且上游为官方端点时，平滑改写为 RealtimeDefaultModel 走 Realtime API。
var legacySpeechModels = map[string]struct{}{
	"tts-1":                      {},
	"tts-1-hd":                   {},
	"gpt-4o-mini-tts":            {},
	"gpt-4o-mini-tts-2025-03-20": {},
	"gpt-4o-mini-tts-2025-12-15": {},
}

// IsRealtimeModel 判断模型名是否显式指向 Realtime API 模型（gpt-realtime 前缀，大小写不敏感）。
func IsRealtimeModel(model string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(model)), "gpt-realtime")
}

// IsOpenAIOfficialHost 判断 baseURL 是否指向 OpenAI 官方端点（api.openai.com，忽略端口与路径）。
func IsOpenAIOfficialHost(baseURL string) bool {
	u, err := url.Parse(strings.TrimSpace(baseURL))
	if err != nil || u.Hostname() == "" {
		return false
	}
	return strings.ToLower(u.Hostname()) == "api.openai.com"
}

// DefaultTTSModel 按上游 baseURL 决定缺省模型：官方端点 → Realtime 模型；其余兼容服务 → tts-1。
// 用户显式设置了 ai.tts_model 时，调用方应优先使用显式值，不走这里。
func DefaultTTSModel(baseURL string) string {
	if IsOpenAIOfficialHost(baseURL) {
		return RealtimeDefaultModel
	}
	return "tts-1"
}

// RouteTTS 判定一次合成该走哪条上游路径。
//
// 返回 useRealtime=true 表示走 Realtime API WebSocket；resolvedModel 为实际发给上游的模型：
//   - 模型名以 gpt-realtime 开头：Realtime 路径，模型原样保留；
//   - 官方端点 + 下线清单内的旧模型：Realtime 路径，模型改写为 RealtimeDefaultModel（老配置平滑续用）；
//   - 其余：保持现有 /audio/speech 代理，模型原样返回。
func RouteTTS(baseURL, model string) (useRealtime bool, resolvedModel string) {
	model = strings.TrimSpace(model)
	if IsRealtimeModel(model) {
		return true, model
	}
	if IsOpenAIOfficialHost(baseURL) {
		if _, ok := legacySpeechModels[strings.ToLower(model)]; ok {
			return true, RealtimeDefaultModel
		}
	}
	return false, model
}
