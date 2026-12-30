package cli

import (
	"fmt"
	"io"

	"github.com/chenhg5/linker/internal/api"
)

func humanSpeedCheck(w io.Writer, v any) {
	sc := v.(api.SpeedCheck)
	fmt.Fprintf(w, "%s: %s\n", sc.Verdict, sc.Reason)
	probe := func(name string, p *api.Probe) {
		if p == nil {
			return
		}
		fmt.Fprintf(w, "  %-9s %d ms, jitter %d ms, lost %d/%d\n", name+":", p.AvgMS, p.JitterMS, p.Lost, p.Samples)
	}
	probe("network", &sc.Direct)
	probe("through", sc.Through)
	if sc.AddedMS != nil {
		fmt.Fprintf(w, "  added:    %d ms by Linker\n", *sc.AddedMS)
	}
	if sc.Line != nil {
		probe("line", sc.Line)
		fmt.Fprintf(w, "            (%s in %s)\n", sc.Node, sc.Group)
	}
	switch {
	case sc.DNSFailed:
		fmt.Fprintln(w, "  dns:      a fresh lookup got no answer")
	case sc.DNSMS != nil:
		fmt.Fprintf(w, "  dns:      %d ms for a fresh lookup", *sc.DNSMS)
		if sc.LinkerDNSMS != nil {
			fmt.Fprintf(w, ", %d ms from Linker's DNS", *sc.LinkerDNSMS)
		}
		fmt.Fprintln(w)
	}
	if m := sc.Memory; m != nil {
		fmt.Fprintf(w, "  memory:   %d MB", m.Used>>20)
		if m.Limit > 0 {
			fmt.Fprintf(w, " of %d MB", m.Limit>>20)
		}
		fmt.Fprintf(w, ", collector %d%% of CPU", int(m.GCCPU*100+0.5))
		switch {
		case m.Saved:
			fmt.Fprintf(w, " (saved by the VPN %ds ago; not judged)", m.AgeSeconds)
		case m.Stale:
			fmt.Fprintf(w, " (%ds old; not judged)", m.AgeSeconds)
		}
		fmt.Fprintln(w)
	}
	for _, t := range sc.Targets {
		fmt.Fprintf(w, "  %-20s past %s, through %s (%s)\n", t.Host, timing(t.Direct), timing(t.Through), t.Outbound)
	}
}

func timing(t api.SpeedTiming) string {
	if t.Error != "" {
		return "failed: " + t.Error
	}
	return fmt.Sprintf("%d ms", t.TotalMS)
}

func humanSamples(w io.Writer, v any) {
	s := v.(api.DiagSamples)
	if !s.Available {
		fmt.Fprintln(w, "no samples: "+s.Reason)
		return
	}
	if s.Saved {
		fmt.Fprintln(w, "the core did not answer; these are the samples it saved last")
	}
	fmt.Fprintln(w, "time      used MB  heap MB  gc%  goroutines  conns  dns ms  up KB  down KB")
	for _, p := range s.Samples {
		dns := "-"
		if p.DNSMS != nil {
			dns = fmt.Sprint(*p.DNSMS)
		}
		mark := ""
		if p.NearLimit {
			mark = "  near the limit"
		}
		if p.Start {
			mark += "  (started)"
		}
		fmt.Fprintf(w, "%s  %7d  %7d  %3d  %10d  %5d  %6s  %5d  %7d%s\n", p.At.Local().Format("15:04:05"), p.Used>>20, p.HeapInUse>>20,
			int(p.GCCPU*100+0.5), p.Goroutines, p.Connections, dns, p.Up>>10, p.Down>>10, mark)
	}
}
