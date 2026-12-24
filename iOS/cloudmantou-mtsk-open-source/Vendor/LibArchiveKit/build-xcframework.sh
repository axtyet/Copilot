#!/bin/bash
#
# Rebuilds LibArchive.xcframework: libarchive with zlib, bzip2 and xz/LZMA
# decoding, so 7z archives (LZMA/LZMA2 is 7-Zip's default coder) decode
# through libarchive as they do in Legado on Android.
#
# zlib and bzip2 come from the iOS SDK (usr/lib/libz, libbz2). liblzma does
# NOT: /usr/lib/liblzma.5.dylib is not public API and App Store validation
# rejects an executable that imports _lzma_* from it. The pinned xz 5.4.7
# liblzma sources are therefore compiled per slice and merged into
# libarchive.a, so the app binary carries its own LZMA and needs no system one.
#
# Usage: Vendor/LibArchiveKit/build-xcframework.sh [work-dir]
#   LIBARCHIVE_TARBALL / XZ_TARBALL: use these files instead of downloading.
#   Either way the tarballs must match the pinned SHA-256.
# Needs Xcode and make; no CMake or autotools, as the release's configure
# script is used.

set -euo pipefail

LIBARCHIVE_VERSION=3.8.2
LIBARCHIVE_URL="https://github.com/libarchive/libarchive/releases/download/v${LIBARCHIVE_VERSION}/libarchive-${LIBARCHIVE_VERSION}.tar.xz"
# Matches the digest GitHub publishes for the release asset.
LIBARCHIVE_SHA256=db0dee91561cbd957689036a3a71281efefd131d35d1d98ebbc32720e4da58e2

XZ_VERSION=5.4.7
XZ_URL="https://github.com/tukaani-project/xz/releases/download/v${XZ_VERSION}/xz-${XZ_VERSION}.tar.xz"
# Whole source tree: liblzma is built from it (see header comment).
XZ_SHA256=016182c70bb5c7c9eb3465030e3a7f6baa25e17b0e8c0afe92772e6021843ce2

# Package.swift declares .iOS(.v15).
MIN_IOS=15.0

PACKAGE_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT="$PACKAGE_DIR/LibArchive.xcframework"
WORK="${1:-$(mktemp -d -t libarchive-xcframework)}"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
JOBS="$(sysctl -n hw.ncpu)"
# Deterministic archive members (no timestamps).
export ZERO_AR_DATE=1

log() { printf '==> %s\n' "$*"; }

fetch() { # url sha256 override-path dest
    local url="$1" sha="$2" override="$3" dest="$4"
    if [[ -n "$override" ]]; then
        cp "$override" "$dest"
    elif [[ ! -f "$dest" ]]; then
        log "Downloading $url"
        curl -fL --proto '=https' --retry 3 -o "$dest.part" "$url"
        mv "$dest.part" "$dest"
    fi
    local actual
    actual="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [[ "$actual" != "$sha" ]]; then
        echo "error: $dest has SHA-256 $actual, expected $sha" >&2
        exit 1
    fi
}

mkdir -p "$WORK/downloads" "$WORK/src"
fetch "$LIBARCHIVE_URL" "$LIBARCHIVE_SHA256" "${LIBARCHIVE_TARBALL:-}" \
    "$WORK/downloads/libarchive-$LIBARCHIVE_VERSION.tar.xz"
fetch "$XZ_URL" "$XZ_SHA256" "${XZ_TARBALL:-}" "$WORK/downloads/xz-$XZ_VERSION.tar.xz"

LIBARCHIVE_SRC="$WORK/src/libarchive-$LIBARCHIVE_VERSION"
XZ_SRC="$WORK/src/xz-$XZ_VERSION"
LZMA_API="$XZ_SRC/src/liblzma/api"
rm -rf "$LIBARCHIVE_SRC" "$XZ_SRC"
tar -xJf "$WORK/downloads/libarchive-$LIBARCHIVE_VERSION.tar.xz" -C "$WORK/src"
tar -xJf "$WORK/downloads/xz-$XZ_VERSION.tar.xz" -C "$WORK/src"

CLANG="$(xcrun -f clang)"
# Distinct --build and --host aliases put configure in cross-compiling mode,
# so it links its probes against the iOS SDK but never runs them.
BUILD_TRIPLE="$(uname -m)-apple-darwin$(uname -r)"

