package daemon

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/backup"
)

func restoreData(t *testing.T, s *Service, data string) api.RestorePreview {
	t.Helper()
	pv, err := s.PreviewRestore(api.RestorePreviewRequest{Data: data})
	if err != nil {
		t.Fatal(err)
	}
	if !pv.CanApply {
		t.Fatalf("cannot apply: %+v", pv)
	}
	if _, err := s.RestoreBackup(api.RestoreRequest{PreviewID: pv.PreviewID}); err != nil {
		t.Fatal(err)
	}
	return pv
}

func moduleChanges(pv api.RestorePreview) map[string]string {
	out := map[string]string{}
	for _, c := range pv.Changes {
		if c.Section == "modules" {
			out[c.Name] = c.Kind
		}
	}
	return out
}

// Backups keep modules: name, switch, order, content and via; the address
// only with secrets. A restore previews which modules come and go.
func TestBackupModules(t *testing.T) {
	const token = "Secret-Token-123456"
	s, _, _ := newTempService(t)
	addModule(t, s, api.ModuleSource{Text: "name: Ads\nrules:\n  - DOMAIN-SUFFIX,ads.example,REJECT\n"})
	addModule(t, s, api.ModuleSource{Text: "name: Work\nrules:\n  - DOMAIN-SUFFIX,corp.example,PROXY\n", Via: "direct"})
	s.mu.Lock()
	s.st.Modules[0].URL = "https://rules.example.com/ads?token=" + token
	s.mu.Unlock()
	if _, err := s.SetModuleEnabled(api.ModuleRef{Name: "Work"}, false); err != nil {
		t.Fatal(err)
	}

	pub, err := s.ExportBackup(api.BackupExportRequest{})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(pub.Data, token) || strings.Contains(pub.Data, "rules.example.com") {
		t.Fatal("a public backup carries the module address")
	}
	if !strings.Contains(pub.Data, `"kind": "module"`) || !strings.Contains(pub.Data, "corp.example") {
		t.Fatalf("public backup without modules:\n%s", pub.Data)
	}
	full, err := s.ExportBackup(api.BackupExportRequest{IncludeSecrets: true})
	if err != nil || !strings.Contains(full.Data, token) {
		t.Fatalf("a full backup lacks the module address: %v", err)
	}

	// Change the modules, then restore the public backup: Ads and Work come
	// back as they were, Extra goes; the address is filled in from here.
	if _, err := s.RemoveModule(api.ModuleRef{Name: "Work"}); err != nil {
		t.Fatal(err)
	}
	addModule(t, s, api.ModuleSource{Text: "name: Extra\nrules:\n  - DOMAIN,x.example,DIRECT\n"})
	pos := 0
	if _, err := s.SetModule(api.ModuleSet{Name: "Extra", Position: &pos}); err != nil {
		t.Fatal(err)
	}
	pv := restoreData(t, s, pub.Data)
	if got := moduleChanges(pv); got["Work"] != "added" || got["Extra"] != "removed" || got["Ads"] != "" {
		t.Fatalf("module changes %v", got)
	}
	for _, c := range pv.Changes {
		if strings.Contains(c.Before+c.After, token) {
			t.Fatal("the preview shows the module address")
		}
	}
	list := s.Modules(true).Modules
	if len(list) != 2 || list[0].Name != "Ads" || list[1].Name != "Work" || !list[0].Enabled || list[1].Enabled || list[1].Via != "direct" ||
		list[0].Source != "https://rules.example.com/ads?token="+token || list[1].Rules[0] != "DOMAIN-SUFFIX,corp.example,DIRECT" {
		t.Fatalf("restored modules %+v", list)
	}
	if ex := explainHost(t, s, "ads.example"); ex.Layer != "module:Ads" {
		t.Fatalf("restored module not in use: %+v", ex)
	}
	// The files follow: a restart sees the same.
	s2, err := New(Config{Home: s.home, Core: &tempCore{}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	if l := s2.Modules(false).Modules; len(l) != 2 || len(l[1].Rules) != 1 {
		t.Fatalf("after restart %+v", l)
	}

	// Elsewhere (the address unknown), a public backup restores the module
	// without its address, and says so.
	other, _, _ := newTempService(t)
	pv = restoreData(t, other, pub.Data)
	warned := false
	for _, w := range pv.WarningDetails {
		if w.Code == "module_no_address" && w.Params["name"] == "Ads" {
			warned = true
		}
	}
	if !warned {
		t.Fatalf("no warning for the missing address: %+v", pv.WarningDetails)
	}
	if l := other.Modules(true).Modules; len(l) != 2 || l[0].Remote {
		t.Fatalf("restored elsewhere %+v", l)
	}
	// A full backup carries it.
	third, _, _ := newTempService(t)
	restoreData(t, third, full.Data)
	if l := third.Modules(true).Modules; len(l) != 2 || !strings.Contains(l[0].Source, token) {
		t.Fatalf("full restore %+v", l)
	}
}

// A backup from before modules were kept leaves the modules alone.
func TestBackupWithoutModulesKeepsThem(t *testing.T) {
	s, _, _ := newTempService(t)
	s.mu.Lock()
	d, err := backup.Export(s.prof, nil, nil, true)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	addModule(t, s, api.ModuleSource{Text: "name: Ads\nrules:\n  - DOMAIN-SUFFIX,ads.example,REJECT\n"})
	if _, err := s.SetMode(api.ModeRequest{Mode: "global"}); err != nil {
		t.Fatal(err)
	}
	b, _ := backup.Encode(d)
	pv := restoreData(t, s, string(b))
	if len(moduleChanges(pv)) != 0 {
		t.Fatalf("module changes %+v", pv.Changes)
	}
	if l := s.Modules(false).Modules; len(l) != 1 {
		t.Fatalf("modules after restore %+v", l)
	}
}

// A backup cannot carry a module Linker would not accept.
func TestBackupRefusesBadModules(t *testing.T) {
	s, _, _ := newTempService(t)
	addModule(t, s, api.ModuleSource{Text: "name: Ads\nrules:\n  - DOMAIN-SUFFIX,ads.example,REJECT\n"})
	full, err := s.ExportBackup(api.BackupExportRequest{IncludeSecrets: true})
	if err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{
		strings.Replace(full.Data, "DOMAIN-SUFFIX,ads.example,REJECT", "MATCH,REJECT", 1),              // a final rule
		strings.Replace(full.Data, `"name": "Ads",`, `"name": "Ads", "url": "http://x.example/m",`, 1), // not https
	} {
		if bad == full.Data {
			t.Fatal("the test did not change the backup")
		}
		if _, err := s.PreviewRestore(api.RestorePreviewRequest{Data: bad}); err == nil {
			t.Fatal("a bad module was accepted")
		}
	}
}
