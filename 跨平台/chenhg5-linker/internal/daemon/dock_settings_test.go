package daemon

import (
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

// "Hide the Dock icon when the window is closed": macOS app only, off by
// default, kept in state.json (read before the app starts), and the app
// hears of a change.
func TestHideDockIconSetting(t *testing.T) {
	old := dockOS
	t.Cleanup(func() { dockOS = old })
	dockOS = true
	home := t.TempDir()
	open := func(exe string) *Service {
		s, err := New(Config{Home: home, Core: nopCore{}, SystemProxy: nopProxy{}, AppExe: exe})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open("/Applications/Linker.app/Contents/MacOS/Linker")
	if v := s.Settings().HideDockIcon; v == nil || *v {
		t.Fatalf("default: %v", v)
	}
	heard := make(chan bool, 4)
	s.SetDockHook(func(hide bool) { heard <- hide })
	on, off := true, false
	if _, err := s.PatchSettings(api.SettingsPatch{HideDockIcon: &on, DryRun: true}); err != nil || s.HideDockIcon() {
		t.Fatalf("dry run: %v, %v", err, s.HideDockIcon())
	}
	if _, err := s.PatchSettings(api.SettingsPatch{HideDockIcon: &on}); err != nil || !s.HideDockIcon() {
		t.Fatalf("on: %v, %v", err, s.HideDockIcon())
	}
	wait := func(want bool) {
		t.Helper()
		select {
		case got := <-heard:
			if got != want {
				t.Fatalf("hook got %v, want %v", got, want)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the app did not hear of the change")
		}
	}
	wait(true)
	// The same value again is no change for the app.
	if _, err := s.PatchSettings(api.SettingsPatch{HideDockIcon: &on}); err != nil {
		t.Fatal(err)
	}
	if silent, hide := AppStartState(home); !silent || !hide {
		t.Fatalf("start state: silent %v, hide %v", silent, hide)
	}
	if _, err := s.PatchSettings(api.SettingsPatch{HideDockIcon: &off}); err != nil || s.HideDockIcon() {
		t.Fatalf("off: %v, %v", err, s.HideDockIcon())
	}
	wait(false)
	select {
	case v := <-heard:
		t.Fatalf("an unchanged value reached the app: %v", v)
	default:
	}
	// Outside the app, or on another system: left out and refused.
	if v := open("").Settings().HideDockIcon; v != nil {
		t.Fatalf("outside the app: %v", *v)
	}
	if _, err := open("").PatchSettings(api.SettingsPatch{HideDockIcon: &on}); err == nil {
		t.Fatal("outside the app: accepted")
	}
	dockOS = false
	s2 := open("/usr/lib/linker/linker-app")
	if v := s2.Settings().HideDockIcon; v != nil {
		t.Fatalf("not macOS: %v", *v)
	}
	if _, err := s2.PatchSettings(api.SettingsPatch{HideDockIcon: &on}); err == nil {
		t.Fatal("not macOS: accepted")
	}
	if _, hide := AppStartState(home); hide {
		t.Fatal("not macOS: start without the icon")
	}
}

// The menu bar's style: only in the app on macOS, icon and speed on two lines
// until chosen, kept, and one choice with the older speed switch.
func TestMenuBarStyleSetting(t *testing.T) {
	old := dockOS
	t.Cleanup(func() { dockOS = old })
	const app = "/Applications/Linker.app/Contents/MacOS/linker-app"
	home := t.TempDir()
	open := func(app string) *Service {
		s, err := New(Config{Home: home, Core: nopCore{}, SystemProxy: nopProxy{}, AppExe: app})
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	want := func(when string, s *Service, style string, lines int) {
		t.Helper()
		got, n := s.MenuBar()
		set := s.Settings()
		if got != style || n != lines || *set.MenuBarStyle != style || *set.MenuBarSpeedLines != lines || *set.MenuBarSpeed != (style != api.MenuBarIcon) {
			t.Fatalf("%s: %s on %d; settings %s, %d, speed %v; want %s on %d", when, got, n, *set.MenuBarStyle, *set.MenuBarSpeedLines, *set.MenuBarSpeed, style, lines)
		}
	}
	patch := func(s *Service, p api.SettingsPatch) {
		t.Helper()
		if _, err := s.PatchSettings(p); err != nil {
			t.Fatal(err)
		}
	}
	on, off, one, three := true, false, 1, 3
	icon, only, odd := api.MenuBarIcon, api.MenuBarSpeedOnly, "logo"

	// Someone who had turned the speed off before there were styles.
	dockOS = false
	patch(open(app), api.SettingsPatch{MenuBarSpeed: &off})
	dockOS = true
	want("speed was off", open(app), api.MenuBarIcon, 2)
	patch(open(app), api.SettingsPatch{MenuBarSpeed: &on})
	s := open(app)
	want("default", s, api.MenuBarIconSpeed, 2)

	patch(s, api.SettingsPatch{MenuBarStyle: &only, MenuBarSpeedLines: &one, DryRun: true})
	want("dry run", s, api.MenuBarIconSpeed, 2)
	patch(s, api.SettingsPatch{MenuBarStyle: &only, MenuBarSpeedLines: &one})
	want("speed only", open(app), api.MenuBarSpeedOnly, 1)
	patch(s, api.SettingsPatch{MenuBarStyle: &icon})
	want("icon", s, api.MenuBarIcon, 1)

	// An older client sends everything back with its switch changed.
	set := s.Settings()
	set.MenuBarSpeed, set.LaunchAtLogin = &on, nil
	if _, err := s.SetSettings(set); err != nil {
		t.Fatal(err)
	}
	want("older client", s, api.MenuBarIconSpeed, 1)

	// What the speed counts is its own choice, on every desktop.
	proxied, direct := api.MenuBarTrafficProxied, "direct"
	if got := s.MenuBarTraffic(); got != api.MenuBarTrafficAll {
		t.Fatalf("the speed counts %q by default", got)
	}
	patch(s, api.SettingsPatch{MenuBarSpeedTraffic: &proxied, DryRun: true})
	if got := s.MenuBarTraffic(); got != api.MenuBarTrafficAll {
		t.Fatalf("a dry run changed it to %q", got)
	}
	patch(s, api.SettingsPatch{MenuBarSpeedTraffic: &proxied})
	if re := open(app); re.MenuBarTraffic() != proxied || *re.Settings().MenuBarSpeedTraffic != proxied {
		t.Fatalf("after a restart it counts %q", re.MenuBarTraffic())
	}
	want("with another speed", s, api.MenuBarIconSpeed, 1)
	if _, err := s.PatchSettings(api.SettingsPatch{MenuBarSpeedTraffic: &direct}); err == nil {
		t.Fatal("accepted an unknown traffic")
	}
	if _, err := open("").PatchSettings(api.SettingsPatch{MenuBarSpeedTraffic: &proxied}); err == nil {
		t.Fatal("accepted outside the app")
	}

	for _, bad := range []api.SettingsPatch{{MenuBarStyle: &odd}, {MenuBarSpeedLines: &three}} {
		if _, err := s.PatchSettings(bad); err == nil {
			t.Fatalf("accepted %+v", bad)
		}
	}
	refused := func(where string, s *Service) {
		t.Helper()
		if set := s.Settings(); set.MenuBarStyle != nil || set.MenuBarSpeedLines != nil {
			t.Fatalf("%s: offered", where)
		}
		for _, p := range []api.SettingsPatch{{MenuBarStyle: &icon}, {MenuBarSpeedLines: &one}} {
			if _, err := s.PatchSettings(p); err == nil {
				t.Fatalf("%s: accepted", where)
			}
		}
	}
	refused("outside the app", open(""))
	dockOS = false
	refused("not macOS", open(app))
}
