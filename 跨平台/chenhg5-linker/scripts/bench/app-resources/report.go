package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sort"
	"strings"
	"time"
)

// states are the situations measured, in the order of the table.
var states = []struct{ key, label string }{
	{"light", "Window closed, lightweight mode (no web view)"},
	{"silent", "Window closed, started silently at login"},
	{"home", "Window open on Home, idle"},
	{"requests", "Window open on Requests, traffic flowing"},
	{"open", "The same, at the end of the long run"},
	{"closed", "Window closed again, idle"},
}

// The numbers checked against the baseline, with the least change (MB,
// percent of one CPU) that counts.
func gate(key string) (floor float64, ok bool) {
	busy := strings.HasPrefix(key, "requests") || strings.HasPrefix(key, "open")
	switch {
	case key == "open_growth_mb":
		return 40, true
	case strings.HasSuffix(key, "_web_mem_mb"):
		return 0, false
	case strings.HasSuffix(key, "_mem_mb"):
		return 15, true
	case strings.HasSuffix(key, "_cpu_pct") && busy:
		return 8, true
	case strings.HasSuffix(key, "_cpu_pct"):
		return 2, true
	}
	return 0, false
}

type point struct {
	Minute float64 `json:"minute"`
	Mem    float64 `json:"mem_mb"`
	WebMem float64 `json:"web_mem_mb"`
	RSS    float64 `json:"rss_mb"`
	CPU    float64 `json:"cpu_pct"`
}

type clientResult struct {
	Version string               `json:"version"`
	Samples map[string][]float64 `json:"samples"` // one value per round
	Series  []point              `json:"open_series,omitempty"`
	Errors  []string             `json:"errors,omitempty"`
}

func (c *clientResult) add(key string, v float64) { c.Samples[key] = append(c.Samples[key], round3(v)) }

func round3(v float64) float64 { return math.Round(v*1000) / 1000 }

type meta struct {
	Started  string            `json:"started"`
	Finished string            `json:"finished,omitempty"`
	OS       string            `json:"os"`
	Machine  string            `json:"machine"`
	Memory   string            `json:"memory_is"`
	Rounds   int               `json:"rounds"`
	Done     int               `json:"rounds_done"`
	Settings map[string]string `json:"settings"`
}

type results struct {
	Meta    meta                     `json:"meta"`
	Clients map[string]*clientResult `json:"clients"`
}

func newResults(o *options) *results {
	return &results{Clients: map[string]*clientResult{}, Meta: meta{
		Started: time.Now().UTC().Format(time.RFC3339), OS: platform(),
		Machine: fmt.Sprintf("%s, %d CPUs", cpuModel(), runtime.NumCPU()), Memory: memMeaning, Rounds: o.rounds,
		Settings: map[string]string{
			"settle": o.settle.String(), "window": o.window.String(), "open": o.open.String(),
			"traffic": fmt.Sprintf("%d requests/s on new connections, a %d Mbit/s download, %d slow streams", requestsPerSecond, downloadBps*8/1_000_000, slowStreams),
		},
	}}
}

func (r *results) client(name string) *clientResult {
	if r.Clients[name] == nil {
		r.Clients[name] = &clientResult{Samples: map[string][]float64{}}
	}
	return r.Clients[name]
}

