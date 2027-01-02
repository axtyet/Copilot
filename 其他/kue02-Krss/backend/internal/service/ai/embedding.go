package ai

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// EmbeddingConfig 调一次 OpenAI 兼容 /embeddings 端点所需的配置。
//
// 与聊天补全的 Config 分开：embedding 只认 openai / compatible 两种 provider，
// anthropic / typesafe 没有 OpenAI 兼容的 /embeddings 接口（调用方在场景解析时就要拒绝）。
type EmbeddingConfig struct {
	Provider     string
	ProviderName string
	APIKey       string
	BaseURL      string
	Model        string
	HTTPClient   *http.Client
}

// ErrEmbeddingProviderUnsupported 当前 provider 类型不支持 embedding。
var ErrEmbeddingProviderUnsupported = errors.New("embedding requires an openai or compatible provider")

// SupportsEmbeddingProvider 该 provider 类型能否调 /embeddings。
func SupportsEmbeddingProvider(provider string) bool {
	return provider == ProviderOpenAI || provider == ProviderCompatible
}

// Validate 校验 embedding 配置。APIKey 允许为空：本地 Ollama / LM Studio / TEI 不需要密钥。
func (c EmbeddingConfig) Validate() error {
	if !SupportsEmbeddingProvider(c.Provider) {
		return ErrEmbeddingProviderUnsupported
	}
	if strings.TrimSpace(c.BaseURL) == "" {
		return ErrMissingBaseURL
	}
	if strings.TrimSpace(c.Model) == "" {
		return ErrMissingModel
	}
	return nil
}

// EmbeddingEndpoint 把用户填的 baseURL 拼成 /embeddings 完整地址。
// 约定与 OpenAI SDK 一致：baseURL 形如 https://api.openai.com/v1（含版本段）；
// 已经以 /embeddings 结尾时原样使用（少数网关直接给端点）。
func EmbeddingEndpoint(baseURL string) string {
	trimmed := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if trimmed == "" {
		return ""
	}
	if strings.HasSuffix(trimmed, "/embeddings") {
		return trimmed
	}
	return trimmed + "/embeddings"
}

type embeddingRequest struct {
	Model string   `json:"model"`
	Input []string `json:"input"`
}

type embeddingResponse struct {
	Data []struct {
		Index     int       `json:"index"`
		Embedding []float64 `json:"embedding"`
	} `json:"data"`
	Model string `json:"model"`
	Usage struct {
		PromptTokens int `json:"prompt_tokens"`
		TotalTokens  int `json:"total_tokens"`
	} `json:"usage"`
	Error json.RawMessage `json:"error"`
}

// EmbeddingResult 一次 /embeddings 调用的结果。Vectors 与请求 inputs 一一对应。
type EmbeddingResult struct {
	Vectors      [][]float64
	Model        string
	PromptTokens int
}

