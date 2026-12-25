package profile

import (
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/i18n"
	"github.com/chenhg5/linker/internal/i18n/webdict"
)

// The app translates every reason a module part is skipped: each code has
// mod.reason.<code> in every language (web/src/i18n.tsx), with the same
// English text.
func TestSkipReasonsTranslated(t *testing.T) {
	dicts, err := webdict.Load(filepath.Join("..", ".."))
	if err != nil {
		t.Skip("web sources not present")
	}
	for code, en := range SkipReasons {
		key := "mod.reason." + code
		for _, l := range webdict.Langs {
			if dicts[l][key] == "" {
				t.Errorf("%s: no %s", l, key)
			}
		}
		if dicts[i18n.En][key] != en {
			t.Errorf("%s: the English text %q differs from %q", key, dicts[i18n.En][key], en)
		}
	}
}
