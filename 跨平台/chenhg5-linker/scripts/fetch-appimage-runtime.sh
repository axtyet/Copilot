#!/bin/sh
# Downloads the AppImage runtime (a pinned type2-runtime release) for this
# machine and checks its SHA-256, so appimagetool does not fetch the moving
# "continuous" build:
#
#   APPIMAGE_RUNTIME=$(sh scripts/fetch-appimage-runtime.sh "$RUNNER_TEMP")
#
# Prints the runtime's path. The pins are the digests GitHub shows for the
# release's assets; update them only together with RELEASE.
set -eu
DIR=${1:?usage: scripts/fetch-appimage-runtime.sh <dir>}
RELEASE=20251108
case "$(uname -m)" in
x86_64) arch=x86_64; want=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d ;;
aarch64) arch=aarch64; want=00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444 ;;
*) echo "no AppImage runtime for $(uname -m)" >&2; exit 1 ;;
esac
out="$DIR/runtime-$RELEASE-$arch"
curl -fsSL --retry 3 -o "$out" "https://github.com/AppImage/type2-runtime/releases/download/$RELEASE/runtime-$arch"
got=$(sha256sum "$out" | cut -d' ' -f1)
if [ "$got" != "$want" ]; then
	rm -f "$out"
	echo "AppImage runtime $RELEASE ($arch): sha256 $got, pinned $want" >&2
	exit 1
fi
echo "$out"
