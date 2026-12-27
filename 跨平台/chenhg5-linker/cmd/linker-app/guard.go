package main

import (
	"log"
	"os"

	"github.com/chenhg5/linker/internal/appshell"
)

// appGuard is the guardian that relaunches Linker after a crash
// (appshell.StartGuard); exitApp disarms it. Nil until armGuard.
var appGuard *appshell.Guard

// armGuard starts the guardian, once this Linker holds the instance lock
// and its daemon is up. Without one Linker still runs; a crash is then
// only repaired at the next start. quit is a normal quit, for a signal.
func armGuard(quit func()) {
	exe, err := os.Executable()
	if err != nil {
		return
	}
	g, err := appshell.StartGuard(guardCommand(exe))
	if err != nil {
		log.Printf("crash relaunch: %v", err)
		return
	}
	appGuard = g
	disarmOnSignal(quit)
}
