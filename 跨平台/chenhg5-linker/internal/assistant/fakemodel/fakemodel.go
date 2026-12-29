// Package fakemodel is a stand-in model service for tests and UI smoke
// runs: it speaks the streaming Anthropic Messages API, the OpenAI Chat
// Completions API and the OpenAI Responses API well enough for
// internal/assistant, answers from
// a script, and keeps every request body so tests can check what would
// have been sent.
package fakemodel

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
)

// Call is a tool call the fake model makes.
type Call struct {
	Name  string
	Input any
}

// Reply is one answer of the fake model.
type Reply struct {
	Text  string
	Calls []Call
	// Status, when not 0 or 200, answers with this HTTP error instead,
	// with Error as its message when set.
	Status int
	Error  string
	// Reasoning, for the Responses API, adds a reasoning item with this
	// as its encrypted content before the answer.
	Reasoning string
}

// Server answers model calls with Script. Script gets the call's number
// (from 0) and the request body; nil Script replies "OK".
type Server struct {
	Script func(n int, body []byte) Reply

	mu     sync.Mutex
	bodies [][]byte
	heads  []http.Header
	paths  []string
}

// Paths returns every request's URL path.
func (s *Server) Paths() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.paths...)
}

// Bodies returns every request body received so far.
func (s *Server) Bodies() [][]byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([][]byte(nil), s.bodies...)
}

// Headers returns every request's headers.
func (s *Server) Headers() []http.Header {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]http.Header(nil), s.heads...)
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	s.mu.Lock()
	n := len(s.bodies)
	s.bodies = append(s.bodies, body)
	s.heads = append(s.heads, r.Header.Clone())
	s.paths = append(s.paths, r.URL.Path)
	s.mu.Unlock()
	rep := Reply{Text: "OK"}
	if s.Script != nil {
		rep = s.Script(n, body)
	}
	if rep.Status != 0 && rep.Status != http.StatusOK {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(rep.Status)
		msg, typ := rep.Error, "invalid_request_error"
		if msg == "" {
			msg, typ = fmt.Sprintf("fake error %d", rep.Status), "error"
		}
		b, _ := json.Marshal(map[string]any{"type": "error", "error": map[string]any{"type": typ, "message": msg}})
		w.Write(b)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	switch {
	case strings.HasSuffix(r.URL.Path, "/messages"):
		anthropicStream(w, n, rep)
	case strings.HasSuffix(r.URL.Path, "/chat/completions"):
		openAIStream(w, n, rep)
	case strings.HasSuffix(r.URL.Path, "/responses"):
		responsesStream(w, n, rep)
	default:
		http.NotFound(w, r)
	}
}

func sse(w io.Writer, event string, v any) {
	b, _ := json.Marshal(v)
	if event != "" {
		fmt.Fprintf(w, "event: %s\n", event)
	}
	fmt.Fprintf(w, "data: %s\n\n", b)
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
}

func input(v any) string {
	if v == nil {
		return "{}"
	}
	b, _ := json.Marshal(v)
	return string(b)
}

func anthropicStream(w io.Writer, n int, rep Reply) {
	sse(w, "message_start", map[string]any{"type": "message_start", "message": map[string]any{
		"id": fmt.Sprintf("msg_%d", n), "type": "message", "role": "assistant", "model": "fake", "content": []any{},
		"stop_reason": nil, "stop_sequence": nil, "usage": map[string]any{"input_tokens": 100, "output_tokens": 1, "cache_read_input_tokens": 50, "cache_creation_input_tokens": 0},
	}})
	i := 0
	if rep.Text != "" {
		sse(w, "content_block_start", map[string]any{"type": "content_block_start", "index": i, "content_block": map[string]any{"type": "text", "text": ""}})
		// Two pieces, so streaming is exercised.
		half := len(rep.Text) / 2
		for half > 0 && half < len(rep.Text) && (rep.Text[half]&0xC0) == 0x80 {
			half++
		}
		for _, part := range []string{rep.Text[:half], rep.Text[half:]} {
			if part != "" {
				sse(w, "content_block_delta", map[string]any{"type": "content_block_delta", "index": i, "delta": map[string]any{"type": "text_delta", "text": part}})
			}
		}
		sse(w, "content_block_stop", map[string]any{"type": "content_block_stop", "index": i})
		i++
	}
	for k, c := range rep.Calls {
		sse(w, "content_block_start", map[string]any{"type": "content_block_start", "index": i, "content_block": map[string]any{"type": "tool_use", "id": fmt.Sprintf("toolu_%d_%d", n, k), "name": c.Name, "input": map[string]any{}}})
		sse(w, "content_block_delta", map[string]any{"type": "content_block_delta", "index": i, "delta": map[string]any{"type": "input_json_delta", "partial_json": input(c.Input)}})
		sse(w, "content_block_stop", map[string]any{"type": "content_block_stop", "index": i})
		i++
	}
	stop := "end_turn"
	if len(rep.Calls) > 0 {
		stop = "tool_use"
	}
	sse(w, "message_delta", map[string]any{"type": "message_delta", "delta": map[string]any{"stop_reason": stop, "stop_sequence": nil}, "usage": map[string]any{"output_tokens": 20}})
	sse(w, "message_stop", map[string]any{"type": "message_stop"})
}

