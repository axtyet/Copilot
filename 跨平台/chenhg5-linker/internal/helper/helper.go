// Package helper is the Linker Helper: a small service that runs the proxy
// core with administrator rights, which enhanced mode needs to create its
// virtual network interface. The user's Linker drives it over a local transport
// (see internal/core/remote).
//
// The helper runs as root, so it trusts nothing it is sent:
//   - only the user who installed it (and root) may connect: the socket is
//     theirs alone, and each connection's peer is checked by the kernel;
//   - every config is filtered before the core sees it: no log files, the
//     cache file in the helper's own directory, the controller on loopback
//     only, and any file the config names (rule sets, certificates, keys)
//     must lie inside the owner's home folder, so the helper cannot be used
//     to read or write other files as root;
//   - the system proxy (macOS) is only ever pointed at this computer, and
//     only Linker's own setting is cleared (systemProxy).
package helper

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/killswitch"
	"github.com/chenhg5/linker/internal/lanforward"
	"github.com/chenhg5/linker/internal/power"
)

var errNotUnix = errors.New("not a Unix socket connection")

// Label names the helper's service; the preview app uses its own.
const (
	Label        = "dev.linker.helper"
	PreviewLabel = "dev.linker.helper.preview"
)

// Options configure Serve.
type Options struct {
	// Socket is the local endpoint: a Unix socket or Windows named pipe.
	Socket string
	// OwnerUID is the only Unix user (besides root) allowed to connect.
	OwnerUID int
	// OwnerSID is required by the Windows pipe transport. UID is never an
	// identity on Windows; an empty SID must not permit a connection.
	OwnerSID string
	// OwnerHome is the owner's home folder: files a config names must be in it.
	OwnerHome string
	// Dir is the helper's own folder (cache file).
	Dir string
	// Core runs the configs.
	Core core.Core
	// Managed: the Helper the app registered with SMAppService (macOS):
	// the owner may restart it (POST /restart, at most once a minute), and
	// launchd starts the build now in the app bundle.
	Managed bool
	// flush is overridden by isolated tests so they never flush the host DNS cache.
	flush func()
	// beforeConfig can disable privileged config handling during a staged
	// platform rollout. It runs before Sanitize touches any referenced path.
	beforeConfig func([]byte) error
	// requireConfigAuth is set for production Windows even while its total
	// activation gate remains closed. No missing state/identity fallback.
	requireConfigAuth bool
	authorizeConfig   func(context.Context, []byte) error
	ready             func()
	// killSwitch is the firewall that holds the kill switch's block; nil:
	// this system's (tests give a fake one).
	killSwitch killswitch.Firewall
}

