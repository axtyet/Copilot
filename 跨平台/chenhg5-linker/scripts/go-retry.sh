#!/bin/sh
# go with retries, for commands that download modules: now and then a CI
# machine loses proxy.golang.org or sum.golang.org for a moment, and go
# gives up at the first timeout. What was downloaded stays in the module
# cache, so a retry goes on from there.
#
#   sh scripts/go-retry.sh modules         # every module in go.mod, so the steps after it need no network
#   sh scripts/go-retry.sh <go arguments>  # e.g. install golang.org/x/...@v1
#   sh scripts/go-retry.sh shim <dir>      # writes <dir>/go: go, with retries for `go mod tidy`
#
# GO is the program to run (default go); GO_RETRY_PAUSES the seconds to
# wait before each retry (default "10 30 60": 4 tries).
set -u
go=${GO:-go}
pauses=${GO_RETRY_PAUSES-10 30 60}

case ${1:-} in
"")
  sed -n '7,9p' "$0" >&2
  exit 2
  ;;
shim)
  # For gomobile, which runs `go mod tidy` itself, in a module it makes:
  # with <dir> first in PATH it finds this go.
  here=$(cd "$(dirname "$0")" && pwd)
  real=$(command -v "$go") || { echo "go-retry: $go not found" >&2; exit 1; }
  cat >"$2/go" <<SHIM || exit 1
#!/bin/sh
if [ "\${1:-} \${2:-}" = "mod tidy" ]; then
  GO='$real' exec sh '$here/go-retry.sh' "\$@"
fi
exec '$real' "\$@"
SHIM
  chmod +x "$2/go"
  exit
  ;;
modules)
  # cronet-go's libraries are 1.7 GB that Linker does not link; a plain
  # `go mod download` would fetch them and double the CI caches.
  mod=$(dirname "$0")/../go.mod
  set -- mod download $(sed -n '/^require/,/^)/s/^[[:space:]]*\([^ ]*\) v[0-9].*/\1/p' "$mod" | grep -v '/cronet-go/lib/')
  [ $# -gt 2 ] || { echo "go-retry: no modules found in $mod" >&2; exit 1; }
  ;;
esac

tries=$(( $(echo $pauses | wc -w) + 1 ))
try=1
for pause in $pauses last; do
  "$go" "$@"
  status=$?
  [ "$status" -eq 0 ] && exit 0
  [ "$pause" = last ] && exit "$status"
  echo "go $1 ${2:-}: failed (try $try of $tries); trying again in ${pause}s" >&2
  sleep "$pause"
  try=$((try + 1))
done
