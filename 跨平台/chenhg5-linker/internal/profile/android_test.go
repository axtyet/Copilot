package profile

import (
	"strings"
	"testing"
)

func TestIsPackageName(t *testing.T) {
	for s, want := range map[string]bool{
		"org.telegram.messenger": true,
		"com.android.chrome":     true,
		"a.b_1":                  true,
		"Telegram":               false,
		"ChatGPT Helper":         false,
		"/usr/bin/curl":          false,
		"com..x":                 false,
		"1com.x":                 false,
		"curl.exe.":              false,
	} {
		if IsPackageName(s) != want {
			t.Errorf("IsPackageName(%q) = %v", s, !want)
		}
	}
}

func TestValidateAndroid(t *testing.T) {
	for _, tc := range []struct {
		a    *Android
		errs []string
	}{
		{nil, nil},
		{&Android{}, nil},
		{&Android{PerApp: "exclude", Apps: []string{"com.android.chrome"}}, nil},
		{&Android{PerApp: "off", Apps: []string{"com.android.chrome"}}, nil},
		{&Android{PerApp: "only"}, []string{"want off, include or exclude"}},
		{&Android{PerApp: "include"}, []string{"at least one app"}},
		{&Android{Apps: []string{"Chrome", "a.b", "a.b"}}, []string{"not a package name", "listed twice"}},
	} {
		errs := validateAndroid(tc.a)
		if len(errs) != len(tc.errs) {
			t.Errorf("%+v: %v", tc.a, errs)
			continue
		}
		for i, e := range errs {
			if !strings.Contains(e.Error(), tc.errs[i]) {
				t.Errorf("%+v: %v", tc.a, e)
			}
		}
	}
}

// The android section is part of the profile: it survives a round trip,
// a bad one fails Resolve, and importing another config keeps this
// device's per-app VPN.
func TestAndroidInProfile(t *testing.T) {
	p := Default()
	p.Android = &Android{PerApp: PerAppInclude, Apps: []string{"org.telegram.messenger"}}
	c := p.Clone()
	if c.Android == nil || c.Android.PerApp != PerAppInclude || c.Android.Apps[0] != "org.telegram.messenger" {
		t.Fatalf("clone: %+v", c.Android)
	}
	if _, err := p.Resolve(nil); err != nil {
		t.Fatal(err)
	}
	bad := p.Clone()
	bad.Android.PerApp = "sometimes"
	if _, err := bad.Resolve(nil); err == nil || !strings.Contains(err.Error(), "android.per_app") {
		t.Fatalf("Resolve: %v", err)
	}
	imported := Default()
	got, _ := ImportLocal(p, imported, nil)
	if got.Android == nil || got.Android.PerApp != PerAppInclude {
		t.Fatalf("import: %+v", got.Android)
	}
	got.Android.Apps[0] = "x.y"
	if p.Android.Apps[0] != "org.telegram.messenger" {
		t.Fatal("import shares the current profile's list")
	}
}
