package migration

import (
	"io/fs"
	"os"
	"path/filepath"
	"syscall"
	"testing"

	"golang.org/x/sys/unix"
)

type datalessInfo struct{ fs.FileInfo }

func (d datalessInfo) Sys() any { return &syscall.Stat_t{Flags: unix.SF_DATALESS} }

func TestDatalessCloudFileIsRecognized(t *testing.T) {
	if !cloudPlaceholder(datalessInfo{}) {
		t.Fatal("iCloud dataless flag ignored")
	}
}

func TestClashXSelectionOnlyReadsMetadata(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(home, "Library", "Preferences", "com.west2online.ClashX.plist")
	body := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>selectConfigName</key><string>Office</string><key>api-secret</key><string>fixture-private</string></dict></plist>`
	writeFixture(t, path, body)
	before, _ := os.Stat(path)
	files := platformClashXFiles(home)
	if len(files) != 1 || files[0] != "Office.yaml" {
		t.Fatal("selected ClashX configuration not read")
	}
	after, _ := os.Stat(path)
	content, _ := os.ReadFile(path)
	if !before.ModTime().Equal(after.ModTime()) || string(content) != body {
		t.Fatal("ClashX preferences changed")
	}
}
