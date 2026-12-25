package traymenu

import (
	"testing"
	"time"
)

func TestPlanDraw(t *testing.T) {
	for _, tc := range []struct {
		name         string
		drawn, shape string
		force        bool
		since, gap   time.Duration
		want         DrawStep
	}{
		{"same shape: labels", "a", "a", false, time.Hour, time.Second, DrawLabels},
		{"same shape, clicked: still labels", "a", "a", true, 0, time.Second, DrawLabels},
		{"new shape, gap passed: rebuild", "a", "b", false, 3 * time.Second, 3 * time.Second, DrawRebuild},
		{"new shape within the gap: wait", "a", "b", false, time.Second, 3 * time.Second, DrawLabels},
		{"new shape within the gap, clicked: rebuild", "a", "b", true, time.Second, 3 * time.Second, DrawRebuild},
		{"first draw", "", "a", false, time.Hour, time.Second, DrawRebuild},
	} {
		if got := PlanDraw(tc.drawn, tc.shape, tc.force, tc.since, tc.gap); got != tc.want {
			t.Errorf("%s: %v", tc.name, got)
		}
	}
}
