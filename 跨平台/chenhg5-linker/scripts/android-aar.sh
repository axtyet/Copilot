#!/bin/sh
# Builds android/app/libs/linkerkit.aar from mobile/linkerkit with gomobile.
# Needs the Android SDK (ANDROID_HOME) with an NDK (ANDROID_NDK_HOME, or the
# newest one under $ANDROID_HOME/ndk) and a JDK. Runs on Linux and macOS.
#
# Like scripts/ios-framework.sh, golang.org/x/mobile is added for this build
# only: go.mod and go.sum are put back afterwards, so the desktop builds
# keep their dependency versions. Both scripts use the same MOBILE_VERSION.
set -eu

cd "$(dirname "$0")/.."
: "${ANDROID_TAGS:?set ANDROID_TAGS (make android-aar does)}"
: "${LDFLAGS:=-s -w}"
MOBILE_VERSION="${MOBILE_VERSION:-v0.0.0-20261117202452-47699113848a}"
# The aar's minimum API; the app's minSdk is at least this.
ANDROID_API="${ANDROID_API:-24}"
# arm64 for phones, amd64 for emulators; add android/arm with ANDROID_TARGETS.
ANDROID_TARGETS="${ANDROID_TARGETS:-android/arm64,android/amd64}"
OUT="${OUT:-android/app/libs/linkerkit.aar}"

: "${ANDROID_HOME:=${ANDROID_SDK_ROOT:-}}"
if [ -z "$ANDROID_HOME" ] || [ ! -d "$ANDROID_HOME/platforms" ]; then
	echo "android-aar: set ANDROID_HOME to the Android SDK (with a platform installed)" >&2
	exit 1
fi
if [ -z "${ANDROID_NDK_HOME:-}" ]; then
	ANDROID_NDK_HOME="$(ls -d "$ANDROID_HOME"/ndk/* 2>/dev/null | sort -V | tail -n 1)"
fi
if [ -z "$ANDROID_NDK_HOME" ] || [ ! -d "$ANDROID_NDK_HOME" ]; then
	echo "android-aar: no NDK; install one (sdkmanager \"ndk;27.3.13750724\") or set ANDROID_NDK_HOME" >&2
	exit 1
fi
export ANDROID_HOME ANDROID_NDK_HOME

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
rm -f "$OUT"
PATH="$work/bin:$PATH" gomobile bind \
	-target "$ANDROID_TARGETS" \
	-androidapi "$ANDROID_API" \
	-javapkg dev.linker \
	-tags "$ANDROID_TAGS" \
	-trimpath \
	-ldflags "$LDFLAGS" \
	-o "$OUT" \
	./mobile/linkerkit
echo "android-aar: $OUT"
