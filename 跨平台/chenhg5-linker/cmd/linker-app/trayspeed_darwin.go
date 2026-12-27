//go:build darwin && cgo

package main

/*
#cgo CFLAGS: -x objective-c
#cgo LDFLAGS: -framework AppKit
#include <stdbool.h>
#include <stdlib.h>
#include "trayspeed_darwin.h"

static NSStatusBarButton *linker_status_button_in(NSView *v) {
	if ([v isKindOfClass:[NSStatusBarButton class]]) return (NSStatusBarButton *)v;
	for (NSView *s in v.subviews) {
		NSStatusBarButton *b = linker_status_button_in(s);
		if (b != nil) return b;
	}
	return nil;
}

// The glyph as Wails set it, kept for good: b.image is what is drawn now.
static NSImage *linker_glyph;

static bool linker_draw_bar(bool icon, bool dim, const char *up, const char *down) {
	@autoreleasepool {
		NSStatusBarButton *b = nil;
		for (NSWindow *w in [NSApp windows]) {
			if (w.contentView != nil && (b = linker_status_button_in(w.contentView)) != nil) break;
		}
		if (b == nil) return false;
		if (linker_glyph == nil) {
			if (b.image == nil) return false; // Wails sets it a moment after the start
			linker_glyph = [b.image retain];
		}
		if (up == NULL && !dim) {
			b.image = icon ? linker_glyph : nil; // nil: a title is there instead
			[b setAccessibilityLabel:nil];
			return true;
		}
		NSString *u = up == NULL ? nil : [NSString stringWithUTF8String:up];
		NSString *d = down == NULL ? nil : [NSString stringWithUTF8String:down];
		NSImage *image = linker_bar_image(icon ? linker_glyph : nil, dim, u, d, [[NSStatusBar systemStatusBar] thickness]);
		if (image == nil) return false;
		b.image = image;
		// The text is in the image: VoiceOver reads this instead.
		[b setAccessibilityLabel:u == nil ? nil : [NSString stringWithFormat:@"%@, %@", u, d]];
		return true;
	}
}
*/
import "C"

import (
	"unsafe"

	"github.com/chenhg5/linker/internal/traymenu"
)

// drawTrayBar draws the menu bar item apart from its title
// (traymenu.Model.Bar). Wails has no call for it, so the image is set on the
// status item's button. Call it on the UI thread; false when there is no
// status item yet.
func drawTrayBar(b traymenu.Bar) bool {
	var up, down *C.char
	if b.Lines != ([2]string{}) {
		up, down = C.CString(b.Lines[0]), C.CString(b.Lines[1])
		defer C.free(unsafe.Pointer(up))
		defer C.free(unsafe.Pointer(down))
	}
	return bool(C.linker_draw_bar(C.bool(!b.NoIcon), C.bool(b.Dim), up, down))
}
