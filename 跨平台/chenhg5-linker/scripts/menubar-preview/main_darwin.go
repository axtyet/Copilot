//go:build darwin && cgo

// Command menubar-preview renders the menu bar item as the app draws it, in
// each style, with the speed on one line and on two, and dimmed, on a light
// and a dark menu bar at 1x and 2x, and measures what a redraw costs. It draws into bitmaps: nothing appears on
// the screen and no permission is needed.
//
//	go run ./scripts/menubar-preview --out DIR
package main

/*
#cgo CFLAGS: -x objective-c -I${SRCDIR}/../../cmd/linker-app
#cgo LDFLAGS: -framework AppKit
#include <stdlib.h>
#include "trayspeed_darwin.h"

static NSImage *load_icon(const char *path) {
	NSImage *i = [[NSImage alloc] initWithContentsOfFile:[NSString stringWithUTF8String:path]];
	i.size = NSMakeSize(22, 22);
	[i setTemplate:YES];
	return i;
}

static NSBitmapImageRep *bitmap(CGFloat w, CGFloat h, int scale) {
	NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(int)(w * scale) pixelsHigh:(int)(h * scale)
		bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
	rep.size = NSMakeSize(w, h);
	return rep;
}

// The one line as the button shows it: the glyph, if any, then the title in
// steadyTitle's font (traytitle_darwin.go).
static NSImage *one_line_image(NSImage *icon, NSString *title) {
	static NSFont *font; // looked up once, like linker_speed_font
	for (int i = 0; font == nil && i < 100; i++) {
		font = [[NSFont monospacedSystemFontOfSize:[NSFont menuBarFontOfSize:0].pointSize - 1 weight:NSFontWeightRegular] retain];
	}
	NSDictionary *attrs = @{NSFontAttributeName : font, NSForegroundColorAttributeName : [NSColor blackColor]};
	NSSize s = [title sizeWithAttributes:attrs];
	CGFloat left = icon == nil ? 0 : 22;
	return [NSImage imageWithSize:NSMakeSize(left + ceil(s.width), 22) flipped:NO drawingHandler:^BOOL(NSRect r) {
		[icon drawInRect:NSMakeRect(0, 0, 22, 22)];
		[title drawAtPoint:NSMakePoint(left, (22 - s.height) / 2) withAttributes:attrs];
		return YES;
	}];
}

// item is what the button holds for a traymenu.Model: title or up and down
// may be nil.
static NSImage *item(const char *path, bool icon, bool dim, const char *title, const char *up, const char *down) {
	NSImage *i = icon ? [load_icon(path) autorelease] : nil;
	if (title != NULL) return one_line_image(i, [NSString stringWithUTF8String:title]);
	return linker_bar_image(i, dim, up == NULL ? nil : [NSString stringWithUTF8String:up], down == NULL ? nil : [NSString stringWithUTF8String:down], 22);
}

static double item_width(const char *path, bool icon, bool dim, const char *title, const char *up, const char *down) {
	@autoreleasepool {
		return item(path, icon, dim, title, up, down).size.width;
	}
}

// Draws the item on a piece of menu bar, coloured as macOS colours a
// template image there, and writes a PNG.
static bool render(const char *out, const char *path, bool icon, bool dim, const char *title, const char *up, const char *down, bool dark, int scale) {
	@autoreleasepool {
		NSImage *img = item(path, icon, dim, title, up, down);
		CGFloat w = img.size.width, pad = 10, h = 24;
		// The template's shape in the menu bar's colour.
		NSBitmapImageRep *shape = bitmap(w, 22, scale);
		[NSGraphicsContext saveGraphicsState];
		[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:shape]];
		[img drawInRect:NSMakeRect(0, 0, w, 22)];
		[(dark ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0 alpha:0.85]) set];
		NSRectFillUsingOperation(NSMakeRect(0, 0, w, 22), NSCompositingOperationSourceIn);
		[NSGraphicsContext restoreGraphicsState];
		NSBitmapImageRep *bar = bitmap(w + 2 * pad, h, scale);
		[NSGraphicsContext saveGraphicsState];
		[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:bar]];
		[(dark ? [NSColor colorWithCalibratedWhite:0.16 alpha:1] : [NSColor colorWithCalibratedWhite:0.93 alpha:1]) set];
		NSRectFill(NSMakeRect(0, 0, w + 2 * pad, h));
		// Over the bar: drawInRect: alone copies the clear parts too.
		[shape drawInRect:NSMakeRect(pad, 1, w, 22) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
		[NSGraphicsContext restoreGraphicsState];
		NSData *png = [bar representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
		return [png writeToFile:[NSString stringWithUTF8String:out] atomically:YES];
	}
}

// One redraw as the app does it each second: a new image, drawn at 2x.
static void redraw(void *icon, const char *up, const char *down) {
	@autoreleasepool {
		NSImage *img = linker_bar_image((NSImage *)icon, false, [NSString stringWithUTF8String:up], [NSString stringWithUTF8String:down], 22);
		NSBitmapImageRep *rep = bitmap(img.size.width, 22, 2);
		[NSGraphicsContext saveGraphicsState];
		[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
		[img drawInRect:NSMakeRect(0, 0, img.size.width, 22)];
		[NSGraphicsContext restoreGraphicsState];
	}
}
*/
import "C"