func (r *results) write(dir string) error {
	b, err := json.MarshalIndent(r, "", " ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "results.json"), append(b, '\n'), 0o644); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "results.md"), []byte(r.markdown()), 0o644)
}

func (r *results) markdown() string {
	var b strings.Builder
	fmt.Fprintf(&b, "Machine: %s, %s. %d rounds; each cell is the median, with the lowest and highest round in brackets. Memory is the %s, all of the app's processes together; CPU is 100 for one CPU in use.\n",
		r.Meta.Machine, r.Meta.OS, r.Meta.Done, memMeaningOf(r.Meta.Memory))
	names := make([]string, 0, len(r.Clients))
	for n := range r.Clients {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		c := r.Clients[n]
		fmt.Fprintf(&b, "\n%s %s\n\n| State | Memory, MB | of it the web view, MB | RSS, MB | CPU, %% |\n|---|---|---|---|---|\n", n, c.Version)
		for _, s := range states {
			if len(c.Samples[s.key+"_mem_mb"]) == 0 {
				continue
			}
			fmt.Fprintf(&b, "| %s | %s | %s | %s | %s |\n", s.label, cell(c.Samples[s.key+"_mem_mb"]), cell(c.Samples[s.key+"_web_mem_mb"]),
				cell(c.Samples[s.key+"_rss_mb"]), cell(c.Samples[s.key+"_cpu_pct"]))
		}
		if g := c.Samples["open_growth_mb"]; len(g) > 0 {
			fmt.Fprintf(&b, "\nMemory change from the first to the last minutes of the long run (%s): %+.1f MB.\n", r.Meta.Settings["open"], median(g))
		}
		if len(c.Errors) > 0 {
			fmt.Fprintf(&b, "\nErrors:\n\n- %s\n", strings.Join(c.Errors, "\n- "))
		}
	}
	return b.String()
}

func memMeaningOf(s string) string {
	if s == "" {
		return "app's own memory"
	}
	return s
}

func cell(xs []float64) string {
	if len(xs) == 0 {
		return ""
	}
	s := fmtNum(median(xs))
	if len(xs) > 1 {
		lo, hi := xs[0], xs[0]
		for _, x := range xs {
			lo, hi = min(lo, x), max(hi, x)
		}
		s += fmt.Sprintf(" (%s–%s)", fmtNum(lo), fmtNum(hi))
	}
	return s
}

func fmtNum(v float64) string {
	if math.Abs(v) >= 100 {
		return fmt.Sprintf("%.0f", v)
	}
	return fmt.Sprintf("%.1f", v)
}

func median(xs []float64) float64 {
	if len(xs) == 0 {
		return math.NaN()
	}
	s := append([]float64(nil), xs...)
	sort.Float64s(s)
	if n := len(s); n%2 == 0 {
		return (s[n/2-1] + s[n/2]) / 2
	}
	return s[len(s)/2]
}

// baselineFile holds one run per kind of machine ("linux/amd64, <CPU>, 4 CPUs").
type baselineFile struct {
	Note     string              `json:"note"`
	Machines map[string]*results `json:"machines"`
}

func kind(m meta) string { return m.OS + ", " + m.Machine }

func readJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(b, v); err != nil {
		return fmt.Errorf("%s: %v", path, err)
	}
	return nil
}

func cmdCompare(args []string) error {
	fs := flag.NewFlagSet("compare", flag.ContinueOnError)
	base := fs.String("baseline", "scripts/bench/app-resources/baseline.json", "stored baselines")
	cur := fs.String("result", "", "results.json of the run")
	tol := fs.Float64("tolerance", 0.20, "how much worse is a failure")
	update := fs.Bool("update", false, "store the result as the baseline for its kind of machine")
	if err := fs.Parse(args); err != nil {
		return err
	}
	bf := baselineFile{Note: "Results of the App resources workflow on GitHub's runners, one per kind of machine; see docs/benchmark.md. Add one with `app-resources compare --update --result results.json`."}
	if err := readJSON(*base, &bf); err != nil && !(*update && os.IsNotExist(err)) {
		return err
	}
	var r results
	if err := readJSON(*cur, &r); err != nil {
		return err
	}
	if *update {
		if bf.Machines == nil {
			bf.Machines = map[string]*results{}
		}
		c := r.Clients["linker"]
		if c == nil || len(c.Errors) > 0 {
			return fmt.Errorf("the result has no linker column, or has errors")
		}
		r.Clients = map[string]*clientResult{"linker": c}
		c.Series = nil
		bf.Machines[kind(r.Meta)] = &r
		b, err := json.MarshalIndent(bf, "", " ")
		if err != nil {
			return err
		}
		return os.WriteFile(*base, append(b, '\n'), 0o644)
	}
	out, err := compare(&bf, &r, *tol)
	fmt.Print(out)
	return err
}

