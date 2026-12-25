package ai

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

// DefaultTypeSafeBaseURL 官方 TypeSafe 服务地址。
const DefaultTypeSafeBaseURL = "https://api.typesafe.ai/v1"

// ErrTypeSafeUnsupported：TypeSafe 只做 System One（Jev）的类型化判定，不提供聊天补全。
// 摘要（SummarizeStream）/ 通用补全（Complete）落到 typesafe 提供商时统一返回它，
// 让上层明确「这个场景不支持 TypeSafe」，而不是发一个注定失败的请求。
var ErrTypeSafeUnsupported = errors.New("TypeSafe 不支持聊天补全，请在质量打分场景使用")

// TypeSafeProvider 官方 TypeSafe（Jev / System One）适配器。
// 它实现 Provider 接口，但 Complete / SummarizeStream 一律返回 ErrTypeSafeUnsupported，
// 真正的用法是 Ask：一次请求带多个「问题」，每个问题给出 noul / choice / score 等类型化判定。
type TypeSafeProvider struct {
	apiKey     string
	baseURL    string
	model      string
	httpClient *http.Client
	// proxyLabel 本次调用实际走的代理（"direct" 或 host:port），仅用于错误提示。
	proxyLabel string
}

// NewTypeSafeProvider 构造 TypeSafe 提供商。
// apiKey 必填；baseURL 为空回落官方地址；model 必填。
func NewTypeSafeProvider(apiKey, baseURL, model string, httpClient *http.Client) (*TypeSafeProvider, error) {
	if strings.TrimSpace(apiKey) == "" {
		return nil, ErrMissingAPIKey
	}
	baseURL = normalizeTypeSafeBaseURL(baseURL)
	if strings.TrimSpace(model) == "" {
		return nil, ErrMissingModel
	}
	client := httpClient
	if client == nil {
		client = &http.Client{Timeout: 30 * time.Second}
	}
	return &TypeSafeProvider{
		apiKey:     apiKey,
		baseURL:    baseURL,
		model:      model,
		httpClient: client,
		proxyLabel: "direct",
	}, nil
}

// normalizeTypeSafeBaseURL 归一到以单个 /v1 结尾，兼容用户已存的多种写法
// （https://api.typesafe.ai、.../v1、.../v1/、.../v1/v1），避免 Ask 拼出重复的 /v1。
func normalizeTypeSafeBaseURL(raw string) string {
	base := strings.TrimRight(strings.TrimSpace(raw), "/")
	if base == "" {
		base = DefaultTypeSafeBaseURL
	}
	for strings.HasSuffix(base, "/v1/v1") {
		base = strings.TrimSuffix(base, "/v1")
	}
	if !strings.HasSuffix(base, "/v1") {
		base += "/v1"
	}
	return base
}

// SetProxyLabel 记录本次调用实际走的代理（"direct" 或 host:port），仅用于错误提示。
func (p *TypeSafeProvider) SetProxyLabel(label string) {
	if strings.TrimSpace(label) == "" {
		label = "direct"
	}
	p.proxyLabel = label
}

// Name 返回提供商类型标识。
func (p *TypeSafeProvider) Name() string { return ProviderTypeSafe }

// Test 发一个最小的 System One 请求验证连通性：state 放 "ping"，问一个 noul 判定的问题。
// 成功返回 "ok"（带模型名），让设置页的「测试连接」显示通过。
func (p *TypeSafeProvider) Test(ctx context.Context) (string, error) {
	resp, err := p.Ask(ctx, "ping", map[string]SystemOneQuestion{
		"ping": {Type: "noul", Instructions: "Is this a test ping?"},
	})
	if err != nil {
		return "", err
	}
	if resp == nil || len(resp.Answers) == 0 {
		return "", fmt.Errorf("TypeSafe 返回空响应")
	}
	return "ok (" + p.model + ")", nil
}

// Complete 不支持：TypeSafe 不做聊天补全。
func (p *TypeSafeProvider) Complete(ctx context.Context, systemPrompt, content string) (string, error) {
	return "", ErrTypeSafeUnsupported
}

