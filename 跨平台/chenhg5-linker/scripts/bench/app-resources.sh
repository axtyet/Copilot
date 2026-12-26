#!/bin/sh
# What the Linux desktop app costs in memory and CPU (scripts/bench/
# app-resources, docs/benchmark.md), on a virtual display with a window
# manager and a stand-in tray, under a private D-Bus session and home:
#
#   sh scripts/bench/app-resources.sh <linker-app or AppImage> <linker CLI> [flags of `app-resources run`]
#
# Needs Go, Xvfb, openbox, wmctrl, dbus-run-session, Python 3 with GObject
# (python3-gi) and, for --screenshots, ImageMagick. APP_RESOURCES_DISPLAY
# is the display number (default 96).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
[ $# -ge 2 ] || { sed -n '2,12p' "$0" >&2; exit 2; }
for t in Xvfb openbox wmctrl dbus-run-session; do command -v $t > /dev/null || { echo "$t not found" >&2; exit 2; }; done
PY=${PYTHON_GI:-python3}
"$PY" -c 'from gi.repository import Gio' 2> /dev/null || { echo "$PY has no GObject bindings (python3-gi); set PYTHON_GI" >&2; exit 2; }
if [ -z "${APP_RESOURCES_BUS:-}" ]; then
	exec env APP_RESOURCES_BUS=1 dbus-run-session -- sh "$0" "$@"
fi
APP=$1 CLI=$2
shift 2
T=$(mktemp -d "${TMPDIR:-/tmp}/linker-app-resources.XXXXXX")
PIDS=
cleanup() {
	for p in $PIDS; do kill "$p" 2> /dev/null || true; done
	wait 2> /dev/null || true
	rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# Built before HOME changes, with the caller's Go caches.
(cd "$ROOT" && go build -o "$T/app-resources" ./scripts/bench/app-resources)
mkdir -p "$T/home" "$T/run"
chmod 700 "$T/run"
export DISPLAY=:${APP_RESOURCES_DISPLAY:-96} HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" \
	XDG_DATA_HOME="$T/home/.local/share" XDG_CACHE_HOME="$T/home/.cache" XDG_RUNTIME_DIR="$T/run" GTK_A11Y=none
unset WAYLAND_DISPLAY
# Root cannot use WebKit's sandbox the way a desktop user does.
if [ "$(id -u)" = 0 ]; then export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1; fi
# No FUSE needed for an AppImage.
export APPIMAGE_EXTRACT_AND_RUN=1
Xvfb "$DISPLAY" -screen 0 1280x960x24 > "$T/xvfb.log" 2>&1 &
PIDS="$!"
sleep 1
openbox > "$T/openbox.log" 2>&1 &
PIDS="$! $PIDS"
"$PY" "$ROOT/scripts/linux-window-smoke/tray.py" > "$T/tray.log" 2>&1 &
PIDS="$! $PIDS"
sleep 1
"$T/app-resources" run --app "$APP" --cli "$CLI" "$@"
