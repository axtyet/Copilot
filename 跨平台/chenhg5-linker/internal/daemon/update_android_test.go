package daemon

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/version"
)

// The Android app from GitHub looks for Android releases only, compares
// them with its own version, and leaves installing to the person.
func TestUpdateOnAndroid(t *testing.T) {
	var asked atomic.Int32
	var tags atomic.Value
	tags.Store(`[]`)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked.Add(1)
		switch r.URL.Path {
		case "/git/matching-refs/tags/android-v":
			w.Write([]byte(tags.Load().(string)))
		case "/releases/tags/android-v1.0.0":
			w.Write([]byte(`{"tag_name":"android-v1.0.0","body":"- new"}`))
		default:
			t.Errorf("asked for %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()
	old := version.Version
	defer func() { version.Version = old }()
	version.Version = "v2.0.0" // the Linker core's: not what is compared
	phone := func(platform, app string) *Service {
		on := false
		s, err := New(Config{Home: t.TempDir(), Core: fakeCore{on: &on}, Platform: platform, AppVersion: app, UpdateAPI: srv.URL + "/releases/latest"})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	ctx := context.Background()

	s := phone(PlatformAndroid, "0.8.0")
	info := s.UpdateInfo(ctx, false)
	if info.Disabled != "" || info.Newer || info.Latest != "" || info.Error != "" || info.CheckedAt.IsZero() || info.Current != "v0.8.0" {
		t.Fatalf("no Android release yet: %+v", info)
	}
	// Once a day by itself; at once when asked.
	tags.Store(`[{"ref":"refs/tags/android-v1.0.0"}]`)
	n := asked.Load()
	s.ageUpdateCheck(23 * time.Hour)
	if info = s.UpdateInfo(ctx, false); info.Newer || asked.Load() != n {
		t.Fatalf("asked again within a day: %+v", info)
	}
	if info = s.UpdateInfo(ctx, true); !info.Newer || info.Latest != "v1.0.0" || !strings.HasSuffix(info.URL, "/releases/tag/android-v1.0.0") || info.CanInstall || info.Asset != "" {
		t.Fatalf("a newer one: %+v", info)
	}
	if _, err := s.DownloadUpdate(ctx); err == nil {
		t.Fatal("downloads on a phone")
	}
	if info = phone(PlatformAndroid, "1.0.0").UpdateInfo(ctx, true); info.Newer || info.Latest != "v1.0.0" {
		t.Fatalf("up to date: %+v", info)
	}

	// Off: only a check asked for looks.
	s = phone(PlatformAndroid, "0.8.0")
	off := false
	if _, err := s.SetSettings(ctx, api.SettingsRequest{UpdateReminders: &off}); err != nil {
		t.Fatal(err)
	}
	n = asked.Load()
	if info = s.UpdateInfo(ctx, false); info.Reminders || asked.Load() != n {
		t.Fatalf("reminders off: %+v", info)
	}
	if info = s.UpdateInfo(ctx, true); !info.Newer {
		t.Fatalf("a check asked for: %+v", info)
	}

	// From a store, a development build, an iPhone: never.
	n = asked.Load()
	for _, s := range []*Service{phone(PlatformAndroid, ""), phone(PlatformAndroid, "0.0.0-dev"), phone(PlatformIOS, "1.0.0")} {
		if info = s.UpdateInfo(ctx, true); info.Disabled == "" || info.Newer {
			t.Errorf("%+v", info)
		}
	}
	if asked.Load() != n {
		t.Error("a build that does not update asked GitHub")
	}
}