func openAIStream(w io.Writer, n int, rep Reply) {
	if rep.Text != "" {
		sse(w, "", map[string]any{"choices": []any{map[string]any{"index": 0, "delta": map[string]any{"role": "assistant", "content": rep.Text}}}})
	}
	for k, c := range rep.Calls {
		sse(w, "", map[string]any{"choices": []any{map[string]any{"index": 0, "delta": map[string]any{"tool_calls": []any{map[string]any{
			"index": k, "id": fmt.Sprintf("call_%d_%d", n, k), "type": "function", "function": map[string]any{"name": c.Name, "arguments": input(c.Input)},
		}}}}}})
	}
	finish := "stop"
	if len(rep.Calls) > 0 {
		finish = "tool_calls"
	}
	sse(w, "", map[string]any{"choices": []any{map[string]any{"index": 0, "delta": map[string]any{}, "finish_reason": finish}}})
	sse(w, "", map[string]any{"choices": []any{}, "usage": map[string]any{"prompt_tokens": 100, "completion_tokens": 20}})
	fmt.Fprint(w, "data: [DONE]\n\n")
}

// ChatToolsRefused is what OpenAI answers a newer reasoning model's Chat
// Completions call with function tools.
const ChatToolsRefused = "Function tools conflict with the default reasoning_effort in Chat Completions for this model. To use function tools, check /v1/responses."

func responsesStream(w io.Writer, n int, rep Reply) {
	sse(w, "response.created", map[string]any{"type": "response.created", "response": map[string]any{"id": fmt.Sprintf("resp_%d", n), "status": "in_progress"}})
	i := 0
	if rep.Reasoning != "" {
		sse(w, "response.output_item.done", map[string]any{"type": "response.output_item.done", "output_index": i, "item": map[string]any{
			"id": fmt.Sprintf("rs_%d", n), "type": "reasoning", "summary": []any{}, "encrypted_content": rep.Reasoning}})
		i++
	}
	if rep.Text != "" {
		id := fmt.Sprintf("msg_%d", n)
		sse(w, "response.output_item.added", map[string]any{"type": "response.output_item.added", "output_index": i, "item": map[string]any{"id": id, "type": "message", "role": "assistant", "content": []any{}}})
		half := len(rep.Text) / 2
		for half > 0 && half < len(rep.Text) && (rep.Text[half]&0xC0) == 0x80 {
			half++
		}
		for _, part := range []string{rep.Text[:half], rep.Text[half:]} {
			if part != "" {
				sse(w, "response.output_text.delta", map[string]any{"type": "response.output_text.delta", "item_id": id, "output_index": i, "content_index": 0, "delta": part})
			}
		}
		sse(w, "response.output_item.done", map[string]any{"type": "response.output_item.done", "output_index": i, "item": map[string]any{
			"id": id, "type": "message", "role": "assistant", "status": "completed",
			"content": []any{map[string]any{"type": "output_text", "text": rep.Text, "annotations": []any{}}}}})
		i++
	}
	for k, c := range rep.Calls {
		item := map[string]any{"id": fmt.Sprintf("fc_%d_%d", n, k), "type": "function_call", "call_id": fmt.Sprintf("call_%d_%d", n, k), "name": c.Name, "arguments": ""}
		sse(w, "response.output_item.added", map[string]any{"type": "response.output_item.added", "output_index": i, "item": item})
		sse(w, "response.function_call_arguments.delta", map[string]any{"type": "response.function_call_arguments.delta", "item_id": item["id"], "output_index": i, "delta": input(c.Input)})
		item["arguments"], item["status"] = input(c.Input), "completed"
		sse(w, "response.output_item.done", map[string]any{"type": "response.output_item.done", "output_index": i, "item": item})
		i++
	}
	sse(w, "response.completed", map[string]any{"type": "response.completed", "response": map[string]any{
		"id": fmt.Sprintf("resp_%d", n), "status": "completed",
		"usage": map[string]any{"input_tokens": 100, "input_tokens_details": map[string]any{"cached_tokens": 40}, "output_tokens": 20}}})
}
