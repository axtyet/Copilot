package integration

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/client"
	"github.com/chenhg5/linker/internal/mcp"
)

// agent talks to Linker the way a coding agent does: over MCP on stdio
// (here a pipe), with the server calling the real daemon over HTTP. Each
// task below decides its next call from what the previous tools returned.
type agent struct {
	t   *testing.T
	in  *io.PipeWriter
	out *bufio.Scanner
	id  int
	log []string // every tool result, to check nothing secret leaked
}

func newAgent(t *testing.T, h *harness) *agent {
	t.Helper()
	c, err := client.New(h.home)
	if err != nil {
		t.Fatal(err)
	}
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = mcp.Serve(ctx, inR, outW, c.Do)
		outW.Close()
	}()
	t.Cleanup(func() {
		inW.Close()
		cancel()
		<-done
	})
	a := &agent{t: t, in: inW, out: bufio.NewScanner(outR)}
	a.out.Buffer(make([]byte, 1<<20), 8<<20)
	a.rpc("initialize", map[string]any{"protocolVersion": mcp.ProtocolVersion, "capabilities": map[string]any{}, "clientInfo": map[string]any{"name": "test-agent", "version": "1"}})
	fmt.Fprintln(inW, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
	return a
}

func (a *agent) rpc(method string, params any) map[string]any {
	a.t.Helper()
	a.id++
	b, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": a.id, "method": method, "params": params})
	fmt.Fprintln(a.in, string(b))
	if !a.out.Scan() {
		a.t.Fatalf("%s: no reply (%v)", method, a.out.Err())
	}
	var res map[string]any
	if err := json.Unmarshal(a.out.Bytes(), &res); err != nil {
		a.t.Fatalf("%s: %v", method, err)
	}
	if e, ok := res["error"]; ok {
		a.t.Fatalf("%s: rpc error %v", method, e)
	}
	return res["result"].(map[string]any)
}

// call runs a tool and decodes its JSON result into out (if not nil). It
// fails the test on a tool error unless wantErr; then it returns the error.
func (a *agent) call(name string, args map[string]any, out any) (toolErr map[string]any) {
	a.t.Helper()
	res := a.rpc("tools/call", map[string]any{"name": name, "arguments": args})
	text := res["content"].([]any)[0].(map[string]any)["text"].(string)
	a.log = append(a.log, name+": "+text)
	if res["isError"] == true {
		var e map[string]any
		_ = json.Unmarshal([]byte(text), &e)
		return e
	}
	if out != nil {
		if err := json.Unmarshal([]byte(text), out); err != nil {
			a.t.Fatalf("%s result %q: %v", name, text, err)
		}
	}
	return nil
}

func (a *agent) must(name string, args map[string]any, out any) {
	a.t.Helper()
	if e := a.call(name, args, out); e != nil {
		a.t.Fatalf("%s(%v): %v", name, args, e)
	}
}

