package integration

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/route"
)

// A module through the CLI: previewed, added, explained as the module's,
// turned off and removed; the profile never changes.
func TestModuleCLI(t *testing.T) {
	h := newHarness(t)
	file := filepath.Join(t.TempDir(), "ads.sgmodule")
	body := "#!name=Ads\n[Rule]\nDOMAIN-SUFFIX,ads.example,REJECT\nDOMAIN-SUFFIX,cdn.example,PROXY\n[Script]\nx = type=cron\n"
	if err := os.WriteFile(file, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	var before api.Profile
	h.ok(&before, "profile", "get", "--secrets")
	var pv api.ModulePreview
	h.ok(&pv, "module", "add", "--file", file)
	if pv.PreviewID == "" || pv.Rules != 2 || len(pv.Skipped) != 1 || pv.Skipped[0].Section != "Script" {
		t.Fatalf("preview %+v", pv)
	}
	var list api.ModuleList
	h.ok(&list, "module", "list")
	if len(list.Modules) != 0 {
		t.Fatal("a preview added the module")
	}
	var ch api.Change
	h.ok(&ch, "module", "apply", "--preview", pv.PreviewID)
	if ch.SummaryCode != api.SumModuleAdded {
		t.Fatalf("apply %+v", ch)
	}
	var ex route.Explanation
	h.ok(&ex, "route", "explain", "--host", "x.ads.example")
	if ex.Layer != "module:Ads" || ex.Policy != "REJECT" {
		t.Fatalf("explain %+v", ex)
	}
	h.ok(&list, "module", "list")
	if len(list.Modules) != 1 || !list.Modules[0].Enabled || len(list.Modules[0].Rules) != 2 {
		t.Fatalf("list %+v", list)
	}
	h.ok(nil, "module", "disable", "--name", "Ads")
	var off route.Explanation
	h.ok(&off, "route", "explain", "--host", "x.ads.example")
	if off.Layer != "" {
		t.Fatalf("explain after disable %+v", off)
	}
	if code, _, _ := h.run("module", "update", "--name", "Ads"); code == 0 {
		t.Fatal("a pasted module was checked for updates")
	}
	h.ok(nil, "module", "remove", "--name", "Ads")
	h.ok(&list, "module", "list")
	if len(list.Modules) != 0 {
		t.Fatalf("after remove %+v", list)
	}
	var after api.Profile
	h.ok(&after, "profile", "get", "--secrets")
	if after.YAML != before.YAML {
		t.Fatal("a module changed the profile")
	}
}
