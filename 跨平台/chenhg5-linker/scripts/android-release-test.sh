#!/usr/bin/env bash
# Tests android-release.sh: versions, codes and release notes.
set -uo pipefail
cd "$(dirname "$0")"
fails=0
is() { # is NAME WANT GOT
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$3', want '$2'"; fails=$((fails + 1)); fi
}
info() { bash android-release.sh info "$1" 2> /dev/null | tr '\n' ' '; }
is "a tag" "tag=android-v1.0.0 name=1.0.0 code=1000000 prerelease=false " "$(info android-v1.0.0)"
is "a version alone" "tag=android-v1.2.3 name=1.2.3 code=1002003 prerelease=false " "$(info 1.2.3)"
is "the largest parts" "tag=android-v2.999.999 name=2.999.999 code=2999999 prerelease=false " "$(info v2.999.999)"
is "a pre-release has its release's code" "tag=android-v1.1.0-rc.2 name=1.1.0-rc.2 code=1001000 prerelease=true " "$(info android-v1.1.0-rc.2)"
for v in 1.0 1.0.0.0 1.1000.0 1.0.1000 01.0.0 1.0.0-test 1.0.0-rc ios-v1.0.0 "1.0.0 x" '1.0.0$(id)' main ""; do
  is "refuses '$v'" "" "$(info "$v")"
done
f=$(mktemp)
trap 'rm -f "$f"' EXIT
printf '# Changelog\n\n## v1.0.0\n\ndesktop\n\n## android-v1.0.0\n\nphone\n\n- one\n\n## android-v0.9.0\n\nold\n\n## android-v0.8.0\n\n' > "$f"
is "notes: only its section" "phone - one" "$(bash android-release.sh notes android-v1.0.0 "$f" | xargs)"
is "notes: none" "" "$(bash android-release.sh notes android-v1.0.1 "$f" 2> /dev/null)"
bash android-release.sh notes android-v0.8.0 "$f" > /dev/null 2>&1; is "notes: an empty section fails" 1 $?
exit $((fails > 0))
