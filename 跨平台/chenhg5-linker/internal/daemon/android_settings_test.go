package daemon

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// The per-app VPN (the profile's android section) is set through PATCH
// /v1/settings: checked like the profile, kept by other patches, removed
// by off with no apps.
func TestAndroidPerAppSettings(t *testing.T) {
	s := newGroupService(t)
	if s.Settings().Android != nil {
		t.Fatal("android section before any was set")
	}
	set := &profile.Android{PerApp: profile.PerAppExclude, Apps: []string{"org.telegram.messenger", " com.android.chrome "}}
	if _, err := s.PatchSettings(api.SettingsPatch{Android: set}); err != nil {
		t.Fatal(err)
	}
	got := s.Settings().Android
	if got == nil || got.PerApp != profile.PerAppExclude || strings.Join(got.Apps, ",") != "org.telegram.messenger,com.android.chrome" {
		t.Fatalf("android: %+v", got)
	}
	// Another setting leaves it alone.
	url := "https://cp.cloudflare.com/generate_204"
	if _, err := s.PatchSettings(api.SettingsPatch{TestURL: &url}); err != nil {
		t.Fatal(err)
	}
	if a := s.Settings().Android; a == nil || len(a.Apps) != 2 {
		t.Fatalf("lost by another patch: %+v", a)
	}
	// The profile's checks apply.
	if _, err := s.PatchSettings(api.SettingsPatch{Android: &profile.Android{PerApp: "sometimes"}}); err == nil || !strings.Contains(err.Error(), "android.per_app") {
		t.Fatalf("bad per_app: %v", err)
	}
	if _, err := s.PatchSettings(api.SettingsPatch{Android: &profile.Android{PerApp: profile.PerAppInclude}}); err == nil {
		t.Fatal("include with no apps")
	}
	// A dry run changes nothing.
	if _, err := s.PatchSettings(api.SettingsPatch{Android: &profile.Android{PerApp: profile.PerAppOff}, DryRun: true}); err != nil {
		t.Fatal(err)
	}
	if s.Settings().Android == nil {
		t.Fatal("dry run removed it")
	}
	// Off with no apps removes the section.
	if _, err := s.PatchSettings(api.SettingsPatch{Android: &profile.Android{PerApp: profile.PerAppOff}}); err != nil {
		t.Fatal(err)
	}
	if a := s.Settings().Android; a != nil {
		t.Fatalf("off: %+v", a)
	}
}
