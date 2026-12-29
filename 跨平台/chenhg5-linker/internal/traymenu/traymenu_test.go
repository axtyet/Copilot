package traymenu

import (
	"fmt"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/i18n"
	"github.com/chenhg5/linker/internal/sysproxy"
)

func status() api.Status {
	return api.Status{
		Running: true, Mode: "rule", Listen: "127.0.0.1:7890", Helper: "ready",
		SystemProxy: &sysproxy.Status{Enabled: true},
		Groups: []core.GroupState{
			{Name: "App: ChatGPT", Type: "select", Members: []string{"Proxy", "DIRECT"}, Selected: "Proxy"},
			{Name: "Proxy", Type: "select", Members: []string{"Auto", "hk-01", "jp-01"}, Selected: "Auto"},
			{Name: "Auto", Type: "url-test", Members: []string{"hk-01", "jp-01"}, Now: "jp-01"},
			{Name: "AI", Type: "select", Members: []string{"jp-01", "us-01"}, Selected: "us-01"},
		},
	}
}

func in(st api.Status) Input {
	return Input{Status: st, Traffic: api.Traffic{DownBPS: 1 << 21, UpBPS: 80 << 10}, GOOS: "darwin", Lines: 1, Name: "Linker",
		Delays: map[string]api.NodeDelay{"hk-01": {MS: 120}, "jp-01": {Error: "timeout"}}}
}

func find(items []Item, prefix string) (Item, bool) {
	for _, it := range items {
		if strings.HasPrefix(it.Label, prefix) {
			return it, true
		}
	}
	return Item{}, false
}

func TestBuildRunning(t *testing.T) {
	m := Build(in(status()))
	if m.Title != "↓2.0M ↑ 80K" || !strings.Contains(m.Tooltip, "↓ 2.0 MB/s") {
		t.Fatalf("title %q tooltip %q", m.Title, m.Tooltip)
	}
	if sp, ok := m.Find(SpeedID); !ok || sp.Label != "Linker is on · ↑ 80 KB/s  ↓ 2.0 MB/s" {
		t.Fatalf("speed = %+v", sp)
	}
	if it, _ := find(m.Items, "Turn Off"); it.Action.Kind != ActToggleCore || it.Action.On {
		t.Fatalf("toggle = %+v", it)
	}
	if r, _ := find(m.Items, "Rule"); !r.Checked || r.Kind != Radio || r.Action.Mode != "rule" {
		t.Fatalf("rule = %+v", r)
	}
	if g, _ := find(m.Items, "Global"); g.Checked {
		t.Fatal("global checked")
	}
	if sp, _ := find(m.Items, "Set as System Proxy"); !sp.Checked || sp.Action.On {
		t.Fatalf("system proxy = %+v (clicking turns it off)", sp)
	}
	// Groups: per-app groups are left out; the main group comes first.
	proxy, ok := find(m.Items, "Proxy: Auto")
	if !ok || proxy.Kind != Submenu {
		t.Fatalf("no Proxy submenu: %+v", m.Items)
	}
	if _, ok := find(m.Items, "App: "); ok {
		t.Fatal("per-app group in the menu")
	}
	auto, _ := find(proxy.Items, "Auto")
	hk, _ := find(proxy.Items, "hk-01")
	jp, _ := find(proxy.Items, "jp-01")
	if !auto.Checked || auto.Label != "Auto → jp-01  ·  timeout" && auto.Label != "Auto → jp-01" {
		t.Fatalf("auto = %+v", auto)
	}
	if hk.Label != "hk-01  ·  120 ms" || jp.Label != "jp-01  ·  timeout" || hk.Action != (Action{Kind: ActSelect, Group: "Proxy", Member: "hk-01"}) {
		t.Fatalf("members %+v %+v", hk, jp)
	}
	if test, _ := find(proxy.Items, "Test Latency"); test.Disabled || test.Action.Group != "Proxy" {
		t.Fatalf("test = %+v", test)
	}
	if cp, _ := find(m.Items, "Copy Terminal"); cp.Action.Text != "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890 all_proxy=socks5://127.0.0.1:7890" {
		t.Fatalf("copy = %+v", cp)
	}
}

