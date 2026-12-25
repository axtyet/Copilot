package webdict

import (
	"path/filepath"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/i18n"
)

// Every language has every key, and no key twice.
func TestSameKeys(t *testing.T) {
	d, err := Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	if len(d[i18n.En]) < 1000 {
		t.Fatalf("only %d English texts: the dictionaries were not found", len(d[i18n.En]))
	}
	for _, l := range Langs[1:] {
		for k := range d[i18n.En] {
			if _, ok := d[l][k]; !ok {
				t.Errorf("%s: no %q", l, k)
			}
		}
		for k := range d[l] {
			if _, ok := d[i18n.En][k]; !ok {
				t.Errorf("%s: %q is not an English key", l, k)
			}
		}
	}
}

func TestParse(t *testing.T) {
	src := "const en = {\n  \"a\": \"A \\\"q\\\"\",\n};\nconst zh: Record<Key, string> = {\n  \"a\": \"甲\",\n};\nconst zhTW: Record<Key, string> = {\n  \"a\": \"乙\",\n};\n"
	d, err := Parse(src)
	if err != nil || d[i18n.En]["a"] != `A "q"` || d[i18n.Zh]["a"] != "甲" || d[i18n.ZhTW]["a"] != "乙" {
		t.Fatalf("%v %v", d, err)
	}
	if _, err := Parse(strings.Replace(src, "zhTW", "zhHK", 1)); err == nil {
		t.Fatal("a missing dictionary passed")
	}
}

// Traditional texts use no Simplified-only characters.
func TestTraditionalHasNoSimplified(t *testing.T) {
	d, err := Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	for k, v := range d[i18n.ZhTW] {
		if bad := i18n.SimplifiedIn(v); bad != "" {
			t.Errorf("zh-TW %s: Simplified %q in %q", k, bad, v)
		}
	}
}