build_slice() { # name sdk clang-target configure-host
    local name="$1" sdk="$2" target="$3" host="$4"
    local sdk_path build_dir
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    build_dir="$WORK/build/$name"
    log "Building $name ($target)"
    rm -rf "$build_dir"
    mkdir -p "$build_dir"
    mkdir -p "$build_dir/xz"
    (
        cd "$build_dir/xz"
        # Only liblzma, static, without the command-line tools.
        "$XZ_SRC/configure" \
            --build="$BUILD_TRIPLE" --host="$host" \
            --disable-shared --enable-static --disable-dependency-tracking \
            --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo \
            --disable-scripts --disable-doc --disable-nls \
            --disable-symbol-versions \
            CC="$CLANG -target $target -isysroot $sdk_path" \
            CFLAGS="-O2 -DNDEBUG" \
            AR="$(xcrun -f ar)" RANLIB="$(xcrun -f ranlib)" \
            > configure.log 2>&1 || { tail -40 configure.log >&2; exit 1; }
        make -j"$JOBS" -C src/liblzma liblzma.la > make.log 2>&1 || { tail -40 make.log >&2; exit 1; }
    )
    (
        cd "$build_dir"
        # The feature set matches the libarchive this replaces, plus bzip2
        # and LZMA: no iconv (7z names are UTF-16 and decode without it),
        # no ACLs (the app reads archives, never writes them to disk),
        # crypto from CommonCrypto, and no other third-party libraries.
        "$LIBARCHIVE_SRC/configure" \
            --build="$BUILD_TRIPLE" --host="$host" \
            --disable-shared --enable-static --disable-dependency-tracking \
            --disable-bsdtar --disable-bsdcat --disable-bsdcpio --disable-bsdunzip \
            --disable-posix-regex-lib --disable-acl \
            --with-zlib --with-bz2lib --with-lzma \
            --without-iconv --without-libiconv-prefix \
            --without-lz4 --without-zstd --without-lzo2 --without-libb2 \
            --without-xml2 --without-expat \
            --without-openssl --without-mbedtls --without-nettle --without-cng \
            CC="$CLANG -target $target -isysroot $sdk_path" \
            CFLAGS="-O2 -DNDEBUG" \
            CPPFLAGS="-I$LZMA_API" \
            AR="$(xcrun -f ar)" RANLIB="$(xcrun -f ranlib)" \
            > configure.log 2>&1 || { tail -40 configure.log >&2; exit 1; }
        for define in HAVE_LZMA_H HAVE_LIBLZMA HAVE_BZLIB_H HAVE_LIBBZ2 HAVE_ZLIB_H; do
            grep -q "^#define $define 1" config.h || { echo "error: $name config.h lacks $define" >&2; exit 1; }
        done
        make -j"$JOBS" libarchive.la > make.log 2>&1 || { tail -40 make.log >&2; exit 1; }
        # Merge liblzma into the archive so consumers link no system LZMA.
        xcrun libtool -static -o libarchive-combined.a .libs/libarchive.a xz/src/liblzma/.libs/liblzma.a
        mv libarchive-combined.a .libs/libarchive.a
    )
}

build_slice ios-arm64 iphoneos "arm64-apple-ios$MIN_IOS" aarch64-apple-darwin
build_slice simulator-arm64 iphonesimulator "arm64-apple-ios$MIN_IOS-simulator" aarch64-apple-darwin
build_slice simulator-x86_64 iphonesimulator "x86_64-apple-ios$MIN_IOS-simulator" x86_64-apple-darwin

log "Assembling the xcframework"
STAGE="$WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/ios-arm64" "$STAGE/simulator" "$STAGE/Headers"
cp "$WORK/build/ios-arm64/.libs/libarchive.a" "$STAGE/ios-arm64/libarchive.a"
lipo -create \
    "$WORK/build/simulator-arm64/.libs/libarchive.a" \
    "$WORK/build/simulator-x86_64/.libs/libarchive.a" \
    -output "$STAGE/simulator/libarchive.a"
cp "$LIBARCHIVE_SRC/libarchive/archive.h" "$LIBARCHIVE_SRC/libarchive/archive_entry.h" "$STAGE/Headers/"
cat > "$STAGE/Headers/module.modulemap" <<'EOF'
module CLibArchive [system] {
  header "archive.h"
  header "archive_entry.h"
  export *
}
EOF
xcodebuild -create-xcframework \
    -library "$STAGE/ios-arm64/libarchive.a" -headers "$STAGE/Headers" \
    -library "$STAGE/simulator/libarchive.a" -headers "$STAGE/Headers" \
    -output "$STAGE/LibArchive.xcframework" > /dev/null

# Every lzma_* symbol the archive references must be defined inside it.
verify_slice() { # library sdk arch
    local library="$1" sdk="$2" arch="$3"
    local undefined defined missing
    undefined="$(nm -u -arch "$arch" "$library" 2>/dev/null | grep -E '^_lzma_' | sort -u)"
    defined="$(nm -g -arch "$arch" "$library" 2>/dev/null | awk '$2 ~ /^[TDS]$/ {print $3}' | grep -E '^_lzma_' | sort -u)"
    for required in _lzma_raw_decoder _lzma_properties_decode _lzma_stream_decoder _lzma_alone_decoder _lzma_code _lzma_end _lzma_crc32; do
        grep -qx "$required" <<< "$defined" || { echo "error: $library ($arch) does not define $required" >&2; exit 1; }
    done
    missing="$(comm -23 <(echo "$undefined") <(echo "$defined"))"
    if [[ -n "$missing" ]]; then
        echo "error: $library ($arch) references lzma symbols it does not define:" >&2
        echo "$missing" >&2
        exit 1
    fi
    log "$arch ($sdk): $(wc -l <<< "$defined" | tr -d ' ') lzma_* symbols defined in the archive"
}
FRAMEWORK="$STAGE/LibArchive.xcframework"
verify_slice "$FRAMEWORK/ios-arm64/libarchive.a" iphoneos arm64
verify_slice "$FRAMEWORK/ios-arm64_x86_64-simulator/libarchive.a" iphonesimulator arm64
verify_slice "$FRAMEWORK/ios-arm64_x86_64-simulator/libarchive.a" iphonesimulator x86_64

rm -rf "$OUTPUT"
mv "$FRAMEWORK" "$OUTPUT"
log "Wrote $OUTPUT"
