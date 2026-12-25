package main

import (
	"runtime"
	"testing"

	"github.com/wailsapp/wails/v3/pkg/application"
)

// TestReleaseSubmenusFreesItems rebuilds a menu of submenus the way the
// tray does and checks the old items are freed (#239). Without
// releaseSubmenus this grows by tens of MB.
func TestReleaseSubmenusFreesItems(t *testing.T) {
	heap := func() uint64 {
		runtime.GC()
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		return m.HeapInuse
	}
	menu := application.NewMenu()
	var subs, old []*application.Menu
	before := heap()
	for range 300 {
		releaseSubmenus(old)
		old, subs = subs, nil
		menu.Clear()
		for range 10 {
			sub := menu.AddSubmenu("group")
			subs = append(subs, sub)
			for i := range 80 {
				sub.AddRadio("line", i == 0).OnClick(func(*application.Context) {})
			}
		}
	}
	if grew := int64(heap()) - int64(before); grew > 8<<20 {
		t.Fatalf("heap grew %d KB over 300 rebuilds", grew/1024)
	}
}
