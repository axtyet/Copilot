package assistant

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/chenhg5/linker/internal/api"
)

// OpenAI's Responses API (/v1/responses): what newer OpenAI models take
// function tools through. Linker keeps nothing on the service (store:
// false) and sends the whole conversation each time, as with Chat
// Completions. A reasoning model's reasoning comes back encrypted and is
// sent back unchanged, only to the service it came from.

// rsRaw is an assistant message's Responses output items, kept in
// histMsg.Raw.
type rsRaw struct {
	Responses []json.RawMessage `json:"responses"`
}

// responsesInput is the history as Responses input items, for the service
// at base.
func responsesInput(h []histMsg, base string) []any {
	out := []any{}
	for _, m := range h {
		if m.Role == "assistant" {
			var raw rsRaw
			if m.From == base && len(m.Raw) > 0 && json.Unmarshal(m.Raw, &raw) == nil && len(raw.Responses) > 0 {
				out = append(out, replayItems(raw.Responses)...)
				continue
			}
			if m.Text != "" {
				out = append(out, map[string]any{"role": "assistant", "content": m.Text})
			}
			for _, c := range m.Calls {
				out = append(out, map[string]any{"type": "function_call", "call_id": c.ID, "name": c.Name, "arguments": string(c.Input)})
			}
			continue
		}
		for _, r := range m.Results {
			out = append(out, map[string]any{"type": "function_call_output", "call_id": r.ID, "output": r.Content})
		}
		if m.Text != "" {
			out = append(out, map[string]any{"role": "user", "content": m.Text})
		}
	}
	return out
}

// replayItems are output items as the next request's input. Nothing is
// stored on the service, so no item may point at one there: ids go,
// except a reasoning item's, which goes back with its encrypted content
// (and is left out without it).
func replayItems(items []json.RawMessage) []any {
	var out []any
	for _, it := range items {
		var m map[string]any
		if json.Unmarshal(it, &m) != nil {
			continue
		}
		switch m["type"] {
		case "reasoning":
			if s, _ := m["encrypted_content"].(string); s == "" {
				continue
			}
		case "message", "function_call":
			delete(m, "id")
		default:
			continue
		}
		delete(m, "status")
		out = append(out, m)
	}
	return out
}

func (p *openAI) callResponses(ctx context.Context, req request, onText func(string)) (reply, error) {
	base := p.base()
	body := map[string]any{
		"model":   req.Model,
		"input":   responsesInput(req.Messages, base),
		"stream":  true,
		"store":   false,
		"include": []string{"reasoning.encrypted_content"},
	}
	if req.System != "" {
		body["instructions"] = req.System
	}
	if p.c.Reasoning != "" {
		body["reasoning"] = map[string]any{"effort": p.c.Reasoning}
	}
	if len(req.Tools) > 0 {
		var tools []map[string]any
		for _, t := range req.Tools {
			s := map[string]any{"type": "object"}
			for k, v := range t.Schema {
				s[k] = v
			}
			// strict is on by default here, and Linker's schemas are not
			// written for it (optional fields).
			tools = append(tools, map[string]any{"type": "function", "name": t.Name, "description": t.Description, "parameters": s, "strict": false})
		}
		body["tools"] = tools
		body["tool_choice"] = "auto"
	}
	resp, err := p.post(ctx, "/responses", body, req.Model)
	if err != nil {
		return reply{}, err
	}
	defer resp.Body.Close()
	r := reply{Stop: "end"}
	var items []json.RawMessage
	var failed *providerError
	sc := bufio.NewScanner(resp.Body)
	sc.Buffer(make([]byte, 64<<10), 16<<20)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if data == "[DONE]" {
			break
		}
		var ev struct {
			Type     string          `json:"type"`
			Delta    string          `json:"delta"`
			Item     json.RawMessage `json:"item"`
			Code     any             `json:"code"`
			Message  string          `json:"message"`
			Response struct {
				Status     string `json:"status"`
				Incomplete *struct {
					Reason string `json:"reason"`
				} `json:"incomplete_details"`
				Error *struct {
					Code    any    `json:"code"`
					Message string `json:"message"`
				} `json:"error"`
				Usage *struct {
					Input   int64 `json:"input_tokens"`
					Output  int64 `json:"output_tokens"`
					Details struct {
						Cached int64 `json:"cached_tokens"`
					} `json:"input_tokens_details"`
				} `json:"usage"`
			} `json:"response"`
		}
		if json.Unmarshal([]byte(data), &ev) != nil {
			continue
		}
		switch ev.Type {
		case "response.output_text.delta":
			if ev.Delta != "" {
				r.Text += ev.Delta
				if onText != nil {
					onText(r.Text)
				}
			}
		case "response.output_item.done":
			if len(ev.Item) > 0 {
				items = append(items, ev.Item)
			}
		case "response.completed", "response.incomplete", "response.failed":
			if u := ev.Response.Usage; u != nil {
				r.Usage.Input = u.Input - u.Details.Cached
				r.Usage.CacheRead = u.Details.Cached
				r.Usage.Output = u.Output
			}
			if in := ev.Response.Incomplete; in != nil {
				switch in.Reason {
				case "max_output_tokens":
					r.Stop = "max_tokens"
				case "content_filter":
					r.Stop = "refusal"
				}
			}
			if e := ev.Response.Error; ev.Type == "response.failed" && e != nil {
				failed = streamError(word(e.Code), e.Message, req.Model, p.c.Key)
			}
		case "error":
			failed = streamError(word(ev.Code), ev.Message, req.Model, p.c.Key)
		}
	}
	if err := sc.Err(); err != nil {
		if errors.Is(err, context.Canceled) || ctx.Err() != nil {
			return reply{}, ctx.Err()
		}
		return reply{}, &providerError{code: api.ReasonAssistantNetwork, message: "the answer broke off"}
	}
	if failed != nil {
		return reply{}, failed
	}
	for _, it := range items {
		var fc struct {
			Type      string `json:"type"`
			CallID    string `json:"call_id"`
			Name      string `json:"name"`
			Arguments string `json:"arguments"`
		}
		if json.Unmarshal(it, &fc) != nil || fc.Type != "function_call" {
			continue
		}
		in := strings.TrimSpace(fc.Arguments)
		if in == "" {
			in = "{}"
		}
		if fc.CallID == "" {
			fc.CallID = fmt.Sprintf("call_%d", len(r.Calls))
		}
		r.Calls = append(r.Calls, toolCall{ID: fc.CallID, Name: fc.Name, Input: json.RawMessage(in)})
	}
	if len(items) > 0 {
		r.Raw, _ = json.Marshal(rsRaw{Responses: items})
		r.From = base
	}
	if len(r.Calls) > 0 && r.Stop == "end" {
		r.Stop = "tool_use"
	}
	return r, nil
}

// streamError is an error the service sent in the stream, after HTTP 200.
func streamError(code, message, model, key string) *providerError {
	b, _ := json.Marshal(map[string]any{"error": map[string]any{"code": code, "message": message}})
	pe := httpError(500, b, model, key)
	pe.status = 0
	pe.message = "the model service stopped with an error"
	if pe.detail != "" {
		pe.message += ": " + pe.detail
	}
	pe.missing = modelMissing(404, pe.detail)
	return pe
}