// Embed 调 OpenAI 兼容 POST {base}/embeddings，返回与 inputs 等长的向量数组。
//
// 注意：不发送 dimensions 字段（部分模型/网关不支持）；批大小由调用方按 provider 限制切分
// （DashScope text-embedding-v4 单次最多 10 行，默认 batch 10 就是为它留的余量）。
func Embed(ctx context.Context, cfg EmbeddingConfig, inputs []string) (EmbeddingResult, error) {
	if err := cfg.Validate(); err != nil {
		return EmbeddingResult{}, err
	}
	if len(inputs) == 0 {
		return EmbeddingResult{Model: cfg.Model}, nil
	}
	base := normalizeBaseURL(cfg.BaseURL)
	body, err := json.Marshal(embeddingRequest{Model: cfg.Model, Input: inputs})
	if err != nil {
		return EmbeddingResult{}, fmt.Errorf("marshal embedding request: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, EmbeddingEndpoint(base), bytes.NewReader(body))
	if err != nil {
		return EmbeddingResult{}, fmt.Errorf("build embedding request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	if key := strings.TrimSpace(cfg.APIKey); key != "" {
		req.Header.Set("Authorization", "Bearer "+key)
	}

	client := cfg.HTTPClient
	if client == nil {
		client = http.DefaultClient
	}
	resp, err := client.Do(req)
	if err != nil {
		return EmbeddingResult{}, fmt.Errorf("embedding request failed: %w", err)
	}
	defer resp.Body.Close()

	// 响应体上限 32MB：一次最多几十条 × 几千维 float 文本，正常远小于这个值。
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return EmbeddingResult{}, fmt.Errorf("read embedding response: %w", err)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return EmbeddingResult{}, &EmbeddingHTTPError{
			StatusCode: resp.StatusCode,
			Body:       summarizeEmbeddingErrorBody(raw),
			RetryAfter: parseEmbeddingRetryAfter(resp.Header.Get("Retry-After"), time.Now()),
		}
	}

	var parsed embeddingResponse
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return EmbeddingResult{}, fmt.Errorf("decode embedding response: %w", err)
	}
	if len(parsed.Error) > 0 && string(parsed.Error) != "null" {
		return EmbeddingResult{}, fmt.Errorf("embedding upstream error: %s", summarizeEmbeddingErrorBody(parsed.Error))
	}
	if len(parsed.Data) != len(inputs) {
		return EmbeddingResult{}, fmt.Errorf("embedding response returned %d vectors for %d inputs", len(parsed.Data), len(inputs))
	}
	vectors := make([][]float64, len(inputs))
	dim := 0
	for _, item := range parsed.Data {
		if item.Index < 0 || item.Index >= len(inputs) {
			return EmbeddingResult{}, fmt.Errorf("embedding response index %d out of range", item.Index)
		}
		if vectors[item.Index] != nil {
			return EmbeddingResult{}, fmt.Errorf("embedding response duplicated index %d", item.Index)
		}
		if len(item.Embedding) == 0 {
			return EmbeddingResult{}, fmt.Errorf("embedding response index %d is empty", item.Index)
		}
		if dim == 0 {
			dim = len(item.Embedding)
		} else if len(item.Embedding) != dim {
			return EmbeddingResult{}, fmt.Errorf("embedding dimension mismatch: got %d, want %d", len(item.Embedding), dim)
		}
		for _, value := range item.Embedding {
			if math.IsNaN(value) || math.IsInf(value, 0) {
				return EmbeddingResult{}, fmt.Errorf("embedding response contains non-finite value")
			}
		}
		vectors[item.Index] = item.Embedding
	}
	model := strings.TrimSpace(parsed.Model)
	if model == "" {
		model = cfg.Model
	}
	promptTokens := parsed.Usage.PromptTokens
	if promptTokens == 0 {
		promptTokens = parsed.Usage.TotalTokens
	}
	return EmbeddingResult{Vectors: vectors, Model: model, PromptTokens: promptTokens}, nil
}

// EmbeddingHTTPError 上游返回非 2xx：保留状态码（调用方按 401/403/429/5xx 分类退避）与可读消息。
type EmbeddingHTTPError struct {
	StatusCode int
	Body       string
	// RetryAfter 上游 Retry-After（秒或 HTTP 日期）换算的冷却时间；未提供 / 非法为 0，上限 60 秒。
	RetryAfter time.Duration
}

// parseEmbeddingRetryAfter 解析 Retry-After：支持秒数与 HTTP 日期，封顶 60 秒（设计 §8）。
func parseEmbeddingRetryAfter(raw string, now time.Time) time.Duration {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return 0
	}
	var d time.Duration
	if secs, err := strconv.ParseInt(raw, 10, 64); err == nil {
		if secs <= 0 {
			return 0
		}
		d = time.Duration(secs) * time.Second
	} else if at, err := http.ParseTime(raw); err == nil {
		d = at.Sub(now)
	} else {
		return 0
	}
	if d <= 0 {
		return 0
	}
	if d > 60*time.Second {
		d = 60 * time.Second
	}
	return d
}

func (e *EmbeddingHTTPError) Error() string {
	if e.Body == "" {
		return fmt.Sprintf("embedding upstream returned HTTP %d", e.StatusCode)
	}
	return fmt.Sprintf("embedding upstream returned HTTP %d: %s", e.StatusCode, e.Body)
}

// summarizeEmbeddingErrorBody 把上游错误体压成一句可读文案：优先抽 {"error":{"message":...}}，
// 否则截断原文本；不把整页 HTML/JSON 原样抛给用户（与插件市场安装错误同口径）。
func summarizeEmbeddingErrorBody(raw []byte) string {
	text := strings.TrimSpace(string(raw))
	if text == "" {
		return ""
	}
	var envelope struct {
		Error   json.RawMessage `json:"error"`
		Message string          `json:"message"`
		Detail  string          `json:"detail"`
	}
	if json.Unmarshal(raw, &envelope) == nil {
		if len(envelope.Error) > 0 && string(envelope.Error) != "null" {
			var nested struct {
				Message string `json:"message"`
			}
			if json.Unmarshal(envelope.Error, &nested) == nil && strings.TrimSpace(nested.Message) != "" {
				return truncateErrorText(nested.Message)
			}
			var plain string
			if json.Unmarshal(envelope.Error, &plain) == nil && strings.TrimSpace(plain) != "" {
				return truncateErrorText(plain)
			}
		}
		if strings.TrimSpace(envelope.Message) != "" {
			return truncateErrorText(envelope.Message)
		}
		if strings.TrimSpace(envelope.Detail) != "" {
			return truncateErrorText(envelope.Detail)
		}
	}
	return truncateErrorText(text)
}

func truncateErrorText(text string) string {
	runes := []rune(strings.Join(strings.Fields(text), " "))
	const maxRunes = 240
	if len(runes) <= maxRunes {
		return string(runes)
	}
	return string(runes[:maxRunes]) + "…"
}
