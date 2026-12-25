package daemon

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
)

// helperCore is a core that can run in a Linker Helper, which may answer.
type helperCore struct {
	fakeCore
	ready bool
}

func (helperCore) UseRemote(bool) error               { return nil }
func (helperCore) Remoted() bool                      { return false }
func (c helperCore) HelperReady(context.Context) bool { return c.ready }

func TestStatusHelperSetup(t *testing.T) {
	setup := api.HelperSetup{Command: "sudo linker helper run", Mode: api.HelperSetupRun}
	for _, c := range []struct {
		name    string
		ready   bool
		install func() error
		want    bool
	}{
		{"cannot install, missing", false, nil, true},
		{"cannot install, ready", true, nil, true},
		{"app installs it", false, func() error { return nil }, false},
	} {
		on := false
		s, err := New(Config{Home: t.TempDir(), Core: helperCore{fakeCore: fakeCore{on: &on}, ready: c.ready}, SystemProxy: nopProxy{}, InstallHelper: c.install, HelperSetup: setup})
		if err != nil {
			t.Fatal(err)
		}
		st := s.Status()
		if got := st.HelperSetup != nil; got != c.want {
			t.Errorf("%s: helper %q, helper_setup %+v; want set=%v", c.name, st.Helper, st.HelperSetup, c.want)
		}
		if c.want && *st.HelperSetup != setup {
			t.Errorf("%s: helper_setup %+v", c.name, *st.HelperSetup)
		}
	}
}

func TestInstallHelperNamesTheCommand(t *testing.T) {
	on := false
	for _, setup := range []api.HelperSetup{
		{Command: "sudo linker helper run", Mode: api.HelperSetupRun},
		{Command: "sudo linker helper install", Mode: api.HelperSetupInstall},
	} {
		s, err := New(Config{Home: t.TempDir(), Core: helperCore{fakeCore: fakeCore{on: &on}}, SystemProxy: nopProxy{}, HelperSetup: setup})
		if err != nil {
			t.Fatal(err)
		}
		_, err = s.SetTUN(api.TUNRequest{Enabled: true})
		var ae *api.Error
		if !errors.As(err, &ae) || ae.Code != api.CodeUnsupported || !strings.Contains(ae.Suggestion, setup.Command) {
			t.Fatalf("%s: %v", setup.Mode, err)
		}
		if (setup.Mode == api.HelperSetupRun) != strings.Contains(ae.Suggestion, "keep it running") {
			t.Fatalf("%s: suggestion %q", setup.Mode, ae.Suggestion)
		}
	}
}
