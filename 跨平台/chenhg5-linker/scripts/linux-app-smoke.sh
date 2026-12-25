#!/bin/sh
# Starts the installed Linux desktop app (from the .deb) on a virtual X
# display and checks that its daemon answers, then quits it. CI runs it
# after `apt install ./dist/Linker_*.deb`:
#
#   sh scripts/linux-app-smoke.sh [screenshot.png]
#
# Needs Xvfb and dbus-run-session; with xwd and ImageMagick's convert it
# also saves a screenshot of the window. Uses a temporary LINKER_HOME and
# the app's default API port (127.0.0.1:9097): run it where no other Linker
# is running.
set -eu
SHOT=${1:-}
T=$(mktemp -d "${TMPDIR:-/tmp}/linker-app-smoke.XXXXXX")
DISP=:${LINKER_SMOKE_DISPLAY:-97}
command -v linker-app > /dev/null || { echo "linker-app is not installed" >&2; exit 2; }
Xvfb "$DISP" -screen 0 1280x800x24 > "$T/xvfb.log" 2>&1 &
XVFB=$!
APP=
stop() {
	[ -n "$APP" ] && kill "$APP" 2> /dev/null
	kill "$XVFB" 2> /dev/null
	wait 2> /dev/null || true
}
trap stop EXIT
sleep 1
DISPLAY=$DISP LINKER_HOME="$T/home" GTK_A11Y=none dbus-run-session -- linker-app > "$T/app.log" 2>&1 &
APP=$!
ok=
for i in $(seq 1 30); do
	if linker --home "$T/home" --json status 2> /dev/null | grep -q '"core": "sing-box"'; then ok=1; break; fi
	sleep 1
done
if [ -z "$ok" ]; then
	echo "FAIL the app's daemon did not answer" >&2
	echo "--- app output" >&2; grep -v -E '^(r[0-9]+|lr|sp|pc|fault) +0x' "$T/app.log" >&2 || true
	echo "--- app.log" >&2; tail -n 40 "$T/home/app.log" >&2 2> /dev/null || true
	exit 1
fi
echo "PASS linker-app started and its daemon answers"
# LINKER_SMOKE_SANDBOX=1: the .deb's AppArmor profile must keep WebKit's
# sandbox on (where user namespaces are restricted, as on Ubuntu 24.04).
if [ "${LINKER_SMOKE_SANDBOX:-}" = 1 ]; then
	if grep -q "webkit sandbox off" "$T/home/app.log" 2> /dev/null; then
		echo "FAIL WebKit's sandbox was turned off: the AppArmor profile is not in effect" >&2
		exit 1
	fi
	echo "PASS WebKit's sandbox stays on"
fi
kill -0 "$APP" 2> /dev/null && echo "PASS linker-app is still running" || { echo "FAIL linker-app exited" >&2; exit 1; }
if [ -n "$SHOT" ] && command -v xwd > /dev/null && command -v convert > /dev/null; then
	sleep 2
	DISPLAY=$DISP xwd -root -silent | convert xwd:- "$SHOT" && echo "screenshot: $SHOT"
fi
