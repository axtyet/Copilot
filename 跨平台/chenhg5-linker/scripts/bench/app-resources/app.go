package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/client"
)

// The app's addresses: not Linker's own (9097, 9098, 7890), so a Linker in
// use on the machine is left alone.
const (
	apiAddr   = "127.0.0.1:19397"
	mixedAddr = "127.0.0.1:19390"
)

// linkerApp drives the Linker desktop app: its own home folder, its API.
type linkerApp struct {
	o    *options
	up   *upstream
	home string
	cmd  *exec.Cmd
	done chan struct{}
}

func (a *linkerApp) version() string {
	out, _ := exec.Command(a.o.cli, "--version").Output()
	var v struct {
		Version string `json:"version"`
	}
	if json.Unmarshal(out, &v) == nil && v.Version != "" {
		return v.Version
	}
	return strings.TrimSpace(string(out))
}

func (a *linkerApp) env() []string {
	return append(os.Environ(), "LINKER_HOME="+a.home, "LINKER_API_ADDR="+apiAddr)
}

func (a *linkerApp) run(args ...string) error {
	cmd := exec.Command(a.o.cli, append([]string{"--home", a.home, "--json"}, args...)...)
	cmd.Env = a.env()
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("linker %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(out.String()))
	}
	return nil
}

// prepare makes a fresh home with the benchmark's profile and the core
// running when the daemon stopped, so the app resumes it when it opens.
func (a *linkerApp) prepare(name string) error {
	a.home = filepath.Join(a.o.work, "home-"+name)
	if err := os.MkdirAll(a.home, 0o700); err != nil {
		return err
	}
	logFile, err := os.Create(filepath.Join(a.o.work, "daemon-"+name+".log"))
	if err != nil {
		return err
	}
	defer logFile.Close()
	d := exec.Command(a.o.cli, "--home", a.home, "daemon", "run", "--addr", apiAddr, "--no-updates")
	d.Env, d.Stdout, d.Stderr = a.env(), logFile, logFile
	if err := d.Start(); err != nil {
		return err
	}
	gone := make(chan struct{})
	go func() { _ = d.Wait(); close(gone) }()
	defer func() {
		interrupt(d.Process)
		select {
		case <-gone:
		case <-time.After(15 * time.Second):
			_ = d.Process.Kill()
			<-gone
		}
	}()
	if err := a.waitCore(false, gone); err != nil {
		if b, _ := os.ReadFile(logFile.Name()); len(b) > 0 {
			err = fmt.Errorf("%w: %s", err, strings.TrimSpace(string(b[max(0, len(b)-500):])))
		}
		return err
	}
	yml := filepath.Join(a.o.work, "profile.yaml")
	if err := os.WriteFile(yml, []byte(profileYAML(a.up.port())), 0o600); err != nil {
		return err
	}
	for _, args := range [][]string{
		{"settings", "set", "--listen", mixedAddr, "--no-ipv6", "--no-update-reminders",
			"--test-url", "http://speed.bench.test/generate_204"}, // plain HTTP: our own server answers it
		{"profile", "import-clash", "--file", yml},
		{"core", "start"},
	} {
		if err := a.run(args...); err != nil {
			return err
		}
	}
	return a.waitCore(true, gone)
}

func (a *linkerApp) api(method, path string, in, out any) error {
	c, err := client.New(a.home)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return c.Do(ctx, method, path, in, out)
}

// waitCore waits until the daemon answers and, with running, its core runs.
func (a *linkerApp) waitCore(running bool, gone <-chan struct{}) error {
	end := time.Now().Add(60 * time.Second)
	for {
		var st api.Status
		err := a.api(http.MethodGet, "/v1/status", nil, &st)
		if err == nil && (st.Running || !running) {
			return nil
		}
		if time.Now().After(end) {
			return fmt.Errorf("not ready after 60 s (core running: %v): %v", st.Running, err)
		}
		select {
		case <-gone:
			return fmt.Errorf("it exited while starting")
		case <-time.After(200 * time.Millisecond):
		}
	}
}

