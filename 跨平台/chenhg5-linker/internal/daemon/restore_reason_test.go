package daemon

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/backup"
	"github.com/chenhg5/linker/internal/profile"
)

// otherComputerBackup is a backup made on another computer: one
// subscription, which now has only the line Kept, used by the main group.
func otherComputerBackup(t *testing.T, secrets bool, selected map[string]string, change func(*profile.Profile)) string {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("trojan://pw@h.example:443#Kept\n"))
	}))
	t.Cleanup(srv.Close)
	p := profile.Default()
	p.Subscriptions = []profile.Subscription{{Name: "air", URL: srv.URL}}
	p.Groups[0].Use = []string{"air"}
	if change != nil {
		change(p)
	}
	d, err := backup.Export(p, selected, nil, secrets)
	if err != nil {
		t.Fatal(err)
	}
	b, err := backup.Encode(d)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func warningOf(msgs []api.BackupMessage, code string) (map[string]string, bool) {
	for _, m := range msgs {
		if m.Code == code {
			return m.Params, true
		}
	}
	return nil, false
}

// A backup without the subscription's address is stopped in the preview,
// which names the subscription and asks for an export with credentials.
func TestRestorePublicBackupIntoEmptyHome(t *testing.T) {
	s, _ := newBackupService(t)
	v := restorePreviewOf(t, s, otherComputerBackup(t, false, nil, nil))
	if v.CanApply || v.PreviewID != "" {
		t.Fatal("a backup without its subscription address can be applied")
	}
	if p, ok := warningOf(v.IssueDetails, "subscription"); !ok || p["name"] != "air" {
		t.Fatalf("issues: %+v", v.IssueDetails)
	}
	if _, ok := warningOf(v.WarningDetails, "missing_hint"); !ok {
		t.Fatalf("no hint to export again: %+v", v.WarningDetails)
	}
}

// Lines the subscription dropped since are named in the preview and do
// not stop the restore: it used to fail with "restore did not apply".
func TestRestoreBackupNamingGoneLines(t *testing.T) {
	rule := "DOMAIN,a.example,Dropped"
	for _, c := range []struct {
		name, code string
		selected   map[string]string
		change     func(*profile.Profile)
		params     map[string]string
	}{
		{"rule", "gone_rule", nil, func(p *profile.Profile) { p.Rules = append([]string{rule}, p.Rules...) },
			map[string]string{"name": rule, "line": "Dropped", "using": "Proxy"}},
		{"member", "gone_member", nil, func(p *profile.Profile) { p.Groups[0].Proxies = append(p.Groups[0].Proxies, "Dropped") },
			map[string]string{"name": "Proxy", "line": "Dropped"}},
		{"choice", "gone_choice", map[string]string{"Proxy": "Dropped"}, nil,
			map[string]string{"name": "Proxy", "line": "Dropped"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			s, _ := newBackupService(t)
			v := restorePreviewOf(t, s, otherComputerBackup(t, true, c.selected, c.change))
			if !v.CanApply {
				t.Fatalf("blocked: %v", v.Issues)
			}
			if len(v.Warnings) != len(v.WarningDetails) {
				t.Fatalf("%d warnings, %d details", len(v.Warnings), len(v.WarningDetails))
			}
			got, ok := warningOf(v.WarningDetails, c.code)
			if !ok {
				t.Fatalf("no %s: %+v", c.code, v.WarningDetails)
			}
			for k, want := range c.params {
				if got[k] != want {
					t.Errorf("%s = %q, want %q", k, got[k], want)
				}
			}
			for _, d := range v.Changes {
				if d.Section == "selected" && strings.Contains(d.After, "Dropped") {
					t.Errorf("the preview still restores the choice: %+v", d)
				}
			}
			r, err := s.RestoreBackup(api.RestoreRequest{PreviewID: v.PreviewID})
			if err != nil || !r.Applied {
				t.Fatalf("applied %v: %v", r.Applied, err)
			}
			if _, ok := warningOf(r.WarningDetails, "validation"); ok {
				t.Errorf("a gone line has no code in the result: %+v", r.WarningDetails)
			}
			if len(s.prof.Subscriptions) != 1 || s.st.Selected["Proxy"] == "Dropped" {
				t.Errorf("restored %+v, selected %v", s.prof.Subscriptions, s.st.Selected)
			}
			if c.code == "gone_rule" && s.prof.Rules[0] != rule {
				t.Errorf("rule not kept: %v", s.prof.Rules)
			}
			// Only a restore may bring such a name in: a typo is refused.
			typo := s.prof.Clone()
			typo.Rules = append([]string{"DOMAIN,b.example,Typo"}, typo.Rules...)
			if _, err := s.apply(typo, true, summary{}); err == nil {
				t.Error("a rule with an unknown line was accepted")
			}
		})
	}
}

func TestFewGone(t *testing.T) {
	notes := make([]goneNote, maxGoneNotes+3)
	got := fewGone(notes)
	if len(got) != maxGoneNotes+1 || got[maxGoneNotes].message.Params["n"] != "3" {
		t.Fatalf("%d notes, last %+v", len(got), got[len(got)-1])
	}
	if got := fewGone(notes[:maxGoneNotes]); len(got) != maxGoneNotes {
		t.Fatalf("%d notes", len(got))
	}
}

// A restore that fails says why, and that nothing was changed.
func TestRestoreSaysWhyItFailed(t *testing.T) {
	s, _ := newBackupService(t)
	data := backupData(t, s)
	if _, err := s.SetMode(api.ModeRequest{Mode: "direct"}); err != nil {
		t.Fatal(err)
	}
	v := restorePreviewOf(t, s, data)
	// The profile file cannot be replaced: a directory is in its place.
	if err := os.Remove(s.profilePath()); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(s.profilePath(), "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	_, err := s.RestoreBackup(api.RestoreRequest{PreviewID: v.PreviewID})
	var e *api.Error
	if !errors.As(err, &e) {
		t.Fatalf("error %v", err)
	}
	if e.Code != api.CodeInternal || !strings.Contains(e.Message, "save profile") || !strings.Contains(e.Suggestion, "was not changed") ||
		e.ReasonCode != api.ReasonBackupNotApplied || !strings.Contains(e.ReasonArgs["detail"], "save profile") {
		t.Errorf("error %+v", e)
	}
	if s.prof.Mode != "direct" {
		t.Error("the configuration changed")
	}
}

func TestNotRestoredKeepsTheCause(t *testing.T) {
	e := notRestored(reason(errorf(api.CodeConflict, "pick another port", "port busy"), api.ReasonPortBusy, "addr", "127.0.0.1:1"))
	if e.Code != api.CodeConflict || !e.Retryable || e.ReasonCode != api.ReasonPortBusy || e.ReasonArgs["addr"] != "127.0.0.1:1" ||
		!strings.HasPrefix(e.Suggestion, "pick another port; ") || !strings.Contains(e.Message, "port busy") {
		t.Errorf("error %+v", e)
	}
}
