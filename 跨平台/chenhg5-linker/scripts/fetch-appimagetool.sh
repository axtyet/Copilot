#!/bin/sh
# Downloads appimagetool (a pinned release) for this machine and checks its
# SHA-256, for scripts/linux-package.sh:
#
#   APPIMAGETOOL=$(sh scripts/fetch-appimagetool.sh "$RUNNER_TEMP")
#
# Prints the tool's path. A file whose checksum does not match is deleted
# and the script fails, printing the checksum it got: update the pins below
# only after checking the new release.
set -eu
DIR=${1:?usage: scripts/fetch-appimagetool.sh <dir>}
VERSION=1.9.0
case "$(uname -m)" in
x86_64) arch=x86_64; want=46fdd785094c7f6e545b61afcfb0f3d98d8eab243f644b4b17698c01d06083d1 ;;
aarch64) arch=aarch64; want=04f45ea45b5aa07bb2b071aed9dbf7a5185d3953b11b47358c1311f11ea94a96 ;;
*) echo "no appimagetool for $(uname -m)" >&2; exit 1 ;;
esac
out="$DIR/appimagetool-$VERSION-$arch.AppImage"
curl -fsSL --retry 3 -o "$out" "https://github.com/AppImage/appimagetool/releases/download/$VERSION/appimagetool-$arch.AppImage"
got=$(sha256sum "$out" | cut -d' ' -f1)
if [ "$got" != "$want" ]; then
	rm -f "$out"
	echo "appimagetool $VERSION ($arch): sha256 $got, pinned $want" >&2
	exit 1
fi
chmod +x "$out"
echo "$out"