// SummarizeStream 不支持：TypeSafe 不做聊天补全 / 流式摘要。
func (p *TypeSafeProvider) SummarizeStream(ctx context.Context, systemPrompt, content string) (<-chan string, <-chan error) {
	textCh := make(chan string)
	errCh := make(chan error, 1)
	go func() {
		defer close(textCh)
		errCh <- ErrTypeSafeUnsupported
		close(errCh)
	}()
	return textCh, errCh
}

// —— System One 请求/响应结构 ——

// SystemOneQuestion 一个类型化问题。
// type 支持：noul（0..1 概率）、choice（分类选项）、score（有序等级打分）。
// Criteria 视 type 而定，用 any 透传：
//   - score：有序字符串数组（从低到高，2–10 档），数组下标即分数，0 到 len-1；
//   - choice：值→说明 的 map（文档要求就是 map）；
//   - noul：可不传。
type SystemOneQuestion struct {
	Type         string `json:"type"`
	Instructions string `json:"instructions"`
	Criteria     any    `json:"criteria,omitempty"`
}

// SystemOneRequest System One 请求体：一份 state + 一组问题。
type SystemOneRequest struct {
	Model     string                       `json:"model"`
	State     any                          `json:"state"`
	Questions map[string]SystemOneQuestion `json:"questions"`
}

// SystemOneAnswer 单个问题的答案，字段随问题 type 不同而出现。
// Legend：score 类型的「分数→等级描述」映射，真实响应是对象（{"0":"...","1":"..."}），
// 所以用 map[string]any 解析；用空对象/字符串会 unmarshal 失败。
type SystemOneAnswer struct {
	Type          string             `json:"type,omitempty"`
	Noul          *float64           `json:"noul,omitempty"`
	Choice        string             `json:"choice,omitempty"`
	Score         *float64           `json:"score,omitempty"`
	Legend        map[string]any     `json:"legend,omitempty"`
	Probabilities map[string]float64 `json:"probabilities,omitempty"`
	Confidence    *float64           `json:"confidence,omitempty"`
}

// SystemOneResponse System One 响应体：key 对应请求里的 questions。
type SystemOneResponse struct {
	Answers map[string]SystemOneAnswer `json:"answers"`
	Usage   map[string]any             `json:"usage,omitempty"`
}

// Ask 调用 POST {baseURL}/v1/systemone，返回解析后的结构。
// state 可以是任意 JSON 可序列化值（这里用 string / map）。非 2xx 返回带状态码与响应体片段。
func (p *TypeSafeProvider) Ask(ctx context.Context, state any, questions map[string]SystemOneQuestion) (*SystemOneResponse, error) {
	reqBody := SystemOneRequest{
		Model:     p.model,
		State:     state,
		Questions: questions,
	}
	payload, err := json.Marshal(reqBody)
	if err != nil {
		return nil, fmt.Errorf("marshal typesafe request: %w", err)
	}

	endpoint := p.baseURL + "/systemone"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return nil, fmt.Errorf("build typesafe request: %w", err)
	}
	req.Header.Set("Authorization", "Bearer "+p.apiKey)
	req.Header.Set("Content-Type", "application/json")

	resp, err := p.httpClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("typesafe request failed: %w", err)
	}
	defer func() {
		_ = resp.Body.Close()
	}()

	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, fmt.Errorf("read typesafe response: %w", err)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		snippet := strings.TrimSpace(string(body))
		if len(snippet) > 300 {
			snippet = snippet[:300] + "…"
		}
		label := p.proxyLabel
		if label == "" {
			label = "direct"
		}
		msg := fmt.Sprintf("typesafe 返回状态 %d（proxy=%s）: %s", resp.StatusCode, label, snippet)
		if resp.StatusCode == 451 {
			msg += "；该地区不可用，请为 *.typesafe.ai 配域名代理规则或打开「AI 请求走代理」"
		}
		return nil, errors.New(msg)
	}

	var out SystemOneResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("decode typesafe response: %w", err)
	}
	return &out, nil
}
