package notify

import (
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/i18n/webdict"
)

// TestAppTextsMatch: the app's pages (web/src/i18n.tsx, note.<code>.title
// and .body) word every notification exactly as the system notification
// does, in every language.
func TestAppTextsMatch(t *testing.T) {
	dicts, err := webdict.Load(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	for code, tx := range Texts() {
		for i, lang := range webdict.Langs {
			for j, part := range []string{"title", "body"} {
				key := "note." + code + "." + part
				if got := dicts[lang][key]; got != tx[i][j] {
					t.Errorf("%s %s: app %q, system notification %q", lang, key, got, tx[i][j])
				}
			}
		}
	}
	for _, lang := range webdict.Langs {
		n := 0
		for k := range dicts[lang] {
			if len(k) > 5 && k[:5] == "note." {
				n++
			}
		}
		if n != 2*len(Texts()) {
			t.Errorf("%s: %d note.* texts for %d codes", lang, n, len(Texts()))
		}
	}
}
