package backup

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/profile"
)

func TestModuleDiff(t *testing.T) {
	a := Module{Name: "A", URL: "https://x.example/a?token=one", Enabled: true, Content: profile.Module{Name: "A", Rules: []string{"DOMAIN,a.example,REJECT"}}}
	b := Module{Name: "B", Content: profile.Module{Name: "B", Rules: []string{"DOMAIN,b.example,DIRECT"}}}
	if d := ModuleDiff([]Module{a, b}, nil); d != nil {
		t.Fatalf("a backup without modules changes them: %+v", d)
	}
	if d := ModuleDiff([]Module{a, b}, []Module{b, a}); len(d) != 1 || d[0].Kind != "reordered" {
		t.Fatalf("reorder %+v", d)
	}
	a2 := a
	a2.URL = "https://x.example/a?token=two"
	a2.Enabled = false
	d := ModuleDiff([]Module{a, b}, []Module{a2})
	if len(d) != 2 || d[0].Kind != "modified" || d[1].Kind != "removed" || strings.Join(d[0].Fields, ",") != "enabled,url" {
		t.Fatalf("diff %+v", d)
	}
	for _, x := range d {
		if strings.Contains(x.Before+x.After, "token") {
			t.Fatal("the diff shows an address")
		}
	}
}
