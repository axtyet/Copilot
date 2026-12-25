package api

import (
	"path/filepath"
	"regexp"
	"slices"
	"testing"

	"github.com/chenhg5/linker/internal/i18n/webdict"
)

// TestCodesTranslated: the app (web/src/i18n.tsx) has every summary and
// reason code in English, Simplified and Traditional Chinese, and a
// translation uses only the values its code has.
func TestCodesTranslated(t *testing.T) {
	all, err := webdict.Load(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	dicts := map[string]map[string]string{}
	for l, d := range all {
		if len(d) < 100 {
			t.Fatalf("%s: read only %d entries", l, len(d))
		}
		dicts[string(l)] = d
	}
	placeholder := regexp.MustCompile(`\{(\w+)\}`)
	check := func(prefix string, table map[string][]string, extra ...string) {
		for code, args := range table {
			for lang, d := range dicts {
				// sub.http's text has variants by status; each counts.
				keys := []string{prefix + code}
				for _, k := range []string{prefix + code + ".404", prefix + code + ".denied", prefix + code + ".hint"} {
					if _, ok := d[k]; ok {
						keys = append(keys, k)
					}
				}
				for _, k := range keys {
					text, ok := d[k]
					if !ok {
						t.Errorf("%s: no %q", lang, k)
						continue
					}
					for _, m := range placeholder.FindAllStringSubmatch(text, -1) {
						if !slices.Contains(args, m[1]) && !slices.Contains(extra, m[1]) {
							t.Errorf("%s %q uses {%s}; %s has %v", lang, k, m[1], code, args)
						}
					}
				}
			}
		}
	}
	check("chg.", Summaries)
	check("reason.", Reasons)
	// The suffixes the app adds for new_group and selected.
	for lang, d := range dicts {
		for _, k := range []string{"chg.newGroup", "chg.selected"} {
			if d[k] == "" {
				t.Errorf("%s: no %q", lang, k)
			}
		}
	}
}
