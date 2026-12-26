#!/usr/bin/env bash
# Builds the frameworks in the iOS app: the Core, which the app and its packet tunnel share, and Tailscale, which the
# tunnel's Core loads: tool/build_ios_core.sh [iphoneos|iphonesimulator]
set -euo pipefail
cd "$(dirname "$0")/.."

platform=${1:-iphoneos}
case $platform in
  iphoneos) target=aarch64-apple-ios clang_target=arm64-apple-ios16.0 ;;
  iphonesimulator) target=aarch64-apple-ios-sim clang_target=arm64-apple-ios16.0-simulator ;;
  *) echo "unknown platform: $platform" >&2; exit 64 ;;
esac

# iOS lends the Core no system roots, so the release's pinned bundle goes in; the repository's copy is empty.
bundle=concord/assets/ca-certificates.crt
if [ ! -s "$bundle" ]; then
  pin() { sed -n "s/^ *$1: *//p" .github/workflows/build.yaml | head -n 1; }
  name=$(pin CA_BUNDLE)
  cached=build/concord/$name
  mkdir -p build/concord
  [ -s "$cached" ] || curl -fsSL --retry 3 -o "$cached" "https://curl.se/ca/$name"
  if ! echo "$(pin CA_BUNDLE_SHA256)  $cached" | shasum -a 256 -c -; then
    rm -f "$cached"
    exit 1
  fi
  trap ': > "$bundle"' EXIT
  cp "$cached" "$bundle"
fi

export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$PWD/concord/target}
export IPHONEOS_DEPLOYMENT_TARGET=16.0
# The MITM certificate the user installs carries it.
export CONCORD_PRODUCT_NAME=SwiftFlClash

# No local path lands in the binary; of the prefixes that match, the last one wins.
rust_flags=()
c_flags=()
for map in "$HOME=~" "$PWD=." "$CARGO_TARGET_DIR=/target" "${CARGO_HOME:-$HOME/.cargo}=/cargo"; do
  rust_flags+=("--remap-path-prefix=$map")
  c_flags+=("-ffile-prefix-map=$map")
done
export CARGO_ENCODED_RUSTFLAGS
CARGO_ENCODED_RUSTFLAGS=$(IFS=$'\x1f'; echo "${rust_flags[*]}")
export "CFLAGS_${target//-/_}=${c_flags[*]}" "CXXFLAGS_${target//-/_}=${c_flags[*]}"

manifest=build/concord/app
python3 tool/ios_core_manifest.py "$manifest"
# From concord/, whose toolchain file and cargo configuration apply to the directory cargo runs in.
(cd concord && cargo build --release --target "$target" --manifest-path "../$manifest/Cargo.toml")

out=$PWD/build/concord/$platform
mkdir -p "$out"
compiler="xcrun --sdk $platform clang -target $clang_target"

core=$out/ConcordCore.framework
rm -rf "$core" "$core.dSYM" "$out/libconcord_ios.a"
mkdir -p "$core"
$compiler -dynamiclib -fapplication-extension -install_name @rpath/ConcordCore.framework/ConcordCore \
  -Wl,-force_load,"$CARGO_TARGET_DIR/$target/release/libconcord_ios.a" \
  -Wl,-exported_symbol,'_concord_*' -Wl,-exported_symbol,'_flc_*' -Wl,-dead_strip -Wl,-deduplicate \
  -framework Security -framework SystemConfiguration -lresolv -lc++ -o "$core/ConcordCore"
# The names of its functions, for crash reports; Xcode puts them into an archive.
xcrun dsymutil "$core/ConcordCore" -o "$core.dSYM"
xcrun strip -x "$core/ConcordCore"
sed 's/ConcordTsnet/ConcordCore/' ios/Core/ConcordTsnet-Info.plist > "$core/Info.plist"

# As concord/crates/tsnet/go/build.sh, except that Go has no c-shared mode for iOS: clang turns its archive
# into the dynamic library, in the framework iOS wants one in.
framework=$out/ConcordTsnet.framework
rm -rf "$framework" "$framework.dSYM"
mkdir -p "$framework"
# Without the system's resolvers, which the Core does not hand it, the library refuses MagicDNS on iOS alone
# and a node that starts signed in never reports itself connected.
manager=$PWD/concord/vendor/tailscale/net/dns/manager.go
patched=$out/manager.go
sed 's/!isSandboxedApple && (isNoopManager(m.os) || supportsSplitDNS)/(isNoopManager(m.os) || !isSandboxedApple \&\& supportsSplitDNS)/' \
  "$manager" > "$patched"
if cmp -s "$manager" "$patched"; then
  echo "$manager no longer has the line this build changes" >&2
  exit 1
fi
runtime=concord/crates/tsnet/go/ios_runtime.go
echo "{\"Replace\": {\"$manager\": \"$patched\", \"$PWD/$runtime\": \"$PWD/ios/Core/tsnet_runtime.go\"}}" \
  > "$out/overlay.json"
(
  cd concord/crates/tsnet/go
  want=$(sed -n 's/^toolchain //p' go.mod)
  have=$(GOTOOLCHAIN=local go env GOVERSION)
  [ "$have" = "$want" ] || { echo "the Tailscale library is built with $want, not $have" >&2; exit 1; }
  CC=$compiler CGO_ENABLED=1 GOOS=ios GOARCH=arm64 GOTOOLCHAIN=local go build -buildmode=c-archive -trimpath \
    -buildvcs=false -overlay "$out/overlay.json" -tags "$(tr '\n' ' ' < omit-tags.txt)" -ldflags "-s -w -buildid=" \
    -o "$out/tsnet.a" .
)
$compiler -dynamiclib -install_name @rpath/ConcordTsnet.framework/ConcordTsnet \
  -Wl,-force_load,"$out/tsnet.a" -Wl,-exported_symbol,'_cts_*' -Wl,-dead_strip \
  -framework CoreFoundation -framework Security -lresolv -o "$framework/ConcordTsnet"
xcrun dsymutil "$framework/ConcordTsnet" -o "$framework.dSYM"
xcrun strip -x "$framework/ConcordTsnet"
rm "$out/tsnet.a" "$out/tsnet.h" "$out/overlay.json" "$patched"
cp ios/Core/ConcordTsnet-Info.plist "$framework/Info.plist"
echo "$out"
