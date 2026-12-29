package assistant

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/assistant/fakemodel"
)

// responsesBody is what the tests read of a Responses request.
type responsesBody struct {
	Model        string            `json:"model"`
	Instructions string            `json:"instructions"`
	Input        []json.RawMessage `json:"input"`
	Store        *bool             `json:"store"`
	Include      []string          `json:"include"`
	Reasoning    *struct {
		Effort string `json:"effort"`
	} `json:"reasoning"`
	Tools []struct {
		Type   string `json:"type"`
		Name   string `json:"name"`
		Strict *bool  `json:"strict"`
	} `json:"tools"`
}

func responsesHarness(t *testing.T, script func(n int, body []byte) fakemodel.Reply, set api.AssistantSettings) *harness {
	t.Helper()
	h := newHarness(t, script)
	h.secrets.m[keyName(ProviderOpenAI)] = "sk-openai-test-key-0123456789"
	set.Provider, set.BaseURL = strp(ProviderOpenAI), strp(h.srv.URL+"/v1")
	if set.Model == nil {
		set.Model = strp("gpt-6.3-astra")
	}
	if _, err := h.e.Set(set); err != nil {
		t.Fatal(err)
	}
	return h
}

// A model that takes function tools only through the Responses API: auto
// asks Chat Completions, is sent to /v1/responses, asks there, and from
// then on asks there first, also after a restart.
func TestResponsesAuto(t *testing.T) {
	var h *harness
	h = responsesHarness(t, func(n int, body []byte) fakemodel.Reply {
		paths := h.model.Paths()
		if strings.HasSuffix(paths[n], "/chat/completions") {
			return fakemodel.Reply{Status: 400, Error: fakemodel.ChatToolsRefused}
		}
		var b responsesBody
		_ = json.Unmarshal(body, &b)
		if len(b.Input) == 1 {
			return fakemodel.Reply{Text: "Let me look.", Reasoning: "enc-1", Calls: []fakemodel.Call{{Name: "status", Input: map[string]any{"brief": true}}}}
		}
		return fakemodel.Reply{Text: "All fine."}
	}, api.AssistantSettings{})
	c := h.send("", "is it on?")
	if lastDone(c) != "end" {
		t.Fatalf("events %v", types(c))
	}
	paths := h.model.Paths()
	if len(paths) != 3 || !strings.HasSuffix(paths[0], "/v1/chat/completions") || !strings.HasSuffix(paths[1], "/v1/responses") || !strings.HasSuffix(paths[2], "/v1/responses") {
		t.Fatalf("paths %v", paths)
	}
	if st := h.e.Status(); st.OpenAIAPI != APIAuto || !slices.Equal(st.ResponsesModels, []string{"gpt-6.3-astra"}) {
		t.Fatalf("status %+v", st)
	}
	bodies := h.model.Bodies()
	var first, second responsesBody
	_ = json.Unmarshal(bodies[1], &first)
	_ = json.Unmarshal(bodies[2], &second)
	if first.Store == nil || *first.Store || first.Instructions == "" || !slices.Contains(first.Include, "reasoning.encrypted_content") {
		t.Fatalf("first request %s", bodies[1])
	}
	if len(first.Tools) == 0 || first.Tools[0].Type != "function" || first.Tools[0].Strict == nil || *first.Tools[0].Strict {
		t.Fatalf("tools %+v", first.Tools)
	}
	if first.Reasoning != nil {
		t.Fatalf("a reasoning effort was sent without one set: %s", bodies[1])
	}
	// The second round sends back the reasoning item (with its encrypted
	// content), the message and the call without their ids, and the
	// tool's result.
	var kinds []string
	for _, in := range second.Input {
		var it map[string]any
		_ = json.Unmarshal(in, &it)
		k, _ := it["type"].(string)
		if k == "" {
			k = it["role"].(string)
		}
		switch k {
		case "reasoning":
			if it["encrypted_content"] != "enc-1" {
				t.Errorf("reasoning came back as %v", it)
			}
		case "message", "function_call":
			if _, ok := it["id"]; ok {
				t.Errorf("%s sent back with its id: %v", k, it)
			}
		case "function_call_output":
			if it["call_id"] != "call_1_0" {
				t.Errorf("result for %v", it["call_id"])
			}
		}
		kinds = append(kinds, k)
	}
	if !slices.Equal(kinds, []string{"user", "reasoning", "message", "function_call", "function_call_output"}) {
		t.Fatalf("second round input %v", kinds)
	}

	// The next chat asks the Responses API first, also after a restart.
	h.e = h.engine()
	h.send("", "and now?")
	paths = h.model.Paths()
	if len(paths) < 4 || slices.ContainsFunc(paths[3:], func(p string) bool { return !strings.HasSuffix(p, "/v1/responses") }) {
		t.Fatalf("paths after a restart %v", paths)
	}
}

