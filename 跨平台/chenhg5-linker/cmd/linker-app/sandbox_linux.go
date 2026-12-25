package main

import (
	"log"
	"os"
	"strings"
)

// webkitSandbox keeps WebKit's web process sandbox where the system allows
// it. WebKitGTK starts that process in a bubblewrap sandbox, which needs
// unprivileged user namespaces; Ubuntu 24.04 lets only programs with an
// AppArmor profile allowing them create one. The .deb installs that profile
// (dev.linker.app); an AppImage cannot, and without it WebKit aborts at
// start. There the sandbox is turned off: the window only shows Linker's
// own built-in pages, never web content from elsewhere.
func webkitSandbox() {
	if os.Getenv("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS") != "" {
		return
	}
	b, err := os.ReadFile("/proc/sys/kernel/apparmor_restrict_unprivileged_userns")
	if err != nil || strings.TrimSpace(string(b)) != "1" {
		return // user namespaces are not restricted
	}
	if cur, err := os.ReadFile("/proc/self/attr/current"); err == nil && strings.HasPrefix(string(cur), "dev.linker.app") {
		return // running under Linker's profile, which allows them
	}
	_ = os.Setenv("WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS", "1")
	log.Printf("webkit sandbox off: this system restricts user namespaces and Linker runs without its AppArmor profile (the .deb installs one)")
}
