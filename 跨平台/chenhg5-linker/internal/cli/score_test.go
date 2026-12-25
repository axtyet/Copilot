package cli

import (
	"testing"

	"github.com/chenhg5/linker/internal/core"
)

func TestHumanScore(t *testing.T) {
	cases := []struct {
		sc   core.MemberScore
		ok   bool
		want string
	}{
		{core.MemberScore{}, false, "(not tested)"},
		{core.MemberScore{Score: 2, Samples: 1, Few: true, Down: true, DownReason: "check"}, true, "2, down: health check failed"},
		{core.MemberScore{Score: 10, SuccessRate: 0.5, LatencyMS: 80, Samples: 9, Down: true, DownReason: "failures", Failures: 3}, true, "10, down: 3 connection failures in a row"},
		{core.MemberScore{Score: 70, SuccessRate: 1, LatencyMS: 90, Samples: 2, Few: true}, true, "70 (just started, 90 ms)"},
		{core.MemberScore{Score: 68, SuccessRate: 0.83, LatencyMS: 120, Samples: 6}, true, "68 (83%, 120 ms)"},
	}
	for _, c := range cases {
		if got := humanScore(c.sc, c.ok); got != c.want {
			t.Errorf("%+v: %q, want %q", c.sc, got, c.want)
		}
	}
}