func TestBuildStoppedAndOptions(t *testing.T) {
	st := status()
	st.Running = false
	i := in(st)
	m := Build(i)
	if m.Title != "" || m.Tooltip != "Linker is off" {
		t.Fatalf("stopped title %q tooltip %q", m.Title, m.Tooltip)
	}
	if _, ok := m.Find(SpeedID); ok {
		t.Fatal("speed shown while off")
	}
	if on, _ := find(m.Items, "Turn On"); !on.Action.On {
		t.Fatalf("turn on = %+v", on)
	}
	proxy, _ := find(m.Items, "Proxy:")
	if test, _ := find(proxy.Items, "Test Latency"); !test.Disabled {
		t.Fatal("test enabled while off")
	}
	// Speed in the menu bar is optional.
	st.Running = true
	i = in(st)
	i.Style = api.MenuBarIcon
	if m := Build(i); m.Title != "" {
		t.Fatalf("title with speed off = %q", m.Title)
	}
	// A mode set by a network policy says so.
	st.Mode, st.NetworkPolicy = "direct", "Home"
	if d, _ := find(Build(in(st)).Items, "Direct"); !d.Checked || d.Label != "Direct (network policy “Home”)" {
		t.Fatalf("direct = %+v", d)
	}
}

func TestTUNItem(t *testing.T) {
	for _, c := range []struct {
		helper, label string
		tun, disabled bool
	}{
		{"ready", "Enhanced Mode", false, false},
		{"", "Enhanced Mode (not available on this computer)", false, true},
		{"missing", "Enhanced Mode (asks for the administrator password the first time)", false, false},
		{"outdated", "Enhanced Mode (upgrades the Linker Helper first)", false, false},
		{"outdated", "Enhanced Mode", true, false}, // on already: just the switch
	} {
		st := status()
		st.Helper, st.TUN = c.helper, c.tun
		it, _ := find(Build(in(st)).Items, "Enhanced Mode")
		if it.Label != c.label || it.Disabled != c.disabled || it.Checked != c.tun || it.Action != (Action{Kind: ActTUN, On: !c.tun}) {
			t.Errorf("helper %q tun %v: %+v", c.helper, c.tun, it)
		}
	}
}

func TestTUNNeedsAdminItem(t *testing.T) {
	st := status()
	st.TUN, st.TUNNeedsAdmin, st.Helper = true, true, "missing"
	m := Build(in(st))
	tun, ok := find(m.Items, "Enhanced Mode (needs administrator rights)")
	if !ok || !tun.Checked || tun.Action != (Action{Kind: ActTUN, On: false}) {
		t.Fatalf("enhanced item = %+v", tun)
	}
	elev, ok := find(m.Items, "Restart as Administrator…")
	if !ok || elev.Kind != Button || elev.Action != (Action{Kind: ActElevate}) {
		t.Fatalf("restart item = %+v", elev)
	}
}

func TestTUNNeedsAdminBeforeElevation(t *testing.T) {
	st := status()
	st.TUN, st.AdminSupported, st.Admin, st.Helper = false, true, false, "missing"
	m := Build(in(st))
	tun, ok := find(m.Items, "Enhanced Mode (needs administrator rights)")
	if !ok || tun.Checked || tun.Action != (Action{Kind: ActTUN, On: true}) {
		t.Fatalf("enhanced item = %+v", tun)
	}
	if _, ok := find(m.Items, "Restart as Administrator…"); ok {
		t.Fatal("restart offered before enhanced mode was saved")
	}
}

func TestGroupLimits(t *testing.T) {
	st := status()
	var members []string
	for i := range 45 {
		members = append(members, fmt.Sprintf("n%02d", i))
	}
	st.Groups = []core.GroupState{{Name: "Proxy", Type: "select", Members: members, Selected: "n40"}}
	for i := range 5 {
		st.Groups = append(st.Groups, core.GroupState{Name: fmt.Sprint("G", i), Type: "select", Members: []string{"n00"}, Selected: "n00"})
	}
	m := Build(in(st))
	proxy, _ := find(m.Items, "Proxy: n40")
	radios := 0
	for _, it := range proxy.Items {
		if it.Kind == Radio {
			radios++
		}
	}
	all, _ := find(proxy.Items, "All 45")
	if radios != maxMembers || all.Action != (Action{Kind: ActOpen, Page: "locations"}) {
		t.Fatalf("radios %d all %+v", radios, all)
	}
	subs := 0
	for _, it := range m.Items {
		if it.Kind == Submenu {
			subs++
		}
	}
	more, _ := find(m.Items, "More Policy Groups (2)")
	if subs != maxGroups || more.Action.Page != "policies" {
		t.Fatalf("submenus %d more %+v", subs, more)
	}
}

