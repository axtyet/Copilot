package profile

import (
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/node"
)

const chainedBase = `
proxies:
  - {name: Home, type: socks, server: 10.0.0.1, port: 1080}
  - {name: Exit US, type: socks, server: 10.0.0.2, port: 1080}
subscriptions:
  - {name: air, url: "https://example.com/sub"}
groups:
  - {name: Proxy, type: select, proxies: [Home, "Home → Exit US", Relay]}
  - {name: Auto, type: url-test, include_all: true}
  - {name: Entries, type: select, proxies: [Home]}
rules:
  - DOMAIN-SUFFIX,example.org,Relay
  - MATCH,Proxy
`

func airLines(lines ...string) SubscriptionNodes {
	return func(name string) []node.Node {
		if name != "air" {
			return nil
		}
		var out []node.Node
		for i, l := range lines {
			out = append(out, node.Node{Name: l, Type: node.TypeSOCKS, Server: "10.1.0.1", Port: 2000 + i})
		}
		return out
	}
}

func TestChainedLines(t *testing.T) {
	p, err := Parse([]byte(chainedBase + `
chains:
  - {entry: Home, exit: Exit US}
  - {name: Relay, entry: Entries, exit: JP 1}
  - {name: Deep, entry: Relay, exit: Exit US}
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(airLines("JP 1", "JP 2"))
	if err != nil {
		t.Fatal(err)
	}
	for line, entry := range map[string]string{"Home → Exit US": "Home", "Relay": "Entries", "Deep": "Relay"} {
		n, ok := r.Node(line)
		if !ok {
			t.Fatalf("no line %q", line)
		}
		if r.Chains[line] != entry || r.Sources[line] != LinesFromChain {
			t.Errorf("%s: via %q, source %q", line, r.Chains[line], r.Sources[line])
		}
		exit := map[string]string{"Home → Exit US": "10.0.0.2", "Relay": "10.1.0.1", "Deep": "10.0.0.2"}[line]
		if n.Server != exit {
			t.Errorf("%s: server %s, want the exit's %s", line, n.Server, exit)
		}
	}
	// The exit itself is untouched, and gathering groups leave chains out.
	if r.Chains["Exit US"] != "" {
		t.Errorf("exit goes via %q", r.Chains["Exit US"])
	}
	auto, _ := r.Group("Auto")
	for _, m := range auto.Members {
		if r.Sources[m] == LinesFromChain {
			t.Errorf("include_all group has chain %q", m)
		}
	}
	if len(r.Gone) != 0 {
		t.Errorf("gone: %+v", r.Gone)
	}
}

// A subscription line a chain uses disappears: the profile still loads,
// the chain (and one that goes through it) is unavailable, and what names
// it treats it as gone. It is back with the line.
func TestChainedLineMemberGone(t *testing.T) {
	p, err := Parse([]byte(chainedBase + `
chains:
  - {entry: Home, exit: Exit US}
  - {name: Relay, entry: Entries, exit: JP 1}
  - {name: Deep, entry: Relay, exit: Exit US}
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(airLines("JP 2"))
	if err != nil {
		t.Fatalf("a dropped line breaks the profile: %v", err)
	}
	for _, line := range []string{"Relay", "Deep"} {
		if _, ok := r.Node(line); ok {
			t.Errorf("%s is a line without its member", line)
		}
	}
	want := map[string]string{"Relay": "JP 1", "Deep": "Relay"}
	for _, c := range r.ChainStates {
		if c.Missing != want[c.Line] {
			t.Errorf("%s: missing %q, want %q", c.Line, c.Missing, want[c.Line])
		}
	}
	var where []string
	for _, g := range r.Gone {
		where = append(where, g.Where+":"+g.Name+":"+g.Policy)
	}
	got := strings.Join(where, " ")
	for _, w := range []string{"chain:Relay:JP 1", "chain:Deep:Relay", "group:Proxy:Relay", "rules::Relay"} {
		if !strings.Contains(got, w) {
			t.Errorf("gone %q lacks %q", got, w)
		}
	}
	if r.Rules[0].Policy == "Relay" || r.Rules[0].Policy == PolicyDirect {
		t.Errorf("rule falls back to %q", r.Rules[0].Policy)
	}
	r, err = p.Resolve(airLines("JP 1", "JP 2"))
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := r.Node("Deep"); !ok {
		t.Error("Deep is not back with JP 1")
	}
}

func TestChainedLineErrors(t *testing.T) {
	for _, tc := range []struct{ chains, want string }{
		{`[{name: A, entry: B, exit: Exit US}, {name: B, entry: A, exit: Home}]`, "cycle"},
		{`[{name: Loop, entry: Proxy, exit: Exit US}]`, "cycle"}, // Proxy lists Loop
		{`[{entry: Home, exit: Home}]`, "the entry and the exit are the same line"},
		{`[{entry: Home, exit: Proxy}]`, "the exit must be a line"},
		{`[{name: X, entry: Home, exit: Exit US}, {name: Y, entry: Home, exit: X}]`, "the exit must be a line"},
		{`[{name: Home, entry: Proxy, exit: Exit US}]`, "name already used by proxy"},
		{`[{name: Proxy, entry: Home, exit: Exit US}]`, "name already used by group"},
		{`[{name: X, entry: Home, exit: Exit US}, {name: X, entry: Home, exit: Exit US}]`, "name already used by chain 1"},
		{`[{name: X, entry: Home}]`, "needs an entry and an exit"},
	} {
		base := chainedBase
		if strings.Contains(tc.chains, "Loop") {
			base = strings.Replace(base, "Relay]", "Relay, Loop]", 1)
		}
		p, err := Parse([]byte(base + "chains: " + tc.chains + "\n"))
		if err == nil {
			_, err = p.Resolve(airLines("Relay"))
		}
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: %v, want %q", tc.chains, err, tc.want)
		}
		if tc.want == "cycle" && !errors.Is(err, ErrCycle) {
			t.Errorf("%s: %v is not ErrCycle", tc.chains, err)
		}
	}
	// A via on a chain line is refused: the chain already says its hop.
	p, _ := Parse([]byte(chainedBase + "chains: [{entry: Home, exit: Exit US}]\nvia: {\"Home → Exit US\": Proxy}\n"))
	if _, err := p.Resolve(airLines("Relay")); err == nil || !strings.Contains(err.Error(), "a chain goes via its entry") {
		t.Errorf("via on a chain: %v", err)
	}
}

// A loop through a chain that is unavailable now (its exit is gone) is
// refused as written: it would be real, and fail every load, once the
// exit is back.
func TestChainedLineLoopWhileUnavailable(t *testing.T) {
	for name, y := range map[string]string{
		"group": `
proxies:
  - {name: Home, type: socks, server: 10.0.0.1, port: 1080}
subscriptions:
  - {name: air, url: "https://example.com/sub"}
groups:
  - {name: G, type: select, proxies: [A, Home]}
chains:
  - {name: A, entry: G, exit: JP-1}
rules:
  - MATCH,G
`,
		"via": `
proxies:
  - {name: Home, type: socks, server: 10.0.0.1, port: 1080}
  - {name: X, type: socks, server: 10.0.0.3, port: 1080}
subscriptions:
  - {name: air, url: "https://example.com/sub"}
via: {X: A}
chains:
  - {name: A, entry: X, exit: JP-1}
rules:
  - MATCH,Home
`,
	} {
		p, err := Parse([]byte(y))
		if err != nil {
			t.Fatal(err)
		}
		// With JP-1 the loop is real: refused.
		if _, err := p.Resolve(airLines("JP-1")); !errors.Is(err, ErrCycle) {
			t.Errorf("%s with JP-1: %v, want a cycle", name, err)
		}
		// Without it the profile loads (an update never breaks it), and
		// says so; a write that brings it in is refused (daemon).
		r, err := p.Resolve(airLines())
		if err != nil {
			t.Fatalf("%s without JP-1: %v", name, err)
		}
		if !slices.ContainsFunc(r.Gone, func(g GoneRef) bool { return g.Where == "cycle" && strings.Contains(g.Name, "cycle") }) {
			t.Errorf("%s without JP-1: gone %+v", name, r.Gone)
		}
	}
}

// DIRECT and REJECT are no hop: as the entry (every connection would
// fail in the core) or the exit.
func TestChainedLineBuiltins(t *testing.T) {
	for chain, want := range map[string]string{
		`{entry: DIRECT, exit: Exit US}`: "the entry DIRECT is not a proxy",
		`{entry: REJECT, exit: Exit US}`: "the entry REJECT is not a proxy",
		`{entry: Home, exit: DIRECT}`:    "the exit DIRECT is not a line",
		`{entry: Home, exit: REJECT}`:    "the exit REJECT is not a line",
	} {
		p, err := Parse([]byte(chainedBase + "chains: [" + chain + "]\n"))
		if err == nil {
			_, err = p.Resolve(airLines("Relay"))
		}
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v, want %q", chain, err, want)
		}
	}
}

