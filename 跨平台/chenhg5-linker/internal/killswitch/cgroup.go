package killswitch

import "strings"

// serviceCgroup finds a systemd service's cgroup v2 path in the text of
// /proc/self/cgroup ("0::/system.slice/x.service"), and its depth. Not a
// service, or cgroup v1: "".
func serviceCgroup(text string) (string, int) {
	for _, line := range strings.Split(text, "\n") {
		path, ok := strings.CutPrefix(strings.TrimSpace(line), "0::/")
		if !ok || !strings.HasSuffix(path, ".service") || strings.ContainsAny(path, "\"\\ ") {
			continue
		}
		return path, strings.Count(path, "/") + 1
	}
	return "", 0
}
