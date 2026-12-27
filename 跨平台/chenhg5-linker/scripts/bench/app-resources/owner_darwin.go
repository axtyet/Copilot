//go:build darwin && cgo

package main

// The system's own answer to "which app is this process for", as Activity
// Monitor and the privacy prompts use it. Not in the public headers.

/*
#include <sys/types.h>
extern pid_t responsibility_get_pid_responsible_for_pid(pid_t);
*/
import "C"

// responsible is the process the system holds responsible for pid, 0 when
// it does not say. WebKit's processes have the owner of the app they work
// for: the app itself, or for one started by a program, that program's.
func responsible(pid int) int {
	return max(0, int(C.responsibility_get_pid_responsible_for_pid(C.pid_t(pid))))
}