// A WireGuard exit would be a second peer with the same key.
func TestChainedLineWireGuardExit(t *testing.T) {
	y := strings.Replace(chainedBase, "  - {name: Exit US, type: socks, server: 10.0.0.2, port: 1080}",
		"  - {name: Exit US, type: wireguard, server: 10.0.0.2, port: 51820, wireguard: {private_key: \"aGVsbG9oZWxsb2hlbGxvaGVsbG9oZWxsb2hlbGxvaGU=\", local_address: [10.9.0.2/32], peers: [{public_key: \"aGVsbG9oZWxsb2hlbGxvaGVsbG9oZWxsb2hlbGxvaGU=\", allowed_ips: [0.0.0.0/0]}]}}", 1)
	p, err := Parse([]byte(y + "chains: [{entry: Home, exit: Exit US}]\n"))
	if err != nil {
		t.Fatal(err)
	}
	// It loads (a subscription can make a line WireGuard), unavailable;
	// writing one is refused as a new gone reference (daemon).
	r, err := p.Resolve(airLines("Relay"))
	if err != nil {
		t.Fatal(err)
	}
	if st := r.ChainStates[0]; st.Missing != "Exit US" || st.Why != ChainWhyWireGuard {
		t.Fatalf("state %+v", st)
	}
	if _, ok := r.Node("Home → Exit US"); ok {
		t.Fatal("an unavailable chain is a line")
	}
	if len(r.Gone) == 0 || !strings.Contains(r.Gone[0].Unknown(), "WireGuard line") {
		t.Fatalf("gone %+v", r.Gone)
	}
}

