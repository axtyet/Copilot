package assistant

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"

	"github.com/chenhg5/linker/internal/api"
)

// openAI calls an OpenAI-compatible Chat Completions endpoint (OpenAI,
// DeepSeek, Qwen, OpenRouter, Ollama, LM Studio, ...), or OpenAI's
// Responses API (responses.go), with streaming and function tools, over
// plain HTTP.
type openAI struct{ c providerConfig }

type oaMessage struct {
	Role    string  `json:"role"`
	Content *string `json:"content"`
	// Reasoning goes back only to the service that gave it (histMsg).
	Reasoning  string       `json:"reasoning_content,omitempty"`
	ToolCalls  []oaToolCall `json:"tool_calls,omitempty"`
	ToolCallID string       `json:"tool_call_id,omitempty"`
}

type oaToolCall struct {
	Index    *int   `json:"index,omitempty"`
	ID       string `json:"id,omitempty"`
	Type     string `json:"type,omitempty"`
	Function struct {
		Name      string `json:"name,omitempty"`
		Arguments string `json:"arguments"`
	} `json:"function"`
	Extra json.RawMessage `json:"extra_content,omitempty"`
}

func strp(s string) *string { return &s }

// openAIMessages is the history in Chat Completions form, for the service
// at base.
func openAIMessages(system string, h []histMsg, base string) []oaMessage {
	out := []oaMessage{}
	if system != "" {
		out = append(out, oaMessage{Role: "system", Content: strp(system)})
	}
	for _, m := range h {
		if m.Role == "assistant" {
			am := oaMessage{Role: "assistant"}
			if m.Text != "" || len(m.Calls) == 0 {
				am.Content = strp(m.Text)
			}
			if m.From == base {
				am.Reasoning = m.Reasoning
			}
			for _, c := range m.Calls {
				tc := oaToolCall{ID: c.ID, Type: "function"}
				tc.Function.Name, tc.Function.Arguments = c.Name, string(c.Input)
				if c.From == base { // another service may refuse a field it does not know
					tc.Extra = c.Extra
				}
				am.ToolCalls = append(am.ToolCalls, tc)
			}
			out = append(out, am)
			continue
		}
		for _, r := range m.Results {
			out = append(out, oaMessage{Role: "tool", ToolCallID: r.ID, Content: strp(r.Content)})
		}
		if m.Text != "" {
			out = append(out, oaMessage{Role: "user", Content: strp(m.Text)})
		}
	}
	return out
}

// The request formats of the openai provider (settings: openai_api).
const (
	// APIAuto: Chat Completions, and the Responses API for a model the
	// service sent there (needsResponses), remembered per model.
	APIAuto            = "auto"
	APIChatCompletions = "chat_completions"
	APIResponses       = "responses"
)

// ReasoningEfforts are the reasoning_effort values Linker sends; "" leaves
// the service's default.
var ReasoningEfforts = []string{"none", "minimal", "low", "medium", "high", "xhigh"}

func (p *openAI) base() string {
	base := strings.TrimRight(p.c.BaseURL, "/")
	if base == "" {
		base = DefaultOpenAIBase
	}
	return base
}

func (p *openAI) call(ctx context.Context, req request, onText func(string)) (reply, error) {
	switch {
	case p.c.API == APIResponses:
		return p.callResponses(ctx, req, onText)
	case p.c.API == APIChatCompletions:
		return p.callChat(ctx, req, onText)
	case p.c.Learned != nil && p.c.Learned(req.Model):
		return p.callResponses(ctx, req, onText)
	}
	r, err := p.callChat(ctx, req, onText)
	var pe *providerError
	if errors.As(err, &pe) && needsResponses(pe) {
		// This model takes its tools only through the Responses API:
		// ask there, and from now on first.
		r, err = p.callResponses(ctx, req, onText)
		if err == nil && p.c.Learn != nil {
			p.c.Learn(req.Model)
		}
	}
	return r, err
}

// needsResponses says whether a refused Chat Completions call names the
// Responses API as the way: OpenAI answers newer reasoning models' calls
// with function tools with a 400 "function tools conflict with the
// default reasoning_effort in Chat Completions ... check /v1/responses".
func needsResponses(pe *providerError) bool {
	if pe.status != http.StatusBadRequest {
		return false
	}
	d := strings.ToLower(pe.detail)
	return strings.Contains(d, "/v1/responses") ||
		(strings.Contains(d, "function tools") && strings.Contains(d, "reasoning_effort"))
}

// post sends body to base+path and returns the streaming answer, or the
// service's error.
func (p *openAI) post(ctx context.Context, path string, body any, model string) (*http.Response, error) {
	b, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}
	hreq, err := http.NewRequestWithContext(ctx, http.MethodPost, p.base()+path, bytes.NewReader(b))
	if err != nil {
		return nil, &providerError{code: api.ReasonAssistantProvider, message: "the base URL is not valid"}
	}
	hreq.Header.Set("Content-Type", "application/json")
	hreq.Header.Set("Accept", "text/event-stream")
	if p.c.Key != "" {
		hreq.Header.Set("Authorization", "Bearer "+p.c.Key)
	}
	hc := p.c.HTTP
	if hc == nil {
		hc = http.DefaultClient
	}
	resp, err := hc.Do(hreq)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return nil, err
		}
		return nil, &providerError{code: api.ReasonAssistantNetwork, message: "the model service could not be reached"}
	}
	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<16))
		resp.Body.Close()
		return nil, httpError(resp.StatusCode, b, model, p.c.Key)
	}
	return resp, nil
}

