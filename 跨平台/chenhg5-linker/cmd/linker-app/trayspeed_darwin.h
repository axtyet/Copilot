// The macOS menu bar item: Linker's glyph, faded while nothing goes through
// Linker, and the upload speed above the download speed (each optional), as
// one template image. A status item's title is
// one line, so the text is drawn into the image; AppKit draws it with the
// system's fixed-width font at the scale of the screen it is on, and
// colours a template like the rest of the menu bar (light, dark, pressed).
//
// Shared by the app (trayspeed_darwin.go) and the tool that renders it for a
// look and measures it (scripts/menubar-preview).
#import <AppKit/AppKit.h>
#include <stdbool.h>

// linker_speed_font is small enough for two lines in the menu bar's 22 pt.
// It is looked up once and kept: AppKit throws on a missing font, and a
// lookup comes back empty now and then while other threads look fonts up too
// (about one in ten with four threads at it, none in 300,000 with one). Call
// it on the UI thread.
static inline NSFont *linker_speed_font(void) {
	static NSFont *font;
	if (font == nil) {
		font = [NSFont monospacedSystemFontOfSize:9 weight:NSFontWeightMedium];
		if (font == nil) font = [NSFont userFixedPitchFontOfSize:9];
		[font retain];
	}
	return font;
}

// linker_dim is how strong the icon stays while nothing goes through Linker.
#define LINKER_DIM 0.4

// linker_bar_image is the icon (a square as high as the menu bar, nil for
// none; faded with dim) followed by the two lines (up nil for none), or nil
// without a font. up and down always have the same number of characters
// (traymenu), so the image keeps its width. It is autoreleased.
static inline NSImage *linker_bar_image(NSImage *icon, bool dim, NSString *up, NSString *down, CGFloat height) {
	NSDictionary *attrs = nil;
	CGFloat text = 0, left = icon == nil ? 0 : height, cap = 0, descender = 0;
	if (up != nil) {
		NSFont *font = linker_speed_font();
		if (font == nil) return nil;
		attrs = @{NSFontAttributeName : font, NSForegroundColorAttributeName : [NSColor blackColor]};
		text = ceil(MAX([up sizeWithAttributes:attrs].width, [down sizeWithAttributes:attrs].width));
		cap = font.capHeight;
		descender = font.descender;
	}
	NSImage *image = [NSImage imageWithSize:NSMakeSize(left + text, height)
	                                flipped:NO
	                         drawingHandler:^BOOL(NSRect r) {
		// A template's colour comes from the menu bar, its strength from here.
		[icon drawInRect:NSMakeRect(0, 0, height, height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:dim ? LINKER_DIM : 1];
		if (up == nil) return YES;
		// Centred by the height of the digits, not of the line boxes, which
		// leave room for accents and tails that these lines never have.
		CGFloat gap = 3.5, low = (height - 2 * cap - gap) / 2;
		// drawAtPoint takes the line box's corner, a descender below the
		// baseline (descender is negative).
		[down drawAtPoint:NSMakePoint(left, low + descender) withAttributes:attrs];
		[up drawAtPoint:NSMakePoint(left, low + cap + gap + descender) withAttributes:attrs];
		return YES;
	}];
	[image setTemplate:YES];
	return image;
}
