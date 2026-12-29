package daemon

import (
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/backup"
)

// A Linker backup given to an import is named as one, encrypted or not,
// whatever its file is called.
func TestImportNamesALinkerBackup(t *testing.T) {
	on := false
	s, err := New(Config{Home: t.TempDir(), Core: fakeCore{on: &on}})
	if err != nil {
		t.Fatal(err)
	}
	plain := `{"format":"linker-backup","version":1,"profile":{"mode":"rule"}}`
	locked, err := backup.Encrypt([]byte(plain), "a passphrase")
	if err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{"plain": plain, "encrypted": string(locked), "with a BOM": "\ufeff" + plain} {
		_, nodes := s.ImportNodes(api.ImportRequest{Text: text})
		_, clash := s.ImportClash(api.ClashImport{YAML: text})
		_, surge := s.ImportSurge(api.SurgeImport{Conf: text})
		for from, err := range map[string]error{"nodes": nodes, "clash": clash, "surge": surge} {
			if code, why := apiErr(err); code != api.CodeInvalid || why != api.ReasonImportBackup {
				t.Errorf("%s, %s: %v", name, from, err)
			}
		}
	}
	// Other JSON keeps its own error, and a line may have the word in its name.
	if _, err := s.ImportNodes(api.ImportRequest{Text: `{"note":"linker-backup"}`}); err == nil {
		t.Error("took JSON that is no config")
	} else if _, why := apiErr(err); why == api.ReasonImportBackup {
		t.Error("other JSON is called a backup")
	}
	if r, err := s.ImportNodes(api.ImportRequest{Text: "trojan://pw@192.0.2.1:443#linker-backup"}); err != nil || len(r.Imported) != 1 {
		t.Errorf("%+v %v", r, err)
	}
}