func (p *openAI) callChat(ctx context.Context, req request, onText func(string)) (reply, error) {
	type fn struct {
		Name        string         `json:"name"`
		Description string         `json:"description"`
		Parameters  map[string]any `json:"parameters"`
	}
	type tool struct {
		Type     string `json:"type"`
		Function fn     `json:"function"`
	}
	base := p.base()
	body := map[string]any{
		"model":          req.Model,
		"messages":       openAIMessages(req.System, req.Messages, base),
		"stream":         true,
		"stream_options": map[string]any{"include_usage": true},
	}
	if p.c.Reasoning != "" {
		body["reasoning_effort"] = p.c.Reasoning
	}
	if len(req.Tools) > 0 {
		var tools []tool
		for _, t := range req.Tools {
			s := map[string]any{"type": "object"}
			for k, v := range t.Schema {
				s[k] = v
			}
			tools = append(tools, tool{Type: "function", Function: fn{Name: t.Name, Description: t.Description, Parameters: s}})
		}
		body["tools"] = tools
		body["tool_choice"] = "auto"
	}
	resp, err := p.post(ctx, "/chat/completions", body, req.Model)
	if err != nil {
		return reply{}, err
	}
	defer resp.Body.Close()
	r := reply{Stop: "end"}
	var reasoning strings.Builder // not the answer: never shown or counted as text
	calls := map[int]*toolCall{}
	at := map[int]int{} // the service's index of a call: its place in calls
	args := map[int]*strings.Builder{}
	sc := bufio.NewScanner(resp.Body)
	sc.Buffer(make([]byte, 64<<10), 4<<20)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if data == "[DONE]" {
			break
		}
		var chunk struct {
			Choices []struct {
				Delta struct {
					Content   string       `json:"content"`
					Reasoning string       `json:"reasoning_content"`
					ToolCalls []oaToolCall `json:"tool_calls"`
				} `json:"delta"`
				FinishReason string `json:"finish_reason"`
			} `json:"choices"`
			Usage *struct {
				Prompt     int64 `json:"prompt_tokens"`
				Completion int64 `json:"completion_tokens"`
				Details    struct {
					Cached int64 `json:"cached_tokens"`
				} `json:"prompt_tokens_details"`
			} `json:"usage"`
		}
		if json.Unmarshal([]byte(data), &chunk) != nil {
			continue
		}
		if chunk.Usage != nil {
			r.Usage.Input = chunk.Usage.Prompt - chunk.Usage.Details.Cached
			r.Usage.CacheRead = chunk.Usage.Details.Cached
			r.Usage.Output = chunk.Usage.Completion
		}
		for _, ch := range chunk.Choices {
			reasoning.WriteString(ch.Delta.Reasoning)
			if ch.Delta.Content != "" {
				r.Text += ch.Delta.Content
				if onText != nil {
					onText(r.Text)
				}
			}
			for i, tc := range ch.Delta.ToolCalls {
				idx := i
				if tc.Index != nil {
					idx = *tc.Index
				}
				n, seen := at[idx]
				// Gemini gives calls made together the same index: another
				// id with a name is another call.
				if !seen || (tc.ID != "" && tc.Function.Name != "" && calls[n].ID != "" && calls[n].ID != tc.ID) {
					n = len(calls)
					at[idx] = n
					calls[n], args[n] = &toolCall{}, &strings.Builder{}
				}
				c := calls[n]
				if tc.ID != "" {
					c.ID = tc.ID
				}
				if tc.Function.Name != "" {
					c.Name = tc.Function.Name
				}
				if len(tc.Extra) > 0 && string(tc.Extra) != "null" {
					c.Extra, c.From = tc.Extra, base
				}
				args[n].WriteString(tc.Function.Arguments)
			}
			switch ch.FinishReason {
			case "length":
				r.Stop = "max_tokens"
			case "content_filter":
				r.Stop = "refusal"
			}
		}
	}
	if err := sc.Err(); err != nil {
		if errors.Is(err, context.Canceled) || ctx.Err() != nil {
			return reply{}, ctx.Err()
		}
		return reply{}, &providerError{code: api.ReasonAssistantNetwork, message: "the answer broke off"}
	}
	if reasoning.Len() > 0 {
		r.Reasoning, r.From = reasoning.String(), base
	}
	idx := make([]int, 0, len(calls))
	for i := range calls {
		idx = append(idx, i)
	}
	sort.Ints(idx)
	for _, i := range idx {
		c := calls[i]
		in := strings.TrimSpace(args[i].String())
		if in == "" {
			in = "{}"
		}
		c.Input = json.RawMessage(in)
		if c.ID == "" {
			c.ID = fmt.Sprintf("call_%d", i)
		}
		r.Calls = append(r.Calls, *c)
	}
	if len(r.Calls) > 0 && r.Stop == "end" {
		r.Stop = "tool_use"
	}
	return r, nil
}
