package main

import "golang.org/x/sys/windows"

// systemLangs: the user's preferred display languages (Settings › Time &
// language), such as zh-TW or en-US.
func systemLangs() []string {
	if tags, err := windows.GetUserPreferredUILanguages(windows.MUI_LANGUAGE_NAME); err == nil && len(tags) > 0 {
		return tags
	}
	return envLangs()
}