// Typical tasks an agent is asked to do, end to end through MCP.
func TestAgentTasksOverMCP(t *testing.T) {
	h := newHarness(t)
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer backend.Close()
	a := newAgent(t, h)

	var tools struct {
		Tools []struct{ Name string } `json:"tools"`
	}
	b, _ := json.Marshal(a.rpc("tools/list", map[string]any{}))
	_ = json.Unmarshal(b, &tools)
	if len(tools.Tools) < 60 {
		t.Fatalf("only %d tools", len(tools.Tools))
	}

	// Setup an agent would do on request: import the user's nodes and start.
	const secret, token = "NodePassw0rdXYZ", "SubTok3nABCDEF"
	a.must("import_nodes", map[string]any{"text": "socks5://127.0.0.1:1#us-la-01\nsocks5://127.0.0.1:2#jp-tokyo-01\ntrojan://" + secret + "@127.0.0.1:3#tr-01"}, nil)
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Subscription-Userinfo", "upload=0; download=1073741824; total=10737418240")
		io.WriteString(w, "socks5://127.0.0.1:4#sub-sg-01\n")
	}))
	defer provider.Close()
	a.must("add_subscription", map[string]any{"name": "air", "url": provider.URL + "/sub?token=" + token, "update": true}, nil)
	a.must("set_group", map[string]any{"name": "Proxy", "type": "select", "proxies": []string{"DIRECT", "us-la-01", "jp-tokyo-01"}}, nil)
	a.must("start", map[string]any{}, nil)

	// Subtests report through their own t.
	run := func(name string, fn func(t *testing.T)) {
		t.Run(name, func(t *testing.T) {
			prev := a.t
			a.t = t
			defer func() { a.t = prev }()
			fn(t)
		})
	}

	run("route chatgpt.com through a US node", func(t *testing.T) {
		var nodes struct {
			Nodes []struct{ Name string } `json:"nodes"`
		}
		a.must("list_nodes", nil, &nodes)
		us := ""
		for _, n := range nodes.Nodes {
			if strings.Contains(strings.ToLower(n.Name), "us-") {
				us = n.Name
			}
		}
		if us == "" {
			t.Fatalf("no US node in %+v", nodes)
		}
		var before struct{ Policy string }
		a.must("explain_route", map[string]any{"host": "chatgpt.com"}, &before)
		a.must("route_site", map[string]any{"domain": "chatgpt.com", "via": "node:" + us}, nil)
		var after struct {
			Policy string
			Chain  []string
		}
		a.must("explain_route", map[string]any{"host": "chatgpt.com"}, &after)
		if !slices.Contains(append(after.Chain, after.Policy), us) {
			t.Fatalf("chatgpt.com goes %+v, want through %s (was %+v)", after, us, before)
		}
	})

	run("undo a configuration change", func(t *testing.T) {
		var rules struct {
			Rules []struct{ Line string } `json:"rules"`
		}
		a.must("list_rules", nil, &rules)
		count := len(rules.Rules)
		a.must("save_recovery_point", map[string]any{"reason": "before blocking example.org"}, nil)
		a.must("add_rule", map[string]any{"rule": "DOMAIN-SUFFIX,example.org,REJECT"}, nil)
		a.must("list_rules", nil, &rules)
		if len(rules.Rules) != count+1 {
			t.Fatalf("rule not added: %d -> %d", count, len(rules.Rules))
		}
		// "Undo that": the newest recovery point, previewed, then restored.
		var list struct {
			Backups []struct{ ID, Reason string } `json:"backups"`
		}
		a.must("list_profile_backups", nil, &list)
		if len(list.Backups) == 0 {
			t.Fatal("no recovery points")
		}
		var preview struct {
			PreviewID string `json:"preview_id"`
		}
		a.must("preview_profile_restore", map[string]any{"backup_id": list.Backups[0].ID}, &preview)
		if preview.PreviewID == "" {
			t.Fatalf("no preview id (newest point %+v)", list.Backups[0])
		}
		a.must("restore_profile", map[string]any{"preview_id": preview.PreviewID}, nil)
		a.must("list_rules", nil, &rules)
		for _, r := range rules.Rules {
			if strings.Contains(r.Line, "example.org") {
				t.Fatalf("rule still there after restore: %v", rules.Rules)
			}
		}
	})

	run("test every node and pick the fastest", func(t *testing.T) {
		a.must("test_latency", map[string]any{"group": "Proxy", "url": backend.URL}, nil)
		var delays struct {
			Delays map[string]struct {
				MS    int
				Error string
			} `json:"delays"`
		}
		a.must("get_delays", nil, &delays)
		best, bestMS := "", 0
		for name, d := range delays.Delays {
			if d.Error == "" && d.MS > 0 && (best == "" || d.MS < bestMS) {
				best, bestMS = name, d.MS
			}
		}
		if best != "DIRECT" { // the two nodes point at closed ports
			t.Fatalf("fastest = %q from %+v", best, delays.Delays)
		}
		a.must("select_node", map[string]any{"group": "Proxy", "member": best}, nil)
		var groups []struct{ Name, Selected string }
		a.must("list_groups", nil, &groups)
		for _, g := range groups {
			if g.Name == "Proxy" && g.Selected != best {
				t.Fatalf("Proxy selected %q", g.Selected)
			}
		}
	})

	run("build a load-balancing group and chain through it", func(t *testing.T) {
		a.must("set_group", map[string]any{"name": "Balance", "type": "load-balance", "proxies": []string{"jp-tokyo-01"}, "strategy": "consistent-hashing"}, nil)
		a.must("set_node_via", map[string]any{"name": "us-la-01", "via": "Balance"}, nil)
		// A member going via its own group is a loop: refused, and the
		// agent reads why.
		if e := a.call("set_node_via", map[string]any{"name": "jp-tokyo-01", "via": "Balance"}, nil); e == nil || !strings.Contains(fmt.Sprint(e["message"]), "cycle") {
			t.Fatalf("loop accepted or unexplained: %v", e)
		}
		var groups []struct{ Name, Type string }
		a.must("list_groups", nil, &groups)
		if !slices.ContainsFunc(groups, func(g struct{ Name, Type string }) bool { return g.Name == "Balance" && g.Type == "load-balance" }) {
			t.Fatalf("groups = %+v", groups)
		}
		a.must("set_node_via", map[string]any{"name": "us-la-01", "via": ""}, nil)
	})

	run("a group in use is not removed", func(t *testing.T) {
		a.must("set_group", map[string]any{"name": "Relay", "type": "select", "proxies": []string{"jp-tokyo-01"}}, nil)
		a.must("set_node_via", map[string]any{"name": "us-la-01", "via": "Relay"}, nil)
		e := a.call("remove_group", map[string]any{"name": "Relay"}, nil)
		if e == nil || e["error"] != "invalid" || !strings.Contains(fmt.Sprint(e["details"]), "us-la-01") {
			t.Fatalf("remove_group in use: %v", e)
		}
		a.must("set_node_via", map[string]any{"name": "us-la-01", "via": ""}, nil)
		a.must("remove_group", map[string]any{"name": "Relay"}, nil)
	})

	run("settings: only what is given changes", func(t *testing.T) {
		var before, after struct {
			Listen  string `json:"listen"`
			TestURL string `json:"test_url"`
		}
		a.must("get_settings", nil, &before)
		a.must("set_settings", map[string]any{"test_url": backend.URL + "/generate_204"}, nil)
		a.must("get_settings", nil, &after)
		if after.TestURL != backend.URL+"/generate_204" || after.Listen != before.Listen {
			t.Fatalf("settings %+v -> %+v", before, after)
		}
		if e := a.call("install_update", map[string]any{}, nil); e == nil || !strings.Contains(fmt.Sprint(e["suggestion"]), "confirm=true") {
			t.Fatalf("install_update without confirm: %v", e)
		}
	})

	// Agents read every result: no node password or subscription token in any.
	a.must("list_nodes", nil, nil)
	a.must("list_subscriptions", nil, nil)
	a.must("get_settings", nil, nil)
	for _, l := range a.log {
		if strings.Contains(l, secret) || strings.Contains(l, token) {
			t.Fatalf("a tool result leaked a secret: %.300s", l)
		}
	}
}
