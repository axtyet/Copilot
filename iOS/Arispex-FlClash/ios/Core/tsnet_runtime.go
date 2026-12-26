package main

import (
	"runtime"
	"runtime/debug"
)

// Trades a little CPU for memory, which the packet tunnel has 50 MiB of.
func init() {
	debug.SetGCPercent(25)
	runtime.GOMAXPROCS(2)
}
