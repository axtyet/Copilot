package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"

	"github.com/chenhg5/linker/internal/i18n"
)

// systemLang is the language of the tray menu, notifications and prompts:
// the system's preferred languages (systemLangs, per platform) decide, by
// the same rule as the app's pages.
func systemLang() i18n.Lang {
	return i18n.Detect(systemLangs())
}

// envLangs reads the POSIX locale variables, most specific first. LANGUAGE
// is a list (zh_TW:zh_CN:en).
func envLangs() []string {
	var tags []string
	if v := os.Getenv("LANGUAGE"); v != "" {
		tags = append(tags, strings.Split(v, ":")...)
	}
	for _, k := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if v := os.Getenv(k); v != "" {
			tags = append(tags, v)
		}
	}
	return tags
}

// langFile keeps the language chosen in the app's Settings, so the tray,
// notifications and prompts use it from the start, before the window opens.
const langFile = "app-lang"

// langPref is that choice ("en", "zh" or "zh-TW"), or "" to follow the
// system. The window keeps its own copy in browser storage and tells the
// app through PUT /v1/app/lang.
var langPref atomic.Value // string

// onLangChange is called (in its own goroutine) after the choice changed.
var onLangChange func()

func validLang(p string) bool {
	return p == string(i18n.En) || p == string(i18n.Zh) || p == string(i18n.ZhTW)
}

// appLang is the language of the tray menu, notifications and prompts:
// the one chosen in Settings, else the system's.
func appLang() i18n.Lang {
	if p, _ := langPref.Load().(string); validLang(p) {
		return i18n.Lang(p)
	}
	return systemLang()
}

// loadLangPref reads the saved choice from home.
func loadLangPref(home string) {
	b, err := os.ReadFile(filepath.Join(home, langFile))
	if err != nil {
		return
	}
	if p := strings.TrimSpace(string(b)); validLang(p) {
		langPref.Store(p)
	}
}

// setLangPref saves p ("system" or "" follows the system again) and
// reports whether the language in use changed.
func setLangPref(home, p string) (bool, error) {
	if p == "system" {
		p = ""
	}
	if p != "" && !validLang(p) {
		return false, fmt.Errorf("unknown language %q", p)
	}
	old, _ := langPref.Load().(string)
	if old == p {
		return false, nil
	}
	path := filepath.Join(home, langFile)
	if p == "" {
		if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
			return false, err
		}
	} else if err := os.WriteFile(path, []byte(p+"\n"), 0o600); err != nil {
		return false, err
	}
	langPref.Store(p)
	return true, nil
}
