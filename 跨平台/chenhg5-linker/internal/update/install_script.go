package update

import (
	"strconv"
	"strings"
)

// macInstallScript is the script InstallMac starts: it waits for process
// pid to exit, moves bundle aside, copies staged in its place (putting the
// old bundle back if that fails) and writes staged+".done". With keep,
// the old bundle becomes the previous copy in previous, renamed
// MacPreviousName so macOS does not take it for an app; without, it is
// removed and so is previous, which
// no longer holds the version before this one. A failed update leaves
// previous as it was. With relaunch it then opens bundle.
func macInstallScript(bundle, staged, previous string, keep bool, pid int, relaunch bool) string {
	k := "0"
	if keep {
		k = "1"
	}
	open := ""
	if relaunch {
		open = `/usr/bin/open "$B"` + "\n"
	}
	return `#!/bin/sh
B=` + quote(bundle) + `
S=` + quote(staged) + `
P=` + quote(previous) + `
N=` + quote(stagingDir(previous)) + `
while kill -0 ` + strconv.Itoa(pid) + ` 2>/dev/null; do sleep 0.3; done
rm -rf "$B.old"
mv "$B" "$B.old" || exit 1
if /usr/bin/ditto "$S" "$B"; then
  rm -rf "$S"
  if [ ` + k + ` = 1 ] && rm -rf "$N" && mkdir -p "$N" && mv "$B.old" "$N/` + MacPreviousName + `" && rm -rf "$P" && mv "$N" "$P"; then :; else rm -rf "$B.old" "$N" "$P"; fi
  echo installed > "$S.done"
else
  rm -rf "$B"; mv "$B.old" "$B"; echo failed > "$S.done"
fi
` + open
}

func quote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }
