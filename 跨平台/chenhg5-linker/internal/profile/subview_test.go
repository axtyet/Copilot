package profile

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/node"
)

func TestSubscriptionView(t *testing.T) {
	s := Subscription{Name: "air", URL: "https://x", Filter: "港|日本|美国|US", Exclude: "(?i)expire|剩余",
		Rename: []RenameRule{{Pattern: `^【[^】]*】\s*`}, {Pattern: `\s*[|｜]?\s*(倍率|x)\s*[\d.]+\s*$`}}, Flag: true}
	names := []string{"【NiceAir】香港 01 | 倍率 1.5", "【NiceAir】日本 东京 x2", "【NiceAir】US LA", "【NiceAir】剩余流量 100G", "【NiceAir】德国"}
	measured := func(n string) string {
		if n == "US LA" {
			return "CA" // measured exit wins over the name
		}
		return ""
	}
	got, err := SubscriptionView(s, names, measured)
	if err != nil {
		t.Fatal(err)
	}
	want := []SubscriptionNode{
		{names[0], "🇭🇰 香港 01", true},
		{names[1], "🇯🇵 日本 东京", true},
		{names[2], "🇨🇦 US LA", true},
		{names[3], "剩余流量 100G", false}, // excluded; no country in the name, so no flag
		{names[4], "🇩🇪 德国", false},     // not in the filter
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("%d: %+v, want %+v", i, got[i], want[i])
		}
	}
	// A rename that empties the name keeps the provider's.
	got, _ = SubscriptionView(Subscription{Rename: []RenameRule{{Pattern: ".*"}}}, []string{"only"}, nil)
	if got[0].Name != "only" {
		t.Fatalf("emptied name = %q", got[0].Name)
	}
	for _, bad := range []Subscription{{Exclude: "("}, {Rename: []RenameRule{{Pattern: "["}}}, {Rename: []RenameRule{{Pattern: ""}}}} {
		if _, err := SubscriptionView(bad, nil, nil); err == nil {
			t.Errorf("%+v accepted", bad)
		}
	}
}

func TestResolveUsesRenamedNames(t *testing.T) {
	p, err := Parse([]byte(`mode: rule
listen: 127.0.0.1:7890
subscriptions:
  - name: air
    url: https://example.com/sub
    exclude: 剩余
    rename: [{pattern: "^【.*?】", replace: ""}]
groups:
  - {name: Proxy, type: select, use: [air]}
rules:
  - MATCH,Proxy
`))
	if err != nil {
		t.Fatal(err)
	}
	subs := func(string) []node.Node {
		return []node.Node{{Name: "【A】hk-01", Type: "socks", Server: "10.0.0.1", Port: 1080}, {Name: "【A】剩余 3G", Type: "socks", Server: "10.0.0.2", Port: 1080}}
	}
	r, err := p.Resolve(subs)
	if err != nil {
		t.Fatal(err)
	}
	g, _ := r.Group("Proxy")
	if strings.Join(g.Members, ",") != "hk-01" {
		t.Fatalf("members = %v", g.Members)
	}
	p.Subscriptions[0].Rename[0].Pattern = "("
	if _, err := p.Resolve(subs); err == nil || !strings.Contains(err.Error(), `subscription "air" rename[0]`) {
		t.Fatalf("bad rename: %v", err)
	}
}
