#!/usr/bin/env bash
# android-release.sh: what .github/workflows/release-android.yml needs to
# know about a release of the Android app (docs/versioning.md).
#
#   android-release.sh info android-v1.2.3         tag, name, code, prerelease
#   android-release.sh notes android-v1.2.3 [FILE] its section of CHANGELOG.md
#   android-release.sh check android-v1.2.3 DIR    checks DIR's three APKs
#
# info takes the version with or without "android-v" and prints key=value
# lines. The code is MAJOR*1000000 + MINOR*1000 + PATCH, a pre-release's as
# its final release's. check needs the Android build tools (ANDROID_HOME).
set -euo pipefail

usage() { sed -n '5,7s/^# *//p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
cmd=$1
name=${2#android-}
name=${name#v}
if ! [[ $name =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})(-(beta|rc)\.[1-9][0-9]*)?$ ]]; then
  echo "$2 is not android-vX.Y.Z (Y and Z below 1000), or that with -beta.N or -rc.N" >&2
  exit 1
fi
tag=android-v$name
code=$((BASH_REMATCH[1] * 1000000 + BASH_REMATCH[2] * 1000 + BASH_REMATCH[3]))
pre=false
[ -z "${BASH_REMATCH[4]}" ] || pre=true

# The certificate of the release key since the first APK. Android installs
# an update only when it is signed with the same key.
CERT=09ac2ddfe0bb51ad5e7d9ae311cf446b28c3604d36232309d35c9ede0f436ae5
APP_ID=dev.linker.android

case $cmd in
info)
  printf 'tag=%s\nname=%s\ncode=%s\nprerelease=%s\n' "$tag" "$name" "$code" "$pre"
  ;;
notes)
  notes=$(awk -v v="## $tag" '
    $0 == v { on = 1; next }
    on && /^## / { exit }
    on { print }
  ' "${3:-CHANGELOG.md}")
  if ! grep -q '[^[:space:]]' <<< "$notes"; then
    echo "${3:-CHANGELOG.md} has no section \"## $tag\"" >&2
    exit 1
  fi
  printf '%s\n' "$notes"
  ;;
check)
  [ $# -eq 3 ] || usage
  dir=$3
  tools=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)
  bad=0 ok=true
  fail() { echo "$1" >&2; bad=1 ok=false; }
  for abi in arm64-v8a x86_64 universal; do
    f="$dir/Linker_v${name}_android_$abi.apk"
    ok=true
    if ! [ -s "$f" ]; then fail "$f: missing"; continue; fi
    if ! certs=$("$tools/apksigner" verify --min-sdk-version 26 --print-certs "$f" 2>&1); then
      fail "$f: the signature does not verify: $certs"
      continue
    fi
    # Exactly the release key: its digest, and no second signer.
    got=$(sed -n 's/.*certificate SHA-256 digest: //p' <<< "$certs" | sort -u)
    [ "$got" = "$CERT" ] || fail "$f: signed by ${got:-nobody}, not by the release key $CERT: phones would refuse the update"
    info=$("$tools/aapt2" dump badging "$f")
    first=$(head -n 1 <<< "$info")
    for want in "name='$APP_ID'" "versionCode='$code'" "versionName='$name'"; do
      [[ $first == *" $want"* ]] || fail "$f: not $want: $first"
    done
    case $abi in universal) abis="'arm64-v8a' 'x86_64'" ;; *) abis="'$abi'" ;; esac
    native=$(sed -n 's/^native-code: //p' <<< "$info")
    [ "$native" = "$abis" ] || fail "$f: native code for $native, not $abis"
    if grep -q '^application-debuggable' <<< "$info"; then fail "$f: a debug build"; fi
    if $ok; then echo "$f: $APP_ID $name ($code), $native, signed with the release key"; fi
  done
  exit $bad
  ;;
*) usage ;;
esac