// compare checks Linker's gated numbers against the baseline of the same
// kind of machine. CPU depends on the machine, memory hardly: on a kind
// with no baseline, only memory is checked, against the highest baseline
// of the same system.
func compare(bf *baselineFile, r *results, tol float64) (string, error) {
	var b strings.Builder
	now := r.Clients["linker"]
	if now == nil {
		return "", fmt.Errorf("no linker column in the result")
	}
	base, high := map[string]float64{}, map[string]float64{} // median and worst round
	if m := bf.Machines[kind(r.Meta)]; m != nil && m.Clients["linker"] != nil {
		fmt.Fprintf(&b, "Baseline: %s.\n\n", kind(r.Meta))
		for k, xs := range m.Clients["linker"].Samples {
			base[k], high[k] = median(xs), slices.Max(xs)
		}
	} else {
		for _, m := range bf.Machines {
			if m.Meta.OS != r.Meta.OS || m.Clients["linker"] == nil {
				continue
			}
			for k, xs := range m.Clients["linker"].Samples {
				if v, ok := base[k]; strings.HasSuffix(k, "_mb") && (!ok || median(xs) > v) {
					base[k] = median(xs)
				}
				high[k] = max(high[k], slices.Max(xs))
			}
		}
		if len(base) == 0 {
			fmt.Fprintf(&b, "No baseline for %s: nothing compared.\n", kind(r.Meta))
			return b.String(), errorsOf(now)
		}
		fmt.Fprintf(&b, "No baseline for this kind of machine (%s): only memory is compared, with the highest baseline for %s.\n\n", kind(r.Meta), r.Meta.OS)
	}
	b.WriteString("| Number | baseline | now | change |\n|---|---|---|---|\n")
	keys := make([]string, 0, len(states)*2+1)
	for _, s := range states {
		keys = append(keys, s.key+"_mem_mb", s.key+"_cpu_pct")
	}
	keys = append(keys, "open_growth_mb")
	var worse []string
	for _, k := range keys {
		was, ok := base[k]
		floor, gated := gate(k)
		if !ok || !gated {
			continue
		}
		if len(now.Samples[k]) == 0 {
			worse = append(worse, k+": not measured")
			continue
		}
		// Another job on the same host slows some rounds; a real change
		// shows in all of them. So the best round decides, against the
		// baseline's worst: idle CPU on the same kind of CI Mac was
		// anywhere from 10% to 29% in rounds of the same code.
		v, best, mark := median(now.Samples[k]), slices.Min(now.Samples[k]), ""
		if top := high[k]; best-top > floor && best-top > tol*math.Abs(top) {
			mark = " **worse**"
			worse = append(worse, fmt.Sprintf("%s: %s -> %s", k, fmtNum(was), fmtNum(v)))
		}
		change := fmt.Sprintf("%+.1f", v-was)
		if was > 0 && k != "open_growth_mb" {
			change += fmt.Sprintf(" (%+.0f%%)", (v-was)/was*100)
		}
		fmt.Fprintf(&b, "| %s | %s | %s | %s%s |\n", k, fmtNum(was), fmtNum(v), change, mark)
	}
	if err := errorsOf(now); err != nil {
		worse = append(worse, err.Error())
	}
	if len(worse) > 0 {
		return b.String(), fmt.Errorf("%d checks failed:\n  %s", len(worse), strings.Join(worse, "\n  "))
	}
	b.WriteString("\nWithin the baseline's tolerance.\n")
	return b.String(), nil
}

func errorsOf(c *clientResult) error {
	if len(c.Errors) == 0 {
		return nil
	}
	return fmt.Errorf("errors while measuring: %s", strings.Join(c.Errors, "; "))
}
