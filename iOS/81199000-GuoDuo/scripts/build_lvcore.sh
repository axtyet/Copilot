#!/bin/bash
# 重编绿果 lvguo-core iOS 静态库：按 Vendor/lvguo/LVGUO_CORE_COMMIT 取上游，打上本地补丁，产出真机 + 模拟器 .a
# 用法：scripts/build_lvcore.sh [上游 commit]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REV="${1:-$(cat "$ROOT/Vendor/lvguo/LVGUO_CORE_COMMIT")}"
SRC="${LVCORE_SRC:-${TMPDIR:-/tmp}/lvcore}"
[[ -d "$SRC/.git" ]] || git clone -q https://github.com/Amor5207/lvguo-core "$SRC"
git -C "$SRC" fetch -q origin && git -C "$SRC" checkout -q -f "$REV" && git -C "$SRC" clean -fdq core/src
for p in "$ROOT"/Vendor/lvguo/*.patch; do [[ -f "$p" ]] && git -C "$SRC" apply "$p"; done
# 产物里不留本机路径：用户目录 → /home、cargo 目录 → /cargo、核心源码 → /src（rustc 取最后匹配，具体的放后面）
SEP=$'\x1f'
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=/home${SEP}--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo${SEP}--remap-path-prefix=$(cd "$SRC" && pwd -P)=/src${SEP}--remap-path-prefix=$SRC=/src"
# ring 等依赖的 C / 汇编走 cc，也要映射；改了映射要重编它们
export CFLAGS="-ffile-prefix-map=$HOME=/home -fdebug-prefix-map=$HOME=/home"
(cd "$SRC" && for T in aarch64-apple-ios aarch64-apple-ios-sim; do cargo clean -q -p ring --release --target $T; done)
for T in aarch64-apple-ios aarch64-apple-ios-sim; do
  (cd "$SRC" && IPHONEOS_DEPLOYMENT_TARGET=18.4 CARGO_PROFILE_RELEASE_STRIP=debuginfo cargo rustc -q -p lvguo-core --release --target $T --lib --crate-type staticlib)
done
cp "$SRC/target/aarch64-apple-ios/release/liblvguo_core.a" "$ROOT/Vendor/lvguo/ios/"
cp "$SRC/target/aarch64-apple-ios-sim/release/liblvguo_core.a" "$ROOT/Vendor/lvguo/sim/"
cp "$SRC/sdk/lvguo_core.h" "$ROOT/Vendor/lvguo/"
git -C "$SRC" rev-parse HEAD > "$ROOT/Vendor/lvguo/LVGUO_CORE_COMMIT"
echo "lvguo-core $(git -C "$SRC" rev-parse --short HEAD) 已更新"
