//go:build !darwin

package netaudit

import (
	"context"
	"runtime"
	"time"
)

// Supported says whether Collect inspects this system.
const Supported = false

func SnapshotNow(context.Context) Snapshot {
	return Snapshot{At: time.Now().UTC(), Interfaces: []Interface{}, Routes: []Route{}, Resolvers: []Resolver{}, Errors: []string{"system network audit is currently implemented only on macOS"}}
}
func Collect(ctx context.Context, targets []string) Report {
	return Report{Platform: runtime.GOOS, Snapshot: SnapshotNow(ctx), Findings: []Finding{}, Limitations: []string{"system network audit is currently implemented only on macOS"}}
}
