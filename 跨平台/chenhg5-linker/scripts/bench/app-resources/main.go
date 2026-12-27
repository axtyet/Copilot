// Command app-resources measures what a desktop proxy app costs the
// computer it runs on: the memory and CPU of all its processes (the app,
// its daemon or core, its web view) with the window closed, open on the
// home page, open on the page that lists requests while traffic flows, and
// after an hour of that. Linux, macOS and Windows. No real nodes: the
// profile's one node is a SOCKS5 server inside this program, which also
// answers every request itself. docs/benchmark.md describes the method.
//
//	app-resources run     --app EXE --cli linker --out DIR      measure
//	app-resources compare --baseline FILE --result FILE         fail when a number is >20% worse
//
// On Linux, scripts/bench/app-resources.sh gives it a virtual display.
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"time"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "run":
		err = cmdRun(os.Args[2:])
	case "compare":
		err = cmdCompare(os.Args[2:])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "app-resources:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: app-resources run|compare [flags] (see docs/benchmark.md)")
	os.Exit(2)
}

type options struct {
	app, cli, out string
	rounds        int
	settle        time.Duration // after a change, before measuring
	window        time.Duration // how long each state is measured
	every         time.Duration // between samples
	open          time.Duration // how long the window stays open under traffic (0: leave out)
	shots         bool
	work          string
}

func cmdRun(args []string) error {
	o := &options{}
	fs := flag.NewFlagSet("run", flag.ContinueOnError)
	fs.StringVar(&o.app, "app", "", "the desktop app's executable (or AppImage)")
	fs.StringVar(&o.cli, "cli", "", "the linker CLI of the same build")
	fs.StringVar(&o.out, "out", "bench-results/app-"+time.Now().UTC().Format("20060102T150405Z"), "results folder")
	fs.IntVar(&o.rounds, "rounds", 3, "rounds (each starts the app afresh)")
	fs.DurationVar(&o.settle, "settle", 30*time.Second, "wait after each change before measuring")
	fs.DurationVar(&o.window, "window", 60*time.Second, "how long each state is measured")
	fs.DurationVar(&o.every, "every", 5*time.Second, "time between memory samples")
	fs.DurationVar(&o.open, "open", time.Hour, "how long the window stays open under traffic, in the last round (0: leave out)")
	fs.BoolVar(&o.shots, "screenshots", false, "save a screenshot of every state (on macOS this asks for the Screen Recording permission)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if o.app == "" || o.cli == "" {
		return fmt.Errorf("--app and --cli are needed")
	}
	if o.rounds < 1 || o.window < o.every || o.every <= 0 {
		return fmt.Errorf("--rounds must be at least 1 and --window at least --every")
	}
	for _, p := range []*string{&o.app, &o.cli, &o.out} {
		abs, err := filepath.Abs(*p)
		if err != nil {
			return err
		}
		*p = abs
	}
	if err := os.MkdirAll(o.out, 0o755); err != nil {
		return err
	}
	work, err := os.MkdirTemp("", "linker-app-bench-")
	if err != nil {
		return err
	}
	o.work = work
	up, err := startUpstream()
	if err != nil {
		return err
	}
	defer up.close()
	r := newResults(o)
	c := r.client("linker")
	a := &linkerApp{o: o, up: up}
	c.Version = a.version()
	logf("%s on %s, %s; work folder %s", c.Version, r.Meta.OS, r.Meta.Machine, work)
	for i := 0; i < o.rounds; i++ {
		logf("round %d of %d", i+1, o.rounds)
		runRound(o, a, up, c, i)
		r.Meta.Done = i + 1
		if err := r.write(o.out); err != nil {
			return err
		}
	}
	r.Meta.Finished = time.Now().UTC().Format(time.RFC3339)
	if err := r.write(o.out); err != nil {
		return err
	}
	fmt.Println(r.markdown())
	if len(c.Errors) > 0 {
		return fmt.Errorf("%d errors (see %s; app logs in %s)", len(c.Errors), filepath.Join(o.out, "results.md"), work)
	}
	removeWork(work, 30*time.Second)
	return nil
}

// removeWork deletes the work folder. On Windows the web view's processes
// end after the app and hold files in it until then. A folder left behind
// says nothing about the app: it is no failure.
func removeWork(dir string, d time.Duration) {
	for end := time.Now().Add(d); ; time.Sleep(100 * time.Millisecond) {
		err := os.RemoveAll(dir)
		if err == nil {
			return
		}
		if time.Now().After(end) {
			logf("work folder left behind: %v", err)
			return
		}
	}
}

func logf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "%s "+format+"\n", append([]any{time.Now().Format("15:04:05")}, a...)...)
}

func platform() string { return runtime.GOOS + "/" + runtime.GOARCH }