// start opens the app silently, as at login (no window shows), and waits
// for its core. lightweight sets "free the window when closed", which with
// a silent start builds no window at all.
func (a *linkerApp) start(name string, lightweight bool) error {
	if err := a.prepare(name); err != nil {
		return fmt.Errorf("prepare: %w", err)
	}
	_ = os.Remove(filepath.Join(a.home, "daemon.json"))
	if lightweight {
		if err := setState(a.home, "lightweight_window", true); err != nil {
			return err
		}
	}
	logFile, err := os.Create(filepath.Join(a.o.work, "app-"+name+".log"))
	if err != nil {
		return err
	}
	defer logFile.Close()
	a.cmd = exec.Command(a.o.app, "--hidden")
	a.cmd.Env, a.cmd.Stdout, a.cmd.Stderr = a.env(), logFile, logFile
	if err := a.cmd.Start(); err != nil {
		return err
	}
	a.done = make(chan struct{})
	go func(c *exec.Cmd, done chan struct{}) { _ = c.Wait(); close(done) }(a.cmd, a.done)
	if err := a.waitCore(true, a.done); err != nil {
		if dead := a.alive(); dead != nil {
			return dead
		}
		return err
	}
	return nil
}

// setState sets one app preference in the home's state.json; the daemon
// refuses app preferences while no app runs.
func setState(home, key string, v any) error {
	path := filepath.Join(home, "state.json")
	st := map[string]any{}
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &st)
	} else if os.IsNotExist(err) {
		err = nil
	}
	if err != nil {
		return err
	}
	st[key] = v
	if b, err = json.Marshal(st); err != nil {
		return err
	}
	return os.WriteFile(path, b, 0o600)
}

func (a *linkerApp) pid() int { return a.cmd.Process.Pid }

func (a *linkerApp) alive() error {
	select {
	case <-a.done:
		return fmt.Errorf("the app exited: %v", a.cmd.ProcessState)
	default:
		return nil
	}
}

// show opens the window on a page, as a linker:// link does.
func (a *linkerApp) show(page string) error {
	return a.api(http.MethodPost, "/v1/app/show", api.AppShowRequest{Args: []string{linkScheme(a.o.app) + "://open?page=" + page}}, nil)
}

// linkScheme is the scheme the app at this path answers to: the preview
// build has its own.
func linkScheme(app string) string {
	if strings.Contains(strings.ToLower(app), "preview") {
		return "linker-preview"
	}
	return "linker"
}

func (a *linkerApp) stop(m *meter) {
	if a.cmd == nil {
		return
	}
	m.endAll(a.cmd.Process)
	select {
	case <-a.done:
	case <-time.After(20 * time.Second):
		m.killAll()
		<-a.done
	}
	// What was started may be an AppImage's runtime, which ends before the
	// app inside; until that is gone too it holds the API's port.
	m.waitGone(20 * time.Second)
	waitFree(20*time.Second, apiAddr, mixedAddr)
	a.cmd = nil
}

// profileYAML is the profile in Clash form: one SOCKS5 node, this
// program's own server, and ten rules that match none of the traffic
// before the last.
func profileYAML(port int) string {
	return fmt.Sprintf(`mixed-port: 19390
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: warning
ipv6: false
proxies:
  - {name: bench-node, type: socks5, server: 127.0.0.1, port: %d}
proxy-groups:
  - {name: Proxy, type: select, proxies: [bench-node, DIRECT]}
rules:
  - DOMAIN-SUFFIX,example.invalid,DIRECT
  - DOMAIN,ads.example.invalid,REJECT
  - DOMAIN-KEYWORD,trackerzz,REJECT
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - IP-CIDR,198.51.100.0/24,Proxy,no-resolve
  - DOMAIN-SUFFIX,lan,DIRECT
  - DOMAIN-SUFFIX,local,DIRECT
  - DOMAIN-SUFFIX,corp.invalid,DIRECT
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  - MATCH,Proxy
`, port)
}