// Other services keep Chat Completions: a 400 that does not point at the
// Responses API is the error it is.
func TestResponsesNotForOtherErrors(t *testing.T) {
	h := responsesHarness(t, func(int, []byte) fakemodel.Reply {
		return fakemodel.Reply{Status: 400, Error: "tools are not supported by this model"}
	}, api.AssistantSettings{Model: strp("qwen3:14b")})
	c := h.send("", "hi")
	if lastDone(c) != "error" {
		t.Fatalf("events %v", types(c))
	}
	for _, p := range h.model.Paths() {
		if !strings.HasSuffix(p, "/chat/completions") {
			t.Fatalf("asked %s", p)
		}
	}
	if st := h.e.Status(); len(st.ResponsesModels) != 0 {
		t.Fatalf("remembered %v", st.ResponsesModels)
	}
}

// The format can be set; the reasoning effort goes in each format's own
// field.
func TestResponsesFormatAndEffort(t *testing.T) {
	h := responsesHarness(t, nil, api.AssistantSettings{OpenAIAPI: strp(APIResponses), ReasoningEffort: strp("high")})
	h.send("", "hi")
	var b responsesBody
	_ = json.Unmarshal(h.model.Bodies()[0], &b)
	if p := h.model.Paths()[0]; !strings.HasSuffix(p, "/v1/responses") || b.Reasoning == nil || b.Reasoning.Effort != "high" {
		t.Fatalf("%s %s", p, h.model.Bodies()[0])
	}
	if _, err := h.e.Set(api.AssistantSettings{OpenAIAPI: strp(APIChatCompletions), ReasoningEffort: strp("minimal")}); err != nil {
		t.Fatal(err)
	}
	h.send("", "hi")
	var cb struct {
		Effort string `json:"reasoning_effort"`
	}
	_ = json.Unmarshal(h.model.Bodies()[1], &cb)
	if p := h.model.Paths()[1]; !strings.HasSuffix(p, "/v1/chat/completions") || cb.Effort != "minimal" {
		t.Fatalf("%s %s", p, h.model.Bodies()[1])
	}
	if st := h.e.Status(); st.OpenAIAPI != APIChatCompletions || st.ReasoningEffort != "minimal" {
		t.Fatalf("status %+v", st)
	}
	// Chat Completions chosen: the error is shown, nothing else asked.
	h.model.Script = func(int, []byte) fakemodel.Reply {
		return fakemodel.Reply{Status: 400, Error: fakemodel.ChatToolsRefused}
	}
	if c := h.send("", "hi"); lastDone(c) != "error" || len(h.model.Paths()) != 3 {
		t.Fatalf("events %v, paths %v", types(c), h.model.Paths())
	}
	// "default" and auto clear them; other values are refused.
	if _, err := h.e.Set(api.AssistantSettings{OpenAIAPI: strp(APIAuto), ReasoningEffort: strp("default")}); err != nil {
		t.Fatal(err)
	}
	if st := h.e.Status(); st.OpenAIAPI != APIAuto || st.ReasoningEffort != "" {
		t.Fatalf("status %+v", st)
	}
	for _, bad := range []api.AssistantSettings{{OpenAIAPI: strp("completions")}, {ReasoningEffort: strp("max")}} {
		if _, err := h.e.Set(bad); err == nil {
			t.Errorf("%+v accepted", bad)
		}
	}
}

// What a Responses service sent back (reasoning) goes only to it: after
// a switch of base URL the history is rebuilt from text and calls.
func TestResponsesItemsStayWithTheirService(t *testing.T) {
	h := responsesHarness(t, func(n int, body []byte) fakemodel.Reply {
		if n == 0 {
			return fakemodel.Reply{Text: "Done.", Reasoning: "enc-secret"}
		}
		return fakemodel.Reply{Text: "OK"}
	}, api.AssistantSettings{OpenAIAPI: strp(APIResponses)})
	c := h.send("", "hi")
	in := responsesInput(h.e.convs[c.ID].History, "https://elsewhere.example/v1")
	b, _ := json.Marshal(in)
	if strings.Contains(string(b), "enc-secret") || !strings.Contains(string(b), "Done.") {
		t.Fatalf("input for another service: %s", b)
	}
	// Chat Completions to the same service leaves the items out too.
	msgs := openAIMessages("", h.e.convs[c.ID].History, h.srv.URL+"/v1")
	b, _ = json.Marshal(msgs)
	if strings.Contains(string(b), "enc-secret") {
		t.Fatalf("chat messages: %s", b)
	}
}

// An error the service sends in the stream, after HTTP 200, is an error.
func TestResponsesStreamError(t *testing.T) {
	pe := streamError("server_error", "boom", "m", "")
	if !strings.Contains(pe.Error(), "server_error: boom") || pe.missing {
		t.Fatalf("%v", pe)
	}
}