// Serve runs the helper until ctx ends; it stops the core on the way out.
func Serve(ctx context.Context, o Options) error {
	if o.Socket == "" || o.Dir == "" || o.OwnerHome == "" || o.Core == nil {
		return errors.New("helper: socket, dir, owner home and core are required")
	}
	if err := os.MkdirAll(o.Dir, 0o700); err != nil {
		return err
	}
	// A kill switch armed when the last Helper ended (a crash, a restart of
	// the computer) holds again first, before the socket answers or any core runs.
	fw := o.killSwitch
	if fw == nil {
		fw = killswitch.System(o.Dir)
	}
	ks := killswitch.New(o.Dir, fw, killswitch.SelfNow())
	if err := ks.Restore(); err != nil {
		log.Printf("linker helper: kill switch: %v", err)
	}
	ln, cleanup, err := listenOwned(o)
	if err != nil {
		return err
	}
	defer cleanup()
	defer ln.Close()
	// Routing rules left by a helper that was killed (Linux; the interface
	// and its routes went with it, its policy rules did not).
	if err := cleanupRoutes(o.Dir); err != nil {
		log.Printf("linker helper: removing leftover routing rules: %v", err)
	}
	// DNS settings left pointing at the interface by a helper that did not
	// stop cleanly (a crash, a power cut) go back to what they were.
	if err := restoreDNS(o.Dir); err != nil {
		log.Printf("linker helper: pending DNS recovery: %v", err)
	}
	if err := finishNetwork(o.Dir); err != nil {
		log.Printf("linker helper: network recovery audit: %v", err)
	}
	// IP forwarding left on for the desktop gateway by a helper that did
	// not stop cleanly goes back off.
	if err := restoreForwarding(o.Dir); err != nil {
		log.Printf("linker helper: pending forwarding recovery: %v", err)
	}
	sleep := power.NewLidManager(o.Dir, power.SystemSleep{})
	if err := sleep.Restore(); err != nil {
		logSleepRecovery(err)
	}
	if warning := sleep.State().Detail; warning != "" {
		log.Printf("linker helper: %s", warning)
	}
	fc := &filtered{ks: ks, sleep: sleep, Core: o.Core, home: o.OwnerHome, dir: o.Dir, ownerUID: o.OwnerUID, flush: o.flush, beforeConfig: o.beforeConfig, requireConfigAuth: o.requireConfigAuth, authorizeConfig: o.authorizeConfig}
	serveCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	mux := http.NewServeMux()
	// The ends of the Helper's own logs, root's on the disk (linker helper
	// log, diagnostics reports).
	mux.Handle("POST /helper-logs", helperLogsHandler(o.Dir))
	if o.Managed {
		mux.Handle("POST /restart", restartHandler(&restartGate{dir: o.Dir, now: time.Now}, func() {
			log.Printf("linker helper: restarting, as the owner asked (a new build)")
			cancel()
		}))
	}
	mux.HandleFunc("POST /gateway-sleep", fc.gatewaySleep)
	if core.HelperSetsSystemProxy {
		mux.Handle("POST /system-proxy", newSystemProxy(o.Dir))
	}
	mux.HandleFunc("GET /kill-switch", fc.killSwitch)
	mux.HandleFunc("POST /kill-switch", fc.killSwitch)
	mux.Handle("/", remote.Handler(fc))
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second, ConnContext: func(ctx context.Context, c net.Conn) context.Context {
		return sleepOwnerContext(configConnContext(ctx, c), c, o.OwnerUID)
	}}
	go func() {
		<-serveCtx.Done()
		_ = srv.Close()
	}()
	log.Printf("linker helper: serving local endpoint %s", o.Socket)
	if o.ready != nil {
		o.ready()
	}
	err = srv.Serve(ln)
	if stopErr := fc.Stop(); stopErr != nil {
		log.Printf("linker helper: shutdown recovery: %v", stopErr)
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

// filtered checks every config before the core sees it.
type filtered struct {
	core.Core
	home, dir         string
	ownerUID          int
	inputs            []func() error
	sleep             *power.LidManager
	ks                *killswitch.Manager
	gatewayActive     bool
	mu                sync.Mutex
	flush             func()
	beforeConfig      func([]byte) error
	requireConfigAuth bool
	authorizeConfig   func(context.Context, []byte) error
	// prepare is a request-aware seam for future platform input authorization.
	// The current default keeps platform preparation, including Windows denial.
	prepare func(context.Context, []byte) (preparedConfig, error)
}

// SetLogSink passes the core's log lines on at /logs, when it has any.
func (f *filtered) SetLogSink(fn func(core.LogLine)) {
	if ls, ok := f.Core.(core.LogSource); ok {
		ls.SetLogSink(fn)
	}
}

// SetLogLevel passes the least wanted level on, when the core can skip
// the lines below it.
func (f *filtered) SetLogLevel(level string) {
	if lv, ok := f.Core.(core.LogLeveler); ok {
		lv.SetLogLevel(level)
	}
}

func (f *filtered) flushCache() {
	if f.flush != nil {
		f.flush()
	} else {
		flushDNS()
	}
}

func (f *filtered) Check(config []byte) error { return f.CheckContext(context.Background(), config) }
func (f *filtered) CheckContext(ctx context.Context, config []byte) error {
	ctx, release, err := leaseConfigContext(ctx, f.requireConfigAuth)
	if err != nil {
		return err
	}
	defer release()
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if f.beforeConfig != nil {
		if err := f.beforeConfig(config); err != nil {
			return err
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if f.authorizeConfig != nil {
		if err := f.authorizeConfig(ctx, config); err != nil {
			return err
		}
	}
	p, err := f.prepareRequest(ctx, config)
	if err != nil {
		return err
	}
	defer p.close()
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := f.Core.Check(p.data); err != nil {
		return err
	}
	return ctx.Err()
}

func (f *filtered) Start(config []byte) error { return f.StartContext(context.Background(), config) }
func (f *filtered) StartContext(ctx context.Context, config []byte) error {
	_, err := f.StartForwardingContext(ctx, config, false)
	return err
}

// StartForwarding implements core.ForwardingStarter.
func (f *filtered) StartForwarding(config []byte, forward bool) (string, error) {
	return f.StartForwardingContext(context.Background(), config, forward)
}

// StartForwardingContext starts config like StartContext and then, for the
// desktop gateway, turns IP forwarding on (forward, and the config has a
// TUN) or puts it back. Forwarding is the only network change this makes
// beyond DNS: one system switch, from a fixed list (lanforward.Keys),
// journaled and put back on Stop, on a failed start and when the Helper
// starts. A failure to turn it on leaves the core running and says why.
func (f *filtered) StartForwardingContext(ctx context.Context, config []byte, forward bool) (string, error) {
	var forwarding string
	err := f.start(ctx, config, func(b []byte) {
		switch {
		case !forward:
			if err := restoreForwarding(f.dir); err != nil {
				log.Printf("linker helper: forwarding recovery: %v", err)
			}
		case !hasTUN(b):
			_ = restoreForwarding(f.dir)
			forwarding = "the configuration has no TUN interface"
		default:
			if err := enableForwarding(f.dir); err != nil {
				forwarding = err.Error()
			} else {
				forwarding = core.ForwardingOn
				f.gatewayActive = true
			}
		}
	})
	return forwarding, err
}

func (f *filtered) start(ctx context.Context, config []byte, after func([]byte)) error {
	ctx, release, err := leaseConfigContext(ctx, f.requireConfigAuth)
	if err != nil {
		return err
	}
	defer release()
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if f.beforeConfig != nil {
		if err := f.beforeConfig(config); err != nil {
			return err
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if f.authorizeConfig != nil {
		if err := f.authorizeConfig(ctx, config); err != nil {
			return err
		}
	}
	p, err := f.prepareRequest(ctx, config)
	if err != nil {
		return err
	}
	defer p.close()
	b := p.data
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := f.Core.Check(b); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	f.sleepError(f.releaseGatewaySleep())
	if tunDNS(b) != "" {
		if err := beginNetwork(f.dir); err != nil {
			return err
		}
		if err := prepareDNSAt(f.dir, tunDNS(b)); err != nil {
			if !f.Core.Running() {
				_ = finishNetwork(f.dir)
			}
			return err
		}
	}
	if err := f.ks.Starting(); err != nil {
		log.Printf("linker helper: kill switch: %v", err)
	}
	if err := f.Core.Start(b); err != nil {
		if f.Core.Running() {
			f.ks.Settled()
			return err
		} // a failed validation may leave the previous core intact
		f.followTUN(nil)
		inputsErr := f.releaseInputs()
		recoveryErr := restoreDNS(f.dir)
		journalErr := finishNetwork(f.dir)
		f.flushCache()
		return errors.Join(err, inputsErr, recoveryErr, journalErr, restoreForwarding(f.dir))
	}
	// Start replaced the previous core: retain only its successor's inputs.
	if err := f.releaseInputs(); err != nil {
		log.Printf("linker helper: input cleanup: %v", err)
	}
	if p.release != nil {
		f.inputs = append(f.inputs, p.release)
		p.release = nil
	}
	if addr := tunDNS(b); addr != "" {
		if err := pointDNSAt(f.dir, addr); err != nil {
			stopErr := f.Core.Stop()
			var inputsErr error
			if !f.Core.Running() {
				inputsErr = f.releaseInputs()
			}
			f.followTUN(nil)
			restoreErr := restoreDNS(f.dir)
			f.flushCache()
			return errors.Join(err, stopErr, inputsErr, restoreErr, finishNetwork(f.dir), restoreForwarding(f.dir))
		}
	} else {
		if err := errors.Join(restoreDNS(f.dir), finishNetwork(f.dir)); err != nil {
			f.followTUN(b)
			f.flushCache()
			return err
		} // normal mode
	}
	if tunDNS(b) != "" {
		if err := activeNetwork(f.dir); err != nil {
			log.Printf("linker helper: active network audit: %v", err)
		}
	}
	f.followTUN(b)
	// Answers the system cached before (on a censored network, poisoned
	// ones) would keep apps from asking the interface: start afresh.
	f.flushCache()
	after(b)
	return nil
}

func (f *filtered) Stop() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.sleepError(f.releaseGatewaySleep())
	err := f.Core.Stop()
	if !f.Core.Running() {
		err = errors.Join(err, f.releaseInputs())
		f.followTUN(nil) // an armed kill switch holds without the TUN
	}
	err = errors.Join(err, restoreDNS(f.dir), finishNetwork(f.dir), restoreForwarding(f.dir))
	f.flushCache()
	return err
}

// Failed removals remain queued for a later Stop/reload rather than orphaned.
func (f *filtered) releaseInputs() error {
	var pending []func() error
	var result error
	for _, release := range f.inputs {
		if err := release(); err != nil {
			pending = append(pending, release)
			result = errors.Join(result, err)
		}
	}
	f.inputs = pending
	return result
}

func (f *filtered) prepareRequest(ctx context.Context, config []byte) (preparedConfig, error) {
	if err := ctx.Err(); err != nil {
		return preparedConfig{}, err
	}
	if f.prepare != nil {
		return f.prepare(ctx, config)
	}
	return prepareConfig(config, f.home, f.dir, f.ownerUID)
}

// forwardingSystem is the forwarding switch the Helper changes (tests
// replace it).
var forwardingSystem lanforward.Backend = lanforward.System{}

// enableForwarding turns IP forwarding on for the desktop gateway, on the
// fixed switches of this system (no name comes from the request).
func enableForwarding(dir string) error {
	keys, err := lanforward.Keys("", "")
	if err != nil {
		return err
	}
	return lanforward.Enable(dir, forwardingSystem, keys)
}

// restoreForwarding puts back what enableForwarding turned on.
func restoreForwarding(dir string) error { return lanforward.Restore(dir, forwardingSystem) }

// hasTUN reports whether config has a TUN inbound (enhanced mode).
func hasTUN(config []byte) bool {
	var cfg struct {
		Inbounds []struct {
			Type string `json:"type"`
		} `json:"inbounds"`
	}
	if json.Unmarshal(config, &cfg) != nil {
		return false
	}
	for _, in := range cfg.Inbounds {
		if in.Type == "tun" {
			return true
		}
	}
	return false
}

// tunDNS is where the system's DNS should point while config runs: the
// loopback DNS listener of an enhanced-mode config (core.TagDNSIn), or ""
// when the config has none.
func tunDNS(config []byte) string {
	var cfg struct {
		Inbounds []struct {
			Type   string `json:"type"`
			Tag    string `json:"tag"`
			Listen string `json:"listen"`
			Port   int    `json:"listen_port"`
		} `json:"inbounds"`
	}
	if json.Unmarshal(config, &cfg) != nil {
		return ""
	}
	hasTUN := false
	for _, in := range cfg.Inbounds {
		hasTUN = hasTUN || in.Type == "tun"
	}
	for _, in := range cfg.Inbounds {
		if !hasTUN || in.Tag != "dns-in" || in.Port != 53 {
			continue
		}
		if a, err := netip.ParseAddr(in.Listen); err == nil && a.IsLoopback() && a.Is4() {
			return a.String()
		}
	}
	return ""
}

// The wrapped core's optional interfaces, passed through.
func (f *filtered) Totals() (int64, int64, error) {
	if s, ok := f.Core.(core.Stats); ok {
		return s.Totals()
	}
	return 0, 0, errors.New("core has no stats")
}

func (f *filtered) Connections() ([]core.Connection, error) {
	if s, ok := f.Core.(core.Stats); ok {
		return s.Connections()
	}
	return nil, errors.New("core has no stats")
}

func (f *filtered) ClosedConnections(since uint64) ([]core.Connection, uint64, error) {
	if h, ok := f.Core.(core.History); ok {
		return h.ClosedConnections(since)
	}
	return nil, since, errors.New("core keeps no connection history")
}

func (f *filtered) CloseConnection(id string) error {
	if s, ok := f.Core.(core.Stats); ok {
		return s.CloseConnection(id)
	}
	return errors.New("core has no stats")
}

func (f *filtered) Fetch(ctx context.Context, outbound, url string) ([]byte, error) {
	if x, ok := f.Core.(core.Fetcher); ok {
		return x.Fetch(ctx, outbound, url)
	}
	return nil, errors.New("core cannot fetch")
}

func (f *filtered) Download(ctx context.Context, outbound, url string, max int64) (int64, time.Duration, error) {
	if x, ok := f.Core.(core.Downloader); ok {
		return x.Download(ctx, outbound, url, max)
	}
	return 0, 0, errors.New("core cannot measure downloads")
}

// Probe passes a service check on (#315: without it, every check made
// while the core ran in the Helper failed at once).
func (f *filtered) Probe(ctx context.Context, outbound string, req core.ProbeRequest) (core.ProbeResponse, error) {
	if p, ok := f.Core.(core.Prober); ok {
		return p.Probe(ctx, outbound, req)
	}
	return core.ProbeResponse{}, errors.New("core cannot check services")
}

func (f *filtered) ProbeGroup(ctx context.Context, group, dest string, dryRun bool) (core.GroupProbe, error) {
	if p, ok := f.Core.(core.GroupProber); ok {
		return p.ProbeGroup(ctx, group, dest, dryRun)
	}
	return core.GroupProbe{}, errors.New("core cannot probe groups")
}

func (f *filtered) QueryDNS(ctx context.Context, name, qtype string) (*core.DNSResponse, error) {
	if d, ok := f.Core.(core.DNSResolver); ok {
		return d.QueryDNS(ctx, name, qtype)
	}
	return nil, errors.New("core cannot answer DNS queries")
}

func (f *filtered) LookupDirect(ctx context.Context, name string) ([]netip.Addr, error) {
	if d, ok := f.Core.(core.DirectLookup); ok {
		return d.LookupDirect(ctx, name)
	}
	return nil, errors.New("core cannot look names up directly")
}

// PerfSamples: the Helper process's samples.
func (f *filtered) PerfSamples() (core.PerfSamples, error) {
	if p, ok := f.Core.(core.PerfSampler); ok {
		return p.PerfSamples()
	}
	return core.PerfSamples{}, errors.New("core records no samples")
}

// CheckPath: one timed connection from the Helper (public destinations on
// 443 only: core.ValidatePathCheck, which the core applies).
func (f *filtered) CheckPath(ctx context.Context, req core.PathCheck) (core.PathTiming, error) {
	if err := core.ValidatePathCheck(req); err != nil {
		return core.PathTiming{}, err
	}
	if p, ok := f.Core.(core.PathChecker); ok {
		return p.CheckPath(ctx, req)
	}
	return core.PathTiming{}, errors.New("core cannot check paths")
}

func (f *filtered) DNSHealth() (core.DNSHealth, error) {
	if d, ok := f.Core.(core.DNSHealthReporter); ok {
		return d.DNSHealth()
	}
	return core.DNSHealth{}, nil
}

// What remote.Handler serves when its core has it: the Helper's wrapper
// passes each on (TestFilteredPassesOptionalInterfaces).
var (
	_ core.Prober            = (*filtered)(nil)
	_ core.GroupProber       = (*filtered)(nil)
	_ core.Fetcher           = (*filtered)(nil)
	_ core.Downloader        = (*filtered)(nil)
	_ core.Stats             = (*filtered)(nil)
	_ core.History           = (*filtered)(nil)
	_ core.DNSResolver       = (*filtered)(nil)
	_ core.DirectLookup      = (*filtered)(nil)
	_ core.DNSHealthReporter = (*filtered)(nil)
	_ core.LogSource         = (*filtered)(nil)
	_ core.LogLeveler        = (*filtered)(nil)
)

// Sanitize filters config fields and validates referenced inputs. The running
// helper additionally snapshots those inputs with prepareConfig so the core
// never reopens a caller-controlled source path after validation.
func Sanitize(config []byte, home, dir string) ([]byte, error) {
	return sanitizeConfig(config, dir, func(p string) (string, error) {
		return validateInputPath(p, home)
	})
}

func sanitizeConfig(config []byte, dir string, input func(string) (string, error)) ([]byte, error) {
	var cfg map[string]any
	if err := json.Unmarshal(config, &cfg); err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	if err := validateHelperConfig(cfg); err != nil {
		return nil, err
	}
	paths := func(value any) (any, error) {
		switch v := value.(type) {
		case string:
			return input(v)
		case []any:
			out := make([]any, len(v))
			for i, item := range v {
				path, ok := item.(string)
				if !ok {
					return nil, errors.New("file path array must contain only strings")
				}
				p, err := input(path)
				if err != nil {
					return nil, err
				}
				out[i] = p
			}
			return out, nil
		default:
			return nil, errors.New("file path must be a string or an array of strings")
		}
	}

	// Logs go to the helper's standard output, never to a file.
	if l, ok := cfg["log"].(map[string]any); ok {
		delete(l, "output")
	}
	exp, _ := cfg["experimental"].(map[string]any)
	if exp == nil {
		exp = map[string]any{}
		cfg["experimental"] = exp
	}
	cf := map[string]any{"enabled": true, "path": filepath.Join(dir, "cache.db")}
	if old, ok := exp["cache_file"].(map[string]any); ok && old["store_fakeip"] == true {
		cf["store_fakeip"] = true // fake-IP mappings survive reloads
	}
	exp["cache_file"] = cf
	if api, ok := exp["clash_api"].(map[string]any); ok {
		for _, k := range []string{"external_ui", "external_ui_download_url", "external_ui_download_detour"} {
			delete(api, k)
		}
		if addr, _ := api["external_controller"].(string); addr != "" {
			host, _, err := net.SplitHostPort(addr)
			if ip := net.ParseIP(host); err != nil || ip == nil || !ip.IsLoopback() {
				return nil, fmt.Errorf("controller %q: the Linker Helper only listens on loopback", addr)
			}
		}
	}
	for k := range exp {
		if k != "cache_file" && k != "clash_api" {
			delete(exp, k) // e.g. v2ray_api: nothing Linker uses
		}
	}
	// Enhanced mode on Linux: this helper's own routing table and rule
	// priorities, so after a crash it can remove exactly what it added
	// (see cleanupRoutes) without touching other programs' rules.
	table, rule := routeRange(dir)
	ins, _ := cfg["inbounds"].([]any)
	for _, in := range ins {
		if m, ok := in.(map[string]any); ok && m["type"] == "tun" {
			m["iproute2_table_index"], m["iproute2_rule_index"] = table, rule
		}
		// A direct inbound (DNS for enhanced mode, and for LAN devices of
		// the desktop gateway) listens only on this computer or on a
		// private LAN address: never on every address or a public one.
		if m, ok := in.(map[string]any); ok && m["type"] == "direct" {
			listen, _ := m["listen"].(string)
			a, err := netip.ParseAddr(listen)
			if err != nil || a.IsUnspecified() || !lanforward.Private(a) {
				return nil, fmt.Errorf("direct inbound %q: the Linker Helper listens only on loopback or a private LAN address", listen)
			}
		}
	}
	if route, ok := cfg["route"].(map[string]any); ok {
		sets, _ := route["rule_set"].([]any)
		for _, s := range sets {
			if m, ok := s.(map[string]any); ok && m["type"] == "local" {
				if value, ok := m["path"]; ok {
					p, ok := value.(string)
					if !ok {
						return nil, errors.New("local rule-set path must be a string")
					}
					path, err := input(p)
					if err != nil {
						return nil, err
					}
					m["path"] = path
				}
			}
		}
	}
	// Any other file the config names (certificates, keys, ...): *_path keys.
	var walk func(v any) error
	walk = func(v any) error {
		switch x := v.(type) {
		case map[string]any:
			for k, val := range x {
				if k == "headers" {
					continue
				} // HTTP data, not core options.
				// process_path and process_path_regex match an app's path in
				// route rules; nothing is read from them.
				if strings.HasSuffix(k, "_path") && k != "process_path" {
					p, err := paths(val)
					if err != nil {
						return err
					}
					x[k] = p
				}
				if err := walk(val); err != nil {
					return err
				}
			}
		case []any:
			for _, e := range x {
				if err := walk(e); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if err := walk(cfg); err != nil {
		return nil, err
	}
	return json.Marshal(cfg)
}

// routeRange is the routing table and first rule priority a helper keeping
// its state in dir gives enhanced mode on Linux. They differ per helper (the
// official and preview helpers can be installed together) and stay clear of
// sing-box's defaults (table 2022, rules from 9000) used by other programs.
func routeRange(dir string) (table, rule int) {
	h := fnv.New32a()
	_, _ = h.Write([]byte(filepath.Clean(dir)))
	n := int(h.Sum32() % 200)
	return 24000 + n, 20000 + n*ruleSpan
}

// ruleSpan is how many rule priorities enhanced mode may use from its first.
const ruleSpan = 20
