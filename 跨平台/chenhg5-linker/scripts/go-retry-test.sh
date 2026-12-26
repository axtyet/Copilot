#!/bin/sh
# Tests scripts/go-retry.sh with a fake go. Any POSIX shell; no network.
#
#   sh scripts/go-retry-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
fails=0
export FAKE_DIR="$dir" GO="$dir/fake-go" GO_RETRY_PAUSES="0 0 0"

# The fake answers with the exit codes in $dir/plan, one per call, and
# records each call's arguments in $dir/calls.
cat >"$GO" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DIR/calls"
exit "$(sed -n "$(wc -l <"$FAKE_DIR/calls" | tr -d ' ')p" "$FAKE_DIR/plan")"
FAKE
chmod +x "$GO"

check() {
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got $2, want $3"; fails=$((fails + 1)); fi
}
plan() { : >"$dir/calls"; printf '%s\n' "$@" >"$dir/plan"; }
calls() { wc -l <"$dir/calls" | tr -d ' '; }
retry() { sh "$here/go-retry.sh" "$@" 2>"$dir/err"; }

plan 0
retry install a@v1 b@v1
check "works at once: one call" "$? $(calls) $(cat "$dir/calls")" "0 1 install a@v1 b@v1"
plan 1 1 0
retry get a@v1
check "fails twice, then works" "$? $(calls) $(grep -c 'trying again' "$dir/err")" "0 3 2"
plan 1 1 1 3 0
retry get a@v1
check "gives up after 4 tries, with go's status" "$? $(calls)" "3 4"

plan 1 0
retry modules
check "modules: retried" "$? $(calls)" "0 2"
check "modules: sing-box is in the list" "$(grep -c '^mod download .*github.com/sagernet/sing-box ' "$dir/calls")" 2
check "modules: without the cronet libraries" "$(grep -c 'cronet-go/lib/' "$dir/calls")" 0

mkdir "$dir/a bin"
retry shim "$dir/a bin"
plan 1 0
"$dir/a bin/go" mod tidy -v 2>/dev/null
check "shim: go mod tidy is retried" "$? $(calls) $(sed -n 2p "$dir/calls")" "0 2 mod tidy -v"
plan 1 0
"$dir/a bin/go" build "./x y"
check "shim: anything else runs once, as it is" "$? $(calls) $(cat "$dir/calls")" "1 1 build ./x y"

[ "$fails" = 0 ]
