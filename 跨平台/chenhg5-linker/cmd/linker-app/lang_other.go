//go:build !windows

package main

import (
	"os/exec"
	"runtime"
	"strings"
)

// systemLangs: on macOS the AppleLanguages list (System Settings ›
// Language & Region), else the locale variables.
func systemLangs() []string {
	if runtime.GOOS == "darwin" {
		if out, err := exec.Command("/usr/bin/defaults", "read", "-g", "AppleLanguages").Output(); err == nil {
			// ( "zh-Hant-TW", "en-US" )
			var tags []string
			for _, line := range strings.Split(string(out), "\n") {
				if l := strings.Trim(strings.TrimSpace(line), `",()`); l != "" {
					tags = append(tags, l)
				}
			}
			if len(tags) > 0 {
				return tags
			}
		}
	}
	return envLangs()
}
