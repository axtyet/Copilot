#!/usr/bin/env bash
# 本地构建 mtsk（红笺）—— 不依赖 CI，直接在本地出 IPA。
#
# 前置条件：已安装 Xcode 16+（本项目用了 iOS 26 API，最低 Xcode 26；
#          工程 objectVersion=77，需 Xcode 16+）。
#          版本要求对照 docs/LOCAL_BUILD.md。
#
# 用法：
#   ./tools/local_build.sh              # 出 unsigned IPA
#   ./tools/local_build.sh --sim        # 只做模拟器编译（快，不出包）
#   ./tools/local_build.sh --device     # 连真机（需 DEVELOPMENT_TEAM 账号权限）
#   ./tools/local_build.sh --test       # 跑单元测试
#   ./tools/local_build.sh --clean      # 先清干净再构建
#
# 产物默认落在 ./build/ 下。

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_ROOT/build"
PROJECT="mtsk.xcodeproj"
SCHEME="mtsk"

MODE="ipa"
CLEAN=0

for arg in "$@"; do
  case "$arg" in
    --sim)    MODE="sim" ;;
    --device) MODE="device" ;;
    --test)   MODE="test" ;;
    --clean)  CLEAN=1 ;;
    -h|--help)
      sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "未知参数：${arg}（用 --help 看用法）" >&2; exit 2 ;;
  esac
done

cd "$REPO_ROOT"

# ── 环境自检 ────────────────────────────────────────────────
fail() { echo "✗ $*" >&2; exit 1; }

# CommandLineTools 里也有一个 xcodebuild 存根，只是不能用。
# 真正的判据是 xcode-select 指向的开发者目录里有没有完整的 Xcode。
detect_xcode() {
  local dir
  dir="$(xcode-select -p 2>/dev/null || true)"
  if [[ -n "$dir" && "$dir" != *CommandLineTools* ]] && [[ -x "$dir/usr/bin/xcodebuild" ]]; then
    echo "$dir"
    return 0
  fi
  # 兜底：找 /Applications 下已安装的 Xcode
  local candidate
  for candidate in /Applications/Xcode*.app; do
    if [[ -x "$candidate/Contents/Developer/usr/bin/xcodebuild" ]]; then
      echo "$candidate/Contents/Developer"
      return 0
    fi
  done
  return 1
}

XCODE_DEV_DIR="$(detect_xcode || true)"
if [[ -z "$XCODE_DEV_DIR" ]]; then
  fail "没有可用的完整 Xcode（当前只有 CommandLineTools）。
     本项目用了 iOS 26 专属 API 且工程格式为 Xcode 16+，必须装 Xcode 26+。
     一键配置：./tools/setup_local_xcode.sh
     详情见 docs/LOCAL_BUILD.md"
fi
export DEVELOPER_DIR="$XCODE_DEV_DIR"

XCODE_VERSION="$(xcodebuild -version 2>/dev/null | head -1 || echo '未知')"
SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo '未知')"
echo "· Xcode: $XCODE_VERSION"
echo "· iOS SDK: $SDK_VERSION"

# iOS 26 专属 API（glassEffect / scrollEdgeEffectHidden /
# interactiveContentPopGestureRecognizer）在源码里用 `#if compiler(>=6.2)` 隔离过：
# 编译器够新但 SDK 低于 26 时走材质兜底（没有系统原生玻璃），功能完整，可用于应急出包。
# 编译器也不够新（Swift < 5.9）时这些 API 仍会编译失败，所以下限是 Xcode 16。
SDK_MAJOR="${SDK_VERSION%%.*}"
if [[ "$SDK_MAJOR" =~ ^[0-9]+$ ]] && [[ "$SDK_MAJOR" -lt 18 ]]; then
  fail "iOS SDK ${SDK_VERSION} 太旧。最低需要 Xcode 16（iOS 18 SDK）才能编译本工程
     （工程格式 objectVersion=77 也是 Xcode 16+ 的要求）。
     当前 Xcode: ${XCODE_VERSION}"
