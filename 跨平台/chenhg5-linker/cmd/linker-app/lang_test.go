package main

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/i18n"
)

func TestLangPref(t *testing.T) {
	defer langPref.Store("")
	home := t.TempDir()
	langPref.Store("")
	if changed, err := setLangPref(home, "zh-TW"); err != nil || !changed {
		t.Fatalf("set zh-TW: changed=%v err=%v", changed, err)
	}
	if appLang() != i18n.ZhTW {
		t.Fatalf("appLang = %q", appLang())
	}
	if changed, _ := setLangPref(home, "zh-TW"); changed {
		t.Fatal("same choice reported as a change")
	}
	langPref.Store("")
	loadLangPref(home)
	if appLang() != i18n.ZhTW {
		t.Fatalf("after load: %q", appLang())
	}
	if changed, err := setLangPref(home, "ru"); err != nil || !changed || appLang() != i18n.Ru {
		t.Fatalf("set ru: changed=%v err=%v lang=%q", changed, err, appLang())
	}
	if changed, err := setLangPref(home, "fa"); err != nil || !changed || appLang() != i18n.Fa {
		t.Fatalf("set fa: changed=%v err=%v lang=%q", changed, err, appLang())
	}
	if _, err := setLangPref(home, "fr"); err == nil {
		t.Fatal("unknown language accepted")
	}
	if changed, err := setLangPref(home, "system"); err != nil || !changed {
		t.Fatalf("system: changed=%v err=%v", changed, err)
	}
	if _, err := os.Stat(filepath.Join(home, langFile)); !os.IsNotExist(err) {
		t.Fatalf("file kept after choosing system: %v", err)
	}
	if appLang() != systemLang() {
		t.Fatal("system choice does not follow the system")
	}
}