func TestKeyIgnoresSpeed(t *testing.T) {
	a := in(status())
	b := in(status())
	b.Traffic = api.Traffic{DownBPS: 5, UpBPS: 7}
	if Build(a).Key() != Build(b).Key() {
		t.Fatal("speed changed the key")
	}
	c := in(status())
	c.Status.Groups[1].Selected = "hk-01"
	if Build(a).Key() == Build(c).Key() {
		t.Fatal("a new selection kept the key")
	}
}

func TestProxyCommand(t *testing.T) {
	for _, c := range []struct{ listen, goos, want string }{
		{"127.0.0.1:7890", "linux", "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890 all_proxy=socks5://127.0.0.1:7890"},
		{"0.0.0.0:7890", "darwin", "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890 all_proxy=socks5://127.0.0.1:7890"},
		{"[::]:7890", "darwin", "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890 all_proxy=socks5://127.0.0.1:7890"},
		{"[::1]:7890", "darwin", "export https_proxy=http://[::1]:7890 http_proxy=http://[::1]:7890 all_proxy=socks5://[::1]:7890"},
		{"127.0.0.1:7890", "windows", `$env:HTTPS_PROXY="http://127.0.0.1:7890"; $env:HTTP_PROXY="http://127.0.0.1:7890"; $env:ALL_PROXY="socks5://127.0.0.1:7890"`},
		{"", "linux", ""},
	} {
		if got := ProxyCommand(c.listen, c.goos); got != c.want {
			t.Errorf("ProxyCommand(%q, %s) = %q", c.listen, c.goos, got)
		}
	}
}

func TestTraditionalChinese(t *testing.T) {
	i := in(status())
	i.Lang = i18n.ZhTW
	m := Build(i)
	for _, want := range []string{"Linker 已連線 · ↑ 80 KB/s", "規則", "全域", "設為系統代理", "複製終端機代理指令", "結束 Linker"} {
		if _, ok := find(m.Items, want); !ok {
			t.Errorf("no %q", want)
		}
	}
	if bad := i18n.SimplifiedIn(Dump(m)); bad != "" {
		t.Errorf("Simplified %q in the Traditional menu", bad)
	}
	// Every text, including the ones this status does not show.
	if bad := i18n.SimplifiedIn(fmt.Sprintf("%+v", texts(i18n.ZhTW, "Linker"))); bad != "" {
		t.Errorf("Simplified %q in the Traditional texts", bad)
	}
}

func TestChinese(t *testing.T) {
	i := in(status())
	i.Lang = i18n.Zh
	m := Build(i)
	for _, want := range []string{"Linker 已连接 · ↑ 80 KB/s", "规则", "设为系统代理", "复制终端代理命令", "退出 Linker"} {
		if _, ok := find(m.Items, want); !ok {
			t.Errorf("no %q", want)
		}
	}
}

// The current subscription: a submenu naming the source in use, with
// every source to pick; hidden when there is nothing to choose.
func TestLinesFromSubmenu(t *testing.T) {
	st := status()
	if _, ok := find(Build(in(st)).Items, "Subscription"); ok {
		t.Fatal("submenu without subscriptions")
	}
	st.Sources = []api.LineSource{{ID: "subscription:tapnow", Name: "tapnow", Lines: 12}}
	single, ok := find(Build(in(st)).Items, "Subscription")
	if !ok || single.Label != "Subscription: tapnow" || len(single.Items) != 1 || single.Items[0].Action.Kind != ActUpdateSubs {
		t.Fatalf("a single source: %+v", single)
	}
	st.Sources = []api.LineSource{{ID: "profile", Lines: 2}, {ID: "subscription:tapnow", Name: "tapnow", Lines: 12}, {ID: "subscription:other", Name: "other", Lines: 3}}
	st.LinesFrom = "subscription:tapnow"
	sub, ok := find(Build(in(st)).Items, "Subscription")
	if !ok || sub.Label != "Subscription: tapnow" || sub.Kind != Submenu || len(sub.Items) != 6 || sub.Items[5].Action.Kind != ActUpdateSubs {
		t.Fatalf("submenu: %+v", sub)
	}
	want := []struct {
		label, source string
		on            bool
	}{{"All", "", false}, {"Added by hand (2)", "profile", false}, {"tapnow (12)", "subscription:tapnow", true}, {"other (3)", "subscription:other", false}}
	for i, w := range want {
		it := sub.Items[i]
		if it.Label != w.label || it.Action.Kind != ActLinesFrom || it.Action.Source != w.source || it.Checked != w.on {
			t.Errorf("item %d: %+v, want %+v", i, it, w)
		}
	}
	st.LinesFrom = ""
	in := in(st)
	in.Lang = i18n.Zh
	if sub, _ := find(Build(in).Items, "订阅"); sub.Label != "订阅：全部" || !sub.Items[0].Checked {
		t.Fatalf("zh: %+v", sub)
	}
}

