package appicon

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

// iconSource is the outermost .app bundle containing exe, so helpers such
// as "Google Chrome Helper.app" inside Chrome.app get Chrome's icon.
func iconSource(exe string) string {
	i := strings.Index(exe, ".app/")
	if i < 0 {
		return ""
	}
	return exe[:i+len(".app")]
}

// jxa asks AppKit for the bundle's icon (the same one Finder shows, also
// for apps that keep it only in an asset catalog) and writes it as PNG.
const jxa = `
ObjC.import('AppKit');
function run(argv) {
  var size = parseInt(argv[2]);
  var icon = $.NSWorkspace.sharedWorkspace.iconForFile(argv[0]);
  var rep = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, size, size, 8, 4, true, false, $.NSDeviceRGBColorSpace, 0, 0);
  $.NSGraphicsContext.saveGraphicsState;
  $.NSGraphicsContext.setCurrentContext($.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep));
  icon.drawInRectFromRectOperationFraction($.NSMakeRect(0, 0, size, size), $.NSZeroRect, $.NSCompositingOperationCopy, 1.0);
  $.NSGraphicsContext.restoreGraphicsState;
  var png = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $.NSDictionary.dictionary);
  if (!png.writeToFileAtomically(argv[1], true)) throw new Error('write failed');
}
`

func extract(src, out string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, "osascript", "-l", "JavaScript", "-e", jxa, src, out, strconv.Itoa(Size)).Run()
}