// A subscription line with a chain's name takes the subscription's
// prefix: the chain keeps its name and the profile loads.
func TestChainedLineNameBeforeSubscriptionLines(t *testing.T) {
	p, err := Parse([]byte(chainedBase + "chains: [{name: Relay, entry: Home, exit: Exit US}]\n"))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(airLines("Relay", "JP 1"))
	if err != nil {
		t.Fatal(err)
	}
	if r.Sources["Relay"] != LinesFromChain || r.Sources["air/Relay"] != LinesFromSubscription+"air" {
		t.Fatalf("sources %v", r.Sources)
	}
}

// A node an override adds with a chain's name is left out with a warning,
// as with any taken name: the profile loads.
func TestChainedLineNameOverrideAdd(t *testing.T) {
	p, err := Parse([]byte(chainedBase + `chains: [{name: Relay, entry: Home, exit: Exit US}]
overrides:
  - {name: A, scope: all, nodes: {add: [{name: Relay, type: trojan, server: y.example, port: 1, password: p}]}}
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(airLines("JP 1"))
	if err != nil {
		t.Fatal(err)
	}
	if r.Sources["Relay"] != LinesFromChain {
		t.Fatalf("Relay is from %q", r.Sources["Relay"])
	}
	if w := warnCodes(r); !strings.Contains(w, OverrideNameTaken+":A:Relay") {
		t.Fatalf("warnings: %s", w)
	}
}
