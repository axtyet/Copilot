package cli

import (
	"fmt"
	"io"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

// spark draws a curve in one line of block characters.
func spark(points []api.UsagePoint) string {
	const bars = "▁▂▃▄▅▆▇█"
	steps := []rune(bars)
	var hi int64
	for _, p := range points {
		hi = max(hi, p.Up+p.Down)
	}
	var b strings.Builder
	for _, p := range points {
		v := p.Up + p.Down
		switch {
		case v == 0:
			b.WriteRune(' ')
		case hi == 0:
			b.WriteRune(steps[0])
		default:
			b.WriteRune(steps[min(len(steps)-1, int(v*int64(len(steps))/(hi+1)))])
		}
	}
	return b.String()
}

func humanUsageSeries(w io.Writer, v any) {
	s := v.(api.UsageSeries)
	fmt.Fprintf(w, "by %s · %s · ↑ %s ↓ %s\n", s.By, s.Range, bytes(s.Up), bytes(s.Down))
	fmt.Fprintf(w, "  %-28s %9s  %s\n", "all", bytes(s.Up+s.Down), spark(s.Total))
	for _, it := range s.Items {
		name := it.Name
		if it.Label != "" {
			name = it.Label + " (" + it.Name + ")"
		}
		if len([]rune(name)) > 28 {
			name = string([]rune(name)[:27]) + "…"
		}
		fmt.Fprintf(w, "  %-28s %9s  %s\n", name, bytes(it.Up+it.Down), spark(it.Series))
	}
	if len(s.Items) == 0 {
		fmt.Fprintln(w, "  no traffic counted in this range yet")
	}
}

// humanAgo says how long ago, roughly: "just now", "5 min ago", "3 h ago",
// "2 days ago".
func humanAgo(d time.Duration) string {
	switch {
	case d < time.Minute:
		return "just now"
	case d < time.Hour:
		return fmt.Sprintf("%d min ago", int(d/time.Minute))
	case d < 48*time.Hour:
		return fmt.Sprintf("%d h ago", int(d/time.Hour))
	}
	return fmt.Sprintf("%d days ago", int(d/(24*time.Hour)))
}