import (
	"flag"
	"fmt"
	"log"
	"path/filepath"
	"runtime"
	"time"
	"unsafe"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/traymenu"
)

// model is what the menu bar shows at these speeds.
func model(st style, down, up int64) traymenu.Model {
	status := api.Status{Running: true, Capture: api.CaptureSystemProxy}
	if st.idle {
		status.Capture = api.CaptureNone
	}
	return traymenu.Build(traymenu.Input{Status: status, Traffic: api.Traffic{DownBPS: down, UpBPS: up},
		Style: st.style, Lines: st.lines, GOOS: "darwin", Name: "Linker"})
}

type style struct {
	name  string // in the file names
	style string // api.MenuBarStyles
	lines int
	idle  bool // nothing goes through Linker
}

var styles = []style{
	{"icon", api.MenuBarIcon, 2, false},
	{"icon-speed-2", api.MenuBarIconSpeed, 2, false},
	{"icon-speed-1", api.MenuBarIconSpeed, 1, false},
	{"speed-2", api.MenuBarSpeedOnly, 2, false},
	{"speed-1", api.MenuBarSpeedOnly, 1, false},
	{"dimmed", api.MenuBarSpeedOnly, 2, true},
}

// cstr is s for C, nil when empty. The few kept here are never freed.
func cstr(s string) *C.char {
	if s == "" {
		return nil
	}
	return C.CString(s)
}

func main() {
	runtime.LockOSThread() // AppKit is used from one thread, as in the app
	out := flag.String("out", ".", "folder for the PNGs")
	iconPath := flag.String("icon", "cmd/linker-app/build/tray-template.png", "the menu bar glyph")
	flag.Parse()
	path := C.CString(*iconPath)

	speeds := map[string][2]int64{"idle": {0, 0}, "busy": {2200 << 10, 81 << 10}, "fast": {118 << 20, 12 << 20}}
	for _, st := range styles {
		width := -1.0
		for name, s := range speeds {
			m := model(st, s[0], s[1])
			icon, dim, title, up, down := C.bool(!m.Bar.NoIcon), C.bool(m.Bar.Dim), cstr(m.Title), cstr(m.Bar.Lines[0]), cstr(m.Bar.Lines[1])
			w := float64(C.item_width(path, icon, dim, title, up, down))
			if width >= 0 && width != w {
				log.Fatalf("%s: %s is %v pt wide, another speed %v: the item would move", st.name, name, w, width)
			}
			width = w
			for _, theme := range []string{"light", "dark"} {
				for _, scale := range []int{1, 2} {
					file := fmt.Sprintf("%s-%s-%s-%dx.png", st.name, name, theme, scale)
					if !C.render(C.CString(filepath.Join(*out, file)), path, icon, dim, title, up, down, C.bool(theme == "dark"), C.int(scale)) {
						log.Fatalf("cannot write %s", file)
					}
				}
			}
		}
		fmt.Printf("%-12s %3.0f pt wide at every speed\n", st.name, width)
	}

	const n = 2000
	i := unsafe.Pointer(C.load_icon(path))
	start := time.Now()
	for k := range n {
		m := model(styles[1], int64(k)<<13, int64(k)<<10)
		up, down := C.CString(m.Bar.Lines[0]), C.CString(m.Bar.Lines[1])
		C.redraw(i, up, down)
		C.free(unsafe.Pointer(up))
		C.free(unsafe.Pointer(down))
	}
	each := time.Since(start) / n
	fmt.Printf("one redraw: %v, %.4f%% of a CPU at one a second\n", each.Round(time.Microsecond), each.Seconds()*100)
}
