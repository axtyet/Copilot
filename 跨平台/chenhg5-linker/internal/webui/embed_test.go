package webui

import (
	"io/fs"
	"regexp"
	"testing"
)

// Every file index.html loads must be in the embedded bundle: a missing
// script leaves the app's window white (it happened once when an ignore
// rule kept new bundle files out of git).
func TestIndexAssetsEmbedded(t *testing.T) {
	index, err := fs.ReadFile(dist, "dist/index.html")
	if err != nil {
		t.Fatal(err)
	}
	refs := regexp.MustCompile(`(?:src|href)="(?:\./|/)?(assets/[^"]+)"`).FindAllSubmatch(index, -1)
	if len(refs) == 0 {
		t.Fatal("index.html references no assets")
	}
	for _, m := range refs {
		if _, err := fs.Stat(dist, "dist/"+string(m[1])); err != nil {
			t.Errorf("index.html loads %s, which is not in the bundle: run `make web` and commit internal/webui/dist", m[1])
		}
	}
}