// A latency changing relabels items in place: the shape stays, the labels
// differ, in the order the menu is drawn.
func TestShapeIgnoresLabels(t *testing.T) {
	a := Model{Items: []Item{
		{Kind: Button, Label: "Start"},
		{Kind: Separator},
		{Kind: Submenu, Label: "Proxy", Items: []Item{
			{Kind: Radio, Label: "jp-01  ·  120 ms", Checked: true, Action: Action{Kind: ActSelect, Group: "Proxy", Member: "jp-01"}},
			{Kind: Radio, Label: "us-01  ·  210 ms", Action: Action{Kind: ActSelect, Group: "Proxy", Member: "us-01"}},
		}},
		{Kind: Label, ID: SpeedID, Label: "↑ 1 KB/s"},
	}}
	b := Model{Items: slices.Clone(a.Items)}
	b.Items[2].Items = slices.Clone(a.Items[2].Items)
	b.Items[2].Items[1].Label = "us-01  ·  198 ms"
	if a.Key() == b.Key() {
		t.Fatal("a new latency should change the key")
	}
	if a.Shape() != b.Shape() {
		t.Fatal("a new latency should not change the shape")
	}
	if got, want := b.Labels(), []string{"Start", "jp-01  ·  120 ms", "us-01  ·  198 ms", "↑ 1 KB/s"}; !slices.Equal(got, want) {
		t.Fatalf("labels %q, want %q", got, want)
	}
	// A different choice, or a renamed submenu, is a new shape.
	c := Model{Items: slices.Clone(b.Items)}
	c.Items[2].Items = slices.Clone(b.Items[2].Items)
	c.Items[2].Items[0].Checked, c.Items[2].Items[1].Checked = false, true
	if c.Shape() == b.Shape() {
		t.Fatal("a new choice should change the shape")
	}
	d := Model{Items: slices.Clone(b.Items)}
	d.Items[2].Label = "Proxy: us-01"
	if d.Shape() == b.Shape() {
		t.Fatal("a submenu's label is part of the shape")
	}
}

// TestKeepFirstMatchesSort: keeping the first k rows as they come gives
// the same rows, in the same order, as sorting them all and taking k.
func TestKeepFirstMatchesSort(t *testing.T) {
	labels := []string{"b.test", "A.test", "c.test", "a.test", "B.test", "x", "y", "a.TEST", "z", "m", "n", "b.test", "0"}
	for k := 1; k <= len(labels)+1; k++ {
		var kept, all []routeRow
		for i, l := range labels {
			r := routeRow{label: l, route: fmt.Sprint(i)}
			kept = keepFirst(kept, r, k)
			all = append(all, r)
		}
		byName(all)
		all = all[:min(k, len(all))]
		if len(kept) != len(all) {
			t.Fatalf("k=%d: kept %d rows, want %d", k, len(kept), len(all))
		}
		for i := range all {
			if kept[i].label != all[i].label || kept[i].route != all[i].route {
				t.Fatalf("k=%d row %d: %+v, want %+v", k, i, kept[i], all[i])
			}
		}
	}
}

// TestRoutesManySites: with thousands of sites the menu shows the first by
// name and counts the rest.
func TestRoutesManySites(t *testing.T) {
	s := &api.Sites{}
	for i := range 4000 {
		s.Sites = append(s.Sites, api.SiteRule{Domain: fmt.Sprintf("site%04d.example", 3999-i), SiteRoute: api.SiteRoute{Route: "auto"}})
	}
	it, ok := routesItem(Input{Status: api.Status{Running: true}, Sites: s}, texts(i18n.En, "Linker"))
	if !ok {
		t.Fatal("no routes item")
	}
	if got := it.Items[0].Label; !strings.HasPrefix(got, "site0000.example") {
		t.Fatalf("first row %q", got)
	}
	if last := it.Items[len(it.Items)-1]; last.Kind != Button || !strings.Contains(last.Label, "3990") {
		t.Fatalf("last item %+v", last)
	}
}

