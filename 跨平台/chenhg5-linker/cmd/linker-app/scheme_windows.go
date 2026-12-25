package main

import (
	"log"
	"os"

	"golang.org/x/sys/windows/registry"
)

// registerLinkScheme makes linker:// links open this app, for the current
// user (Linker has no installer that could do it). It runs at every start,
// so the entry follows the app when it moves. The preview app does not
// register: links are the release app's.
func registerLinkScheme() {
	if isPreview() {
		return
	}
	exe, err := os.Executable()
	if err != nil {
		return
	}
	set := func(path, name, value string) error {
		k, _, err := registry.CreateKey(registry.CURRENT_USER, path, registry.SET_VALUE)
		if err != nil {
			return err
		}
		defer k.Close()
		return k.SetStringValue(name, value)
	}
	base := `Software\Classes\` + linkScheme()
	for _, e := range []struct{ path, name, value string }{
		{base, "", "URL:" + appName()},
		{base, "URL Protocol", ""},
		{base + `\DefaultIcon`, "", `"` + exe + `",0`},
		{base + `\shell\open\command`, "", `"` + exe + `" "%1"`},
	} {
		if err := set(e.path, e.name, e.value); err != nil {
			log.Printf("register %s:// links: %v", linkScheme(), err)
			return
		}
	}
}
