#!/usr/bin/env bash
# 把这台机器配置成"能本地构建 mtsk"的状态。
#
# 为什么需要这个脚本：
#   本项目用了 iOS 26 专属 API（glassEffect / scrollEdgeEffectHidden /
#   interactiveContentPopGestureRecognizer），且工程格式是 objectVersion=77
#   （Xcode 16+ 的文件夹同步特性）。#available(iOS 26.0, *) 并不能让新 API
#   在旧 SDK 上编译通过——符号不存在就是编译错误。
#   所以必须：Xcode 26+ → 需要 macOS 15.6+ → 本机 13.7.8 必须先升级系统。
#
# 流程：
#   1. 体检（系统版本、磁盘、内存、备份状态）
#   2. 升级 macOS 到 Tahoe 26.7.4（Xcode 27.2 的最低要求是 26.6）
#   3. 装 Xcode 27.2（与 CI 完全一致，SDK 一致最省心）
#   4. 校验，然后就能用 tools/local_build.sh 出包了
#
# 用法：
#   ./tools/setup_local_xcode.sh --check    # 只体检，不动系统
#   ./tools/setup_local_xcode.sh --os       # 只做系统升级（需重启）
#   ./tools/setup_local_xcode.sh --xcode   # 只装 Xcode
#   ./tools/setup_local_xcode.sh            # 只检查当前环境

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

TARGET_OS="macOS Tahoe 26.7.4"
TARGET_OS_VERSION="26.7.4"
XCODE_VERSION="27.2"

DO_CHECK=0
DO_OS=0
DO_XCODE=0
[ $# -eq 0 ] && DO_CHECK=1

for arg in "$@"; do
  case "$arg" in
    --check)  DO_CHECK=1 ;;
    --os)     DO_OS=1 ;;
    --xcode)  DO_XCODE=1 ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

info() { echo "· $*"; }
ok()   { echo "✓ $*"; }
die()  { echo "✗ $*" >&2; exit 1; }

# ── 1. 体检 ────────────────────────────────────────────────
do_check() {
  echo "══════════════════════════════════════════════"
  echo "  本地构建环境体检"
  echo "══════════════════════════════════════════════"

  local os_ver build arch
  os_ver="$(sw_vers -productVersion)"
  build="$(sw_vers -buildVersion)"
  arch="$(uname -m)"
  echo "系统      : macOS $os_ver ($build) / $arch"

  local xcode_dir sdk
  xcode_dir="$(xcode-select -p 2>/dev/null || echo '未安装')"
  echo "开发者目录: $xcode_dir"
  if [[ "$xcode_dir" == *CommandLineTools* ]]; then
    sdk="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo '无 iOS SDK')"
    echo "iOS SDK   : ${sdk}（只有 CommandLineTools，无法编译 iOS App）"
  else
    sdk="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo '未知')"
    echo "iOS SDK   : ${sdk}"
  fi

  local free avail
  free="$(df -h / | awk 'NR==2{print $4}')"
  echo "磁盘可用  : $free"
  local mem
  mem="$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f GB", $1/1024/1024/1024}')"
  echo "内存      : $mem"

  echo
  echo "需求      : Xcode 26+（iOS 26 SDK）、macOS 15.6+"
  echo "           磁盘约 62GB（Xcode 45GB + 模拟器 12GB + SPM 缓存 5GB）"

  # 判定
  local os_major="${os_ver%%.*}"
  local blocked=""
  if [[ "$os_major" =~ ^[0-9]+$ ]] && [[ "$os_major" -lt 15 ]]; then
    blocked="系统版本过低（当前 ${os_ver}，需 15.6+）"
  fi
  if [[ "$xcode_dir" == *CommandLineTools* ]]; then
    if [[ -n "$blocked" ]]; then
      blocked="${blocked}；未安装完整 Xcode"
    else
      blocked="未安装完整 Xcode"
    fi
  fi

  echo
  if [[ -z "$blocked" ]]; then
    ok "环境就绪，可以直接用 tools/local_build.sh 构建"
  else
    echo "✗ 阻塞原因：$blocked"
    echo
    echo "  解决办法（本脚本可代办）："
    echo "    ./tools/setup_local_xcode.sh --os      # 升级到 $TARGET_OS"
    echo "    ./tools/setup_local_xcode.sh --xcode  # 装 Xcode $XCODE_VERSION"
  fi
}

if [[ $DO_CHECK -eq 1 ]]; then
  do_check
  echo
fi

