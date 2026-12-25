package migration

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const clashFixture = "proxies:\n  - {name: Demo, type: http, server: 192.0.2.1, port: 8080, username: fixture-user, password: fixture-secret}\nproxy-groups:\n  - {name: Proxy, type: select, proxies: [Demo]}\nrules: [\"MATCH,Proxy\"]\n"
const surgeFixture = "[Proxy]\nDemo = http, 192.0.2.1, 8080, username=fixture-user, password=fixture-secret\n[Proxy Group]\nProxy = select, Demo\n[Rule]\nFINAL,Proxy\n"

func writeFixture(t *testing.T, path, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestKnownClientsAndReadOnlyMetadata(t *testing.T) {
	home := t.TempDir()
	data := filepath.Join(home, "Library", "Application Support")
	paths := []string{
		filepath.Join(data, "com.nssurge.surge-mac", "Local.conf"),
		filepath.Join(data, "com.nssurge.surge-mac", "Profiles", "Nested.conf"),
		filepath.Join(home, "Library", "Mobile Documents", "iCloud~com~nssurge~inc~surge", "Documents", "Cloud.conf"),
		filepath.Join(home, ".config", "clash", "config.yaml"),
		filepath.Join(data, "io.github.clash-verge-rev.clash-verge-rev", "profiles", "active.yaml"),
		filepath.Join(data, "mihomo-party", "profiles", "active.yaml"),
	}
	before := map[string]fs.FileInfo{}
	for i, p := range paths {
		body := clashFixture
		if i < 3 {
			body = surgeFixture
		}
		writeFixture(t, p, body)
		before[p], _ = os.Stat(p)
	}
	writeFixture(t, filepath.Join(data, "io.github.clash-verge-rev.clash-verge-rev", "profiles.yaml"), "current: active\nitems:\n  - {uid: active, name: Verge profile, file: active.yaml, type: local}\n  - {uid: script, name: Script, file: script.js, type: script}\n")
	writeFixture(t, filepath.Join(data, "mihomo-party", "profile.yaml"), "current: active\nitems:\n  - {id: active, name: Party profile, type: remote}\n")
	d := New(Options{Home: home, AppData: data, Platform: "darwin", SelectedClashX: []string{"config.yaml"}})
	list := d.Detect()
	if len(list) != 6 {
		t.Fatalf("found %d configurations, want 6", len(list))
	}
	current := 0
	for _, c := range list {
		if !c.Available || c.Proxies != 1 || c.Groups != 1 || c.ModifiedAt.IsZero() {
			t.Fatal("metadata or counts were lost")
		}
		if c.Current {
			current++
		}
		_, body, err := d.Read(c.ID)
		if err != nil || len(body) == 0 {
			t.Fatal("detected ID cannot be migrated")
		}
	}
	if current != 3 {
		t.Fatalf("current configurations: %d", current)
	}
	b, _ := json.Marshal(list)
	var objects []map[string]any
	if err := json.Unmarshal(b, &objects); err != nil {
		t.Fatal(err)
	}
	allowed := map[string]bool{"id": true, "software": true, "name": true, "format": true, "modified_at": true, "proxies": true, "groups": true, "current": true, "available": true, "reason": true, "reason_code": true}
	for _, object := range objects {
		for key := range object {
			if !allowed[key] {
				t.Fatalf("non-metadata response key %s", key)
			}
		}
	}
	for _, secret := range []string{"fixture-secret", "fixture-user", "192.0.2.1", home, "Demo"} {
		if strings.Contains(string(b), secret) {
			t.Fatal("list exposed configuration contents or a path")
		}
	}
	for i, p := range paths {
		info, _ := os.Stat(p)
		body, _ := os.ReadFile(p)
		want := clashFixture
		if i < 3 {
			want = surgeFixture
		}
		if !info.ModTime().Equal(before[p].ModTime()) || string(body) != want {
			t.Fatal("discovery modified a source file")
		}
	}
}

func TestWindowsVergeLocation(t *testing.T) {
	home := t.TempDir()
	data := filepath.Join(home, "AppData", "Roaming")
	root := filepath.Join(data, "io.github.clash-verge-rev.clash-verge-rev")
	writeFixture(t, filepath.Join(root, "profiles.yaml"), "current: p\nitems: [{uid: p, file: p.yaml, name: Windows, type: local}]\n")
	writeFixture(t, filepath.Join(root, "profiles", "p.yaml"), clashFixture)
	list := New(Options{Home: home, AppData: data, Platform: "windows"}).Detect()
	if len(list) != 1 || !list[0].Available || !list[0].Current {
		t.Fatal("Windows current profile not discovered")
	}
}

func TestFailuresDoNotHideReadableConfigurations(t *testing.T) {
	root := t.TempDir()
	writeFixture(t, filepath.Join(root, "valid.conf"), surgeFixture)
	writeFixture(t, filepath.Join(root, "broken.conf"), "[Proxy]\ninvalid = fixture-secret\n")
	writeFixture(t, filepath.Join(root, ".pending.conf.icloud"), "")
	d := &Detector{locations: []location{{"Surge", root, "surge", "flat"}}}
	list := d.Detect()
	good, bad := 0, 0
	for _, c := range list {
		if c.Available {
			good++
		} else {
			bad++
			if c.Reason == "" {
				t.Fatal("failure has no reason")
			}
		}
	}
	if good != 1 || bad != 2 {
		t.Fatal("one unreadable file interrupted discovery")
	}
	if !strings.Contains(readReason(fs.ErrPermission), "permission") {
		t.Fatal("permission error not classified")
	}
	for _, id := range []string{filepath.Join(root, "valid.conf"), "../../etc/passwd", "source_not-a-detected-id"} {
		if _, _, err := d.Read(id); !errors.Is(err, ErrUnknown) {
			t.Fatal("migration accepted a caller supplied path")
		}
	}
}

func TestIndexTraversalAndEscapingSymlink(t *testing.T) {
	root := t.TempDir()
	outside := filepath.Join(t.TempDir(), "outside.yaml")
	writeFixture(t, outside, clashFixture)
	writeFixture(t, filepath.Join(root, "profiles.yaml"), "current: bad\nitems: [{uid: bad, file: ../outside.yaml, name: Traversal, type: local}]\n")
	d := &Detector{locations: []location{{"Clash Verge Rev", root, "clash", "verge"}}}
	list := d.Detect()
	if len(list) != 1 || list[0].Available || list[0].Reason == "" {
		t.Fatal("index traversal accepted")
	}
	if err := os.MkdirAll(filepath.Join(root, "profiles"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(root, "profiles", "escape.yaml")); err != nil {
		if runtime.GOOS == "windows" {
			t.Skip("symlinks require privileges")
		}
		t.Fatal(err)
	}
	writeFixture(t, filepath.Join(root, "profiles.yaml"), "current: p\nitems: [{uid: p, file: escape.yaml, name: Escape, type: local}]\n")
	list = d.Detect()
	if len(list) != 1 || list[0].Available {
		t.Fatal("symlink escaped the known source directory")
	}
}

func TestUnreadableSourceDoesNotAbortDetection(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("Unix permission fixture requires a non-root user")
	}
	root := t.TempDir()
	path := filepath.Join(root, "private.conf")
	writeFixture(t, path, surgeFixture)
	writeFixture(t, filepath.Join(root, "readable.conf"), surgeFixture)
	if err := os.Chmod(path, 0000); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(path, 0600)
	list := (&Detector{locations: []location{{"Surge", root, "surge", "flat"}}}).Detect()
	good, bad := 0, 0
	for _, c := range list {
		if c.Available {
			good++
		} else {
			bad++
			if !strings.Contains(c.Reason, "permission") {
				t.Fatal("missing permission reason")
			}
		}
	}
	if good != 1 || bad != 1 {
		t.Fatal("unreadable source hid readable source")
	}
}

func TestClashXCurrentSelectionIsNeverGuessed(t *testing.T) {
	home := t.TempDir()
	writeFixture(t, filepath.Join(home, ".config", "clash", "config.yaml"), clashFixture)
	list := New(Options{Home: home, Platform: "darwin"}).Detect()
	if len(list) != 1 || list[0].Current || !list[0].Available {
		t.Fatal("default filename was guessed as the current profile")
	}
}