// The menu-bar title keeps its length at every speed (V2EX #248): the icon
// next to it must not move once a second.
func TestTitleKeepsItsLength(t *testing.T) {
	speeds := []int64{-1, 0, 7, 980, 999, 1000, 1023, 1024, 12 << 10, 999 << 10, 1000 << 10, 1<<20 - 1, 1 << 20,
		10<<20 - 1, 10 << 20, 15 << 20, 999 << 20, 1000 << 20, 1<<30 - 1, 1 << 30, 25 << 30, 5 << 40, 1<<63 - 1}
	for _, down := range speeds {
		for _, up := range speeds {
			i := in(status())
			i.Traffic = api.Traffic{DownBPS: down, UpBPS: up}
			if got := Build(i).Title; utf8.RuneCountInString(got) != 11 {
				t.Errorf("down %d up %d: %q has %d characters, want 11", down, up, got, utf8.RuneCountInString(got))
			}
		}
	}
}

// On two lines too: the image next to the icon keeps its width.
func TestTwoLinesKeepTheirLength(t *testing.T) {
	speeds := []int64{-1, 0, 980, 1000, 12 << 10, 1000 << 10, 1 << 20, 10<<20 - 1, 999 << 20, 25 << 30, 1<<63 - 1}
	for _, down := range speeds {
		for _, up := range speeds {
			i := in(status())
			i.Lines, i.Traffic = 2, api.Traffic{DownBPS: down, UpBPS: up}
			for _, l := range Build(i).Bar.Lines {
				if utf8.RuneCountInString(l) != 5 {
					t.Errorf("down %d up %d: %q, want 5 characters", down, up, l)
				}
			}
		}
	}
}

// Counting only what goes through lines changes every speed in the tray:
// the menu bar, the menu's own line and the tooltip (Windows).
func TestProxiedSpeedOnly(t *testing.T) {
	for _, goos := range []string{"darwin", "windows", "linux"} {
		i := in(status())
		i.GOOS = goos
		i.Traffic.ProxiedUpBPS, i.Traffic.ProxiedDownBPS = 3<<10, 1<<20
		all := Build(i)
		i.Proxied = true
		m := Build(i)
		if all.Title != "↓2.0M ↑ 80K" || m.Title != "↓1.0M ↑  3K" {
			t.Errorf("%s: title %q, then %q", goos, all.Title, m.Title)
		}
		if !strings.Contains(m.Tooltip, "↓ 1.0 MB/s  ↑ 3 KB/s") {
			t.Errorf("%s: tooltip %q", goos, m.Tooltip)
		}
		if sp, _ := m.Find(SpeedID); !strings.Contains(sp.Label, "↑ 3 KB/s") || !strings.Contains(sp.Label, "↓ 1.0 MB/s") {
			t.Errorf("%s: menu line %q", goos, sp.Label)
		}
	}
}

// What the macOS menu bar shows for each style while traffic goes through
// Linker, and that it is the faded icon while none does, whatever the style.
func TestMenuBar(t *testing.T) {
	two := [2]string{"↑ 80K", "↓2.0M"} // upload on top
	const one = "↓2.0M ↑ 80K"
	for _, c := range []struct {
		style string
		lines int
		title string
		bar   Bar
	}{
		{"", 0, "", Bar{Lines: two}}, // the default
		{api.MenuBarIconSpeed, 2, "", Bar{Lines: two}},
		{api.MenuBarIconSpeed, 1, one, Bar{}},
		{api.MenuBarSpeedOnly, 2, "", Bar{NoIcon: true, Lines: two}},
		{api.MenuBarSpeedOnly, 1, one, Bar{NoIcon: true}},
		{api.MenuBarIcon, 2, "", Bar{}},
		{api.MenuBarIcon, 1, "", Bar{}},
	} {
		name := fmt.Sprintf("%q on %d", c.style, c.lines)
		i := in(status())
		i.Style, i.Lines = c.style, c.lines
		for _, capture := range []string{api.CaptureSystemProxy, api.CaptureTUN} {
			i.Status.Capture = capture
			if m := Build(i); m.Title != c.title || m.Bar != c.bar {
				t.Errorf("%s, %s: %q %+v, want %q %+v", name, capture, m.Title, m.Bar, c.title, c.bar)
			}
		}
		dim := Bar{Dim: true}
		i.Status.Capture = api.CaptureNone
		if m := Build(i); m.Title != "" || m.Bar != dim {
			t.Errorf("%s, neither switch on: %q %+v", name, m.Title, m.Bar)
		}
		i.Status.Running, i.Status.Capture = false, ""
		if m := Build(i); m.Title != "" || m.Bar != dim {
			t.Errorf("%s, off: %q %+v", name, m.Title, m.Bar)
		}
		// Elsewhere the tray stays the app's icon.
		i.GOOS = "windows"
		if m := Build(i); m.Bar != (Bar{}) {
			t.Errorf("%s, windows: %+v", name, m.Bar)
		}
	}
}