# ── 2. 升级 macOS ──────────────────────────────────────────
do_os() {
  echo "══════════════════════════════════════════════"
  echo "  升级 macOS → $TARGET_OS"
  echo "══════════════════════════════════════════════"

  local os_major
  os_major="$(sw_vers -productVersion | cut -d. -f1)"
  if [[ "$os_major" -ge 26 ]]; then
    ok "系统已是 macOS $(sw_vers -productVersion)，跳过"
    return 0
  fi

  echo
  echo "⚠️  接下来会升级操作系统，这是不可逆动作："
  echo "    · 安装包约 18GB，下载 + 安装需要较长时间"
  echo "    · 过程中会重启数次，请插电并关闭其他 App"
  echo "    · 建议先确认 Time Machine 备份可用"
  echo
  read -r -p "确认继续？(输入 yes 继续) " reply
  [[ "$reply" == "yes" ]] || { echo "已取消"; exit 0; }

  info "下载 $TARGET_OS 安装包…"
  softwareupdate --fetch-full-installer \
    --full-installer-version "$TARGET_OS_VERSION" \
    --verbose || die "下载失败（检查网络）"

  echo
  echo "安装包已下载。系统升级必须通过图形界面完成："
  echo "  1. 打开「软件更新」"
  echo "  2. 选择 macOS Tahoe 26.7.4 → 升级"
  echo "  3. 安装完成后重启，再运行：./tools/setup_local_xcode.sh --xcode"
  echo
  echo "（命令行无法非交互式完成系统安装，这是 macOS 的限制）"
}

# ── 3. 装 Xcode ────────────────────────────────────────────
do_xcode() {
  echo "══════════════════════════════════════════════"
  echo "  安装 Xcode $XCODE_VERSION"
  echo "══════════════════════════════════════════════"

  local os_ver
  os_ver="$(sw_vers -productVersion | cut -d. -f1)"
  if [[ "$os_ver" -lt 26 ]]; then
    die "当前 macOS $(sw_vers -productVersion)，装不了 Xcode ${XCODE_VERSION}（需 26.6+）。
     先跑 ./tools/setup_local_xcode.sh --os 升级系统。"
  fi

  if [[ -d "/Applications/Xcode_${XCODE_VERSION}.app" ]]; then
    ok "Xcode_${XCODE_VERSION}.app 已存在，跳过下载"
  else
    echo
    echo "Xcode 需要从 Apple 开发者网站下载（约 15GB 的 .xip 包），"
    echo "下载页：https://developer.apple.com/download/all/"
    echo
    echo "步骤："
    echo "  1. 打开上面的页面，登录 Apple ID"
    echo "  2. 搜 'Xcode $XCODE_VERSION'，点下载"
    echo "  3. 下载得到的 Xcode_${XCODE_VERSION}.xip 双击解压（会解到 /Applications）"
    echo
    echo "如果嫌麻烦，用命令行工具下载（需先装 xcodes）："
    echo "  安装说明：https://github.com/XcodesOrg/xcodes#installation"
    echo "  xcodes install $XCODE_VERSION"
    echo "  xcodes select $XCODE_VERSION"
    echo
    read -r -p "Xcode 装好后按回车继续（若还没装请先取消）… " reply
  fi

  local xcode_path="/Applications/Xcode_${XCODE_VERSION}.app"
  [[ -d "$xcode_path" ]] || xcode_path="/Applications/Xcode.app"
  [[ -d "$xcode_path" ]] || die "没找到 Xcode.app，请先安装"

  info "切换 xcode-select 到 $xcode_path"
  sudo xcode-select -s "$xcode_path/Contents/Developer" || die "xcode-select 失败"

  info "首次初始化组件…"
  sudo xcodebuild -runFirstLaunch || die "runFirstLaunch 失败"

  ok "Xcode 就绪：$(xcodebuild -version | head -1)"
  ok "iOS SDK: $(xcrun --sdk iphoneos --show-sdk-version)"
  echo
  echo "下一步："
  echo "  ./tools/local_build.sh          # 出 unsigned IPA"
  echo "  ./tools/local_build.sh --sim    # 模拟器编译验证"
  echo "  ./tools/local_build.sh --test   # 跑单元测试"
}

[[ $DO_OS -eq 1 ]] && { do_os; echo; }
[[ $DO_XCODE -eq 1 ]] && do_xcode

if [[ $DO_CHECK -eq 0 && $DO_OS -eq 0 && $DO_XCODE -eq 0 ]]; then
  do_check
fi
