package service

import "strings"

// PodcastTranscriptASRPreset 是字幕设置里可选的云端语音识别服务预设。
// 字段对前端公开；API Key 不在这里，单独保存在设置表并由服务端读取。
type PodcastTranscriptASRPreset struct {
	ID           string   `json:"id"`
	Name         string   `json:"name"`
	Protocol     string   `json:"protocol"`
	BaseURL      string   `json:"baseUrl"`
	DefaultModel string   `json:"defaultModel"`
	Models       []string `json:"models"`
	ChunkSeconds int      `json:"chunkSeconds"`
	NeedsKey     bool     `json:"needsKey"`
}

// PodcastTranscriptCloudConfig 是已保存的独立云端 ASR 配置（不回传 API Key）。
type PodcastTranscriptCloudConfig struct {
	Provider  string `json:"provider"`
	Protocol  string `json:"protocol"`
	BaseURL   string `json:"baseUrl"`
	Model     string `json:"model"`
	HasAPIKey bool   `json:"hasApiKey"`
}

const defaultCloudChunkSeconds = 600

// podcastASRPresets 与 SIP/SubCast 支持的云端识别服务保持一致；自定义项只要求兼容 OpenAI 协议。
var podcastASRPresets = []PodcastTranscriptASRPreset{
	{ID: "doubao", Name: "豆包语音（极速版）", Protocol: "doubao", BaseURL: "https://openspeech.bytedance.com/api/v3", DefaultModel: "bigmodel", Models: []string{"bigmodel"}, ChunkSeconds: 300, NeedsKey: true},
	{ID: "deepseek", Name: "DeepSeek", Protocol: "deepseek", BaseURL: "https://api.deepseek.com", DefaultModel: "asr", Models: []string{"asr"}, ChunkSeconds: 60, NeedsKey: true},
	{ID: "siliconflow", Name: "硅基流动", Protocol: "openai", BaseURL: "https://api.siliconflow.cn/v1", DefaultModel: "Qwen/Qwen3-ASR-1.7B", Models: []string{"Qwen/Qwen3-ASR-1.7B", "FunAudioLLM/SenseVoiceSmall", "XingChenAGI/XingChenASR-V3.2"}, ChunkSeconds: 20, NeedsKey: true},
	{ID: "groq", Name: "Groq", Protocol: "openai", BaseURL: "https://api.groq.com/openai/v1", DefaultModel: "whisper-large-v3-turbo", Models: []string{"whisper-large-v3-turbo", "whisper-large-v3"}, ChunkSeconds: 600, NeedsKey: true},
	{ID: "openai", Name: "OpenAI", Protocol: "openai", BaseURL: "https://api.openai.com/v1", DefaultModel: "gpt-4o-mini-transcribe", Models: []string{"gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"}, ChunkSeconds: 600, NeedsKey: true},
	{ID: "glm", Name: "智谱 GLM-ASR", Protocol: "openai", BaseURL: "https://open.bigmodel.cn/api/paas/v4", DefaultModel: "glm-asr-2512", Models: []string{"glm-asr-2512"}, ChunkSeconds: 25, NeedsKey: true},
	{ID: "stepfun", Name: "阶跃星辰", Protocol: "openai", BaseURL: "https://api.stepfun.com/v1", DefaultModel: "stepaudio-2.5-asr", Models: []string{"stepaudio-2.5-asr", "step-asr"}, ChunkSeconds: 20, NeedsKey: true},
	{ID: "custom", Name: "自定义（OpenAI 兼容）", Protocol: "openai", BaseURL: "", DefaultModel: "", Models: []string{}, ChunkSeconds: defaultCloudChunkSeconds, NeedsKey: false},
}

func findPodcastASRPreset(id string) *PodcastTranscriptASRPreset {
	normalized := strings.ToLower(strings.TrimSpace(id))
	for i := range podcastASRPresets {
		if podcastASRPresets[i].ID == normalized {
			return &podcastASRPresets[i]
		}
	}
	return nil
}

func podcastASRPresetsCopy() []PodcastTranscriptASRPreset {
	out := make([]PodcastTranscriptASRPreset, len(podcastASRPresets))
	copy(out, podcastASRPresets)
	return out
}
