package migration

import (
	"bytes"
	"context"
	"io/fs"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func platformLocations(home, data string) []location { return knownLocations("darwin", home, data) }
func cloudPlaceholder(info fs.FileInfo) bool {
	s, ok := info.Sys().(*syscall.Stat_t)
	return ok && s.Flags&unix.SF_DATALESS != 0
}

// Extract only the selection key from bounded, read-only preference bytes.
// No defaults write or source application launch is involved.
func platformClashXFiles(home string) []string {
	var files []string
	for _, name := range []string{"com.west2online.ClashX.plist", "com.west2online.ClashXPro.plist"} {
		body, _, reason := scopedRead(filepath.Join(home, "Library", "Preferences"), name)
		if reason != "" {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		cmd := exec.CommandContext(ctx, "/usr/bin/plutil", "-extract", "selectConfigName", "raw", "-o", "-", "-")
		cmd.Stdin = bytes.NewReader(body)
		out, err := cmd.Output()
		cancel()
		if err != nil {
			continue
		}
		selected := strings.TrimSpace(string(out))
		if selected != "" && !strings.ContainsAny(selected, "/\\\r\n") {
			files = append(files, selected+".yaml")
		}
	}
	return files
}
