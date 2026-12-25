package sysproxy

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// isolate points GSettings and KDE config at a temporary home, so the tests
// run the real gsettings and kwriteconfig without touching the user's
// settings. GSettings' keyfile backend needs no D-Bus or dconf.
func isolate(t *testing.T, desktop string) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("GSETTINGS_BACKEND", "keyfile")
	t.Setenv("XDG_CURRENT_DESKTOP", desktop)
	t.Setenv("DESKTOP_SESSION", "")
	t.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path="+filepath.Join(home, "no-bus"))
	return home
}

func roundTrip(t *testing.T) {
	t.Helper()
	if st, err := Get(); err != nil || st.Enabled {
		t.Fatalf("before: %+v %v", st, err)
	}
	if err := Enable("127.0.0.1", 7890); err != nil {
		t.Fatal(err)
	}
	if st, err := Get(); err != nil || !st.Enabled || st.Server != "127.0.0.1:7890" {
		t.Fatalf("after enable: %+v %v", st, err)
	}
	if err := Disable(); err != nil {
		t.Fatal(err)
	}
	if st, err := Get(); err != nil || st.Enabled {
		t.Fatalf("after disable: %+v %v", st, err)
	}
}

func TestGNOME(t *testing.T) {
	if _, ok := newGNOME(); !ok {
		t.Skip("gsettings with org.gnome.system.proxy not installed (apt install gsettings-desktop-schemas)")
	}
	isolate(t, "ubuntu:GNOME")
	roundTrip(t)
	g, _ := newGNOME()
	for schema, want := range map[string]string{
		"org.gnome.system.proxy.https:port": "7890",
		"org.gnome.system.proxy.socks:host": "'127.0.0.1'",
		"org.gnome.system.proxy:mode":       "'none'",
	} {
		s, k, _ := strings.Cut(schema, ":")
		if got, _ := g.(gnome).read(s, k); got != want {
			t.Errorf("%s = %s, want %s", schema, got, want)
		}
	}
	ignore, _ := g.(gnome).read(gnomeSchema, "ignore-hosts")
	if !strings.Contains(ignore, "'192.168.*'") || strings.Contains(ignore, "<local>") {
		t.Errorf("ignore-hosts %s", ignore)
	}
}

func TestKDE(t *testing.T) {
	if _, ok := newKDE(); !ok {
		t.Skip("kwriteconfig not installed (apt install kde-cli-tools)")
	}
	home := isolate(t, "KDE")
	roundTrip(t)
	b, err := os.ReadFile(filepath.Join(home, ".config", "kioslaverc"))
	if err != nil {
		t.Fatal(err)
	}
	conf := string(b)
	for _, want := range []string{"[Proxy Settings]", "ProxyType=0", "socksProxy=socks://127.0.0.1 7890", "NoProxyFor=localhost,127.0.0.1"} {
		if !strings.Contains(conf, want) {
			t.Errorf("kioslaverc lacks %q:\n%s", want, conf)
		}
	}
}

func TestUnsupportedDesktop(t *testing.T) {
	isolate(t, "sway")
	err := Enable("127.0.0.1", 7890)
	if !errors.Is(err, ErrUnsupported) || !strings.Contains(err.Error(), "sway") || !strings.Contains(err.Error(), "enhanced mode") {
		t.Fatalf("got %v", err)
	}
	if _, err := Get(); !errors.Is(err, ErrUnsupported) {
		t.Fatalf("get: %v", err)
	}
}

// TestKDEAlsoSetsGSettings: on Plasma, GTK apps read GSettings, so both are set.
func TestKDEAlsoSetsGSettings(t *testing.T) {
	_, okK := newKDE()
	_, okG := newGNOME()
	if !okK || !okG {
		t.Skip("needs both kwriteconfig and gsettings")
	}
	isolate(t, "KDE")
	if err := Enable("127.0.0.1", 7891); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("gsettings", "get", gnomeSchema, "mode").Output()
	if err != nil || strings.TrimSpace(string(out)) != "'manual'" {
		t.Fatalf("gsettings mode %q %v", out, err)
	}
	if err := Disable(); err != nil {
		t.Fatal(err)
	}
}

func TestGVString(t *testing.T) {
	if got := gvString(`it's \`); got != `'it\'s \\'` {
		t.Fatal(got)
	}
}