fi
if [[ "$SDK_MAJOR" =~ ^[0-9]+$ ]] && [[ "$SDK_MAJOR" -lt 26 ]]; then
  echo "· ⚠ iOS SDK ${SDK_VERSION} < 26：将以材质兜底构建（无系统原生液态玻璃）。"
  echo "  需要原生玻璃请升级到 Xcode 26+（iOS 26 SDK）。"
fi

echo "· 项目: $PROJECT / scheme: $SCHEME"

# ── 预处理 ─────────────────────────────────────────────────
if [[ $CLEAN -eq 1 ]]; then
  echo "· 清理旧产物…"
  rm -rf "$BUILD_DIR"
fi
mkdir -p "$BUILD_DIR"

# 静态检查（秒级）：成员初始化参数顺序错位这类问题，
# 在 xcodebuild 之前就能发现，不用等几分钟编译。
if [[ -f tools/local_static_check.py ]]; then
  echo "· 静态检查…"
  python3 tools/local_static_check.py || fail "静态检查未通过"
fi

# SPM 依赖（首次会下载，稍慢）
echo "· 解析 SPM 依赖…"
xcodebuild -resolvePackageDependencies -project "$PROJECT" -scheme "$SCHEME" >/dev/null 2>&1 \
  || fail "SPM 依赖解析失败（检查网络，或手动跑一次 xcodebuild -resolvePackageDependencies）"

# ── 执行 ───────────────────────────────────────────────────
case "$MODE" in
  ipa)
    echo "· 开始 archive（Release, unsigned）…"
    ARCHIVE="$BUILD_DIR/mtsk.xcarchive"
    rm -rf "$ARCHIVE"
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
      -configuration Release \
      -destination 'generic/platform=iOS' \
      -archivePath "$ARCHIVE" \
      -derivedDataPath "$BUILD_DIR/DerivedData" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
      archive || fail "archive 失败"

    echo "· 打包 IPA…"
    STAGE="$BUILD_DIR/ipa"
    rm -rf "$STAGE"
    mkdir -p "$STAGE/Payload"
    cp -R "$ARCHIVE/Products/Applications/mtsk.app" "$STAGE/Payload/mtsk.app"
    ( cd "$STAGE" && zip -qry "$BUILD_DIR/mtsk-unsigned.ipa" Payload )
    rm -rf "$STAGE"

    SIZE="$(du -h "$BUILD_DIR/mtsk-unsigned.ipa" | cut -f1)"
    echo
    echo "✓ 完成：$BUILD_DIR/mtsk-unsigned.ipa（${SIZE}）"
    echo "  这是无签名包，用 Sideloadly / AltStore 自己的 Apple ID 自签后装机。"
    ;;

  sim)
    echo "· 模拟器编译验证…"
    xcodebuild build \
      -project "$PROJECT" -scheme "$SCHEME" \
      -configuration Debug \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$BUILD_DIR/DerivedData" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
      build || fail "模拟器编译失败"
    echo "✓ 模拟器编译通过（产物在 $BUILD_DIR/DerivedData）"
    ;;

  device)
    DEVICE_ID="${DEVICE_ID:-}"
    if [[ -z "$DEVICE_ID" ]]; then
      echo "可用设备："
      xcrun devicectl list devices 2>/dev/null | sed -n '1,20p' || true
      echo
      echo "用法：DEVICE_ID=<你的设备 id> $0 --device"
      exit 1
    fi
    echo "· 真机构建（设备 ${DEVICE_ID}）…"
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
      -configuration Debug \
      -destination "id=$DEVICE_ID" \
      -derivedDataPath "$BUILD_DIR/DerivedData" \
      -allowProvisioningUpdates \
      build || fail "真机构建失败"
    echo "✓ 真机构建完成"
    ;;

  test)
    echo "· 跑单元测试…"
    xcodebuild test \
      -project "$PROJECT" -scheme "$SCHEME" \
      -configuration Debug \
      -destination 'platform=iOS Simulator,name=iPhone 16' \
      -derivedDataPath "$BUILD_DIR/DerivedData" \
      -only-testing:mtskTests \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
      test || fail "单元测试失败"
    echo "✓ 单元测试通过"
    ;;
esac
