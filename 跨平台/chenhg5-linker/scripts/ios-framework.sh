#!/bin/sh
# Builds ios/Frameworks/Linkerkit.xcframework from mobile/linkerkit with
# gomobile. macOS with Xcode only.
#
# gomobile needs golang.org/x/mobile in the module, and its current
# version raises golang.org/x/{net,sys,...} for everything. So it is added
# for this build only: go.mod and go.sum are put back afterwards and the
# desktop builds keep their versions.
set -eu

cd "$(dirname "$0")/.."
: "${IOS_TAGS:?set IOS_TAGS (make ios-framework does)}"
: "${LDFLAGS:=-s -w}"
MOBILE_VERSION="${MOBILE_VERSION:-v0.0.0-20261117202452-47699113848a}"
IOS_VERSION="${IOS_VERSION:-17.0}"
OUT="${OUT:-ios/Frameworks/Linkerkit.xcframework}"

if [ "$(uname)" != Darwin ] || ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
	echo "ios-framework: needs macOS with Xcode (xcrun cannot find the iOS SDK)" >&2
	exit 1
fi

work="$(mktemp -d)"
cp go.mod go.sum "$work/"
restore() {
	cp "$work/go.mod" "$work/go.sum" .
	rm -rf "${work:?}"
}
trap restore EXIT INT TERM

GOBIN="$work/bin" sh scripts/go-retry.sh install "golang.org/x/mobile/cmd/gomobile@$MOBILE_VERSION" "golang.org/x/mobile/cmd/gobind@$MOBILE_VERSION"
sh scripts/go-retry.sh get "golang.org/x/mobile@$MOBILE_VERSION"
# gomobile lists every module and hides a failure: it then goes on with an
# empty go.mod ("missing module declaration"). Listed here first, with
# retries, the list needs no network later.
sh scripts/go-retry.sh list -m all > /dev/null
# gomobile runs `go mod tidy`, which downloads more modules: retried too.
sh scripts/go-retry.sh shim "$work/bin"
mkdir -p "$(dirname "$OUT")"
rm -rf "${OUT:?}"
PATH="$work/bin:$PATH" gomobile bind \
	-target ios,iossimulator \
	-iosversion "$IOS_VERSION" \
	-tags "$IOS_TAGS" \
	-trimpath \
	-ldflags "$LDFLAGS" \
	-o "$OUT" \
	./mobile/linkerkit
echo "ios-framework: $OUT"