// The order of the whole menu, and its shortcuts (macOS only).
func TestMenuOrder(t *testing.T) {
	st := status()
	st.Sources = []api.LineSource{{ID: "profile", Lines: 2}, {ID: "subscription:tapnow", Name: "tapnow", Lines: 12}}
	i := in(st)
	i.Apps = []api.AppInfo{{Name: "Zed", Route: "direct"}}
	list := func(m Model) []string {
		var out []string
		for _, it := range m.Items {
			s := it.Label
			if it.Kind == Separator {
				s = "-"
			}
			if it.Shortcut != "" {
				s += " [" + it.Shortcut + "]"
			}
			out = append(out, s)
		}
		return out
	}
	mac := []string{
		"Linker is on · ↑ 80 KB/s  ↓ 2.0 MB/s", "Turn Off Linker (apps using its port lose the network)", "-",
		"Rule [OptionOrAlt+R]", "Global [OptionOrAlt+G]", "Direct [OptionOrAlt+D]", "-",
		"Subscription: All", "Proxy: Auto", "AI: us-01", "-",
		"Set as System Proxy [CmdOrCtrl+S]", "Enhanced Mode [CmdOrCtrl+E]", "Copy Terminal Proxy Command [CmdOrCtrl+C]", "-",
		"Apps & Sites", "-",
		"Open Linker", "Settings… [CmdOrCtrl+,]", "Quit Linker [CmdOrCtrl+Q]",
	}
	if got := list(Build(i)); !slices.Equal(got, mac) {
		t.Errorf("macOS:\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(mac, "\n"))
	}
	i.GOOS = "windows"
	windows := []string{
		"Linker is on · 127.0.0.1:7890", "↓ 2.0 MB/s  ↑ 80 KB/s", "Turn Off Linker (apps using its port lose the network)", "-",
		"Rule", "Global", "Direct", "-",
		"Subscription: All", "Proxy: Auto", "AI: us-01", "-",
		"Set as System Proxy", "Enhanced Mode", "Copy Terminal Proxy Command", "-",
		"Apps & Sites", "-",
		"Open Linker", "Quit Linker",
	}
	if got := list(Build(i)); !slices.Equal(got, windows) {
		t.Errorf("Windows:\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(windows, "\n"))
	}
	if sub, _ := find(Build(i).Items, "Subscription"); len(sub.Items) != 3 {
		t.Errorf("Windows: %+v", sub.Items)
	}
}

func TestUpdateError(t *testing.T) {
	ok := api.SubscriptionUpdateResult{Name: "a"}
	if err := UpdateError([]api.SubscriptionUpdateResult{ok}); err != nil {
		t.Fatal(err)
	}
	if err := UpdateError([]api.SubscriptionUpdateResult{ok, {Name: "b", Error: "HTTP 404"}}); err == nil || err.Error() != "b: HTTP 404" {
		t.Fatalf("%v", err)
	}
}

func TestCompact(t *testing.T) {
	for bps, want := range map[int64]string{
		0: "0", 980: "980", 1000: "1K", 12 << 10: "12K", 999<<10 + 1023: "999K", 1000 << 10: "0.9M", 1 << 20: "1.0M",
		1258292: "1.2M", 10<<20 - 1: "9.9M", 15 << 20: "15M", 1000 << 20: "0.9G", 1 << 30: "1.0G", 1<<63 - 1: "999T",
	} {
		if got := Compact(bps); got != want {
			t.Errorf("Compact(%d) = %q, want %q", bps, got, want)
		}
	}
}

// The system proxy points at another program: the item is not checked, and a
// click turns Linker's on instead of turning the other program's off.
func TestSystemProxyOfAnotherProgram(t *testing.T) {
	st := status()
	st.SystemProxy = &sysproxy.Status{Enabled: true, Server: "127.0.0.1:10808", Other: true}
	for _, goos := range []string{"darwin", "windows"} {
		i := in(st)
		i.GOOS = goos
		found := false
		for _, it := range Build(i).Items {
			if it.Action.Kind == ActSystemProxy {
				found = true
				if it.Checked || !it.Action.On {
					t.Errorf("%s: %+v", goos, it)
				}
			}
		}
		if !found {
			t.Errorf("%s: no system proxy item", goos)
		}
	}
}
