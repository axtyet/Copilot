package profile

import (
	"fmt"
	"regexp"
)

// Per-app VPN modes (Android.PerApp).
const (
	// PerAppOff: every app uses the VPN (the default).
	PerAppOff = "off"
	// PerAppInclude: only the listed apps use the VPN.
	PerAppInclude = "include"
	// PerAppExclude: the listed apps bypass the VPN.
	PerAppExclude = "exclude"
)

// Android holds settings only Linker for Android uses; other platforms
// ignore them.
type Android struct {
	// PerApp decides which apps use the VPN at all: off (all of them),
	// include (only Apps) or exclude (all but Apps). An app outside the VPN
	// never reaches the core, so no rule applies to it.
	PerApp string `yaml:"per_app,omitempty" json:"per_app,omitempty"`
	// Apps are Android package names, e.g. org.telegram.messenger.
	Apps []string `yaml:"apps,omitempty" json:"apps,omitempty"`
	// Unknown keeps keys this version does not know, so saving a profile
	// written by a newer Linker does not drop them.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// packageName is an Android application ID: two or more dot-separated
// segments, each starting with a letter.
var packageName = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$`)

// IsPackageName reports whether s looks like an Android package name.
func IsPackageName(s string) bool { return packageName.MatchString(s) }

// validateAndroid checks the android section.
func validateAndroid(a *Android) []error {
	if a == nil {
		return nil
	}
	var errs []error
	switch a.PerApp {
	case "", PerAppOff, PerAppInclude, PerAppExclude:
	default:
		errs = append(errs, fmt.Errorf("android.per_app %q: want off, include or exclude", a.PerApp))
	}
	seen := map[string]bool{}
	for i, app := range a.Apps {
		switch {
		case !IsPackageName(app):
			errs = append(errs, fmt.Errorf("android.apps[%d] %q: not a package name (like org.example.app)", i, app))
		case seen[app]:
			errs = append(errs, fmt.Errorf("android.apps[%d] %q: listed twice", i, app))
		}
		seen[app] = true
	}
	if a.PerApp == PerAppInclude && len(a.Apps) == 0 {
		errs = append(errs, fmt.Errorf("android.per_app include: list at least one app, or no app would use the VPN"))
	}
	return errs
}
