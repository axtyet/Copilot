package helper

import (
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"sync"

	"github.com/chenhg5/linker/internal/sysproxy"
)

// systemProxy sets and clears the macOS system proxy for a Linker whose
// user may not change it (POST /system-proxy, core.FeatureSystemProxy).
// The caller gives only whether it is on and Linker's own address:
//   - the address is one of this computer's and a port, so the system can
//     only be pointed at a program on this computer;
//   - the bypass list and the settings changed are the Helper's own;
//   - turning it off clears only settings that point at the address the
//     Helper set last. Any other proxy stays, also one at the address
//     Linker names: someone else may have set it.
//
// macOS keeps these settings for the whole computer, so a proxy set here
// is every account's.
type systemProxy struct {
	dir       string
	enable    func(host string, port int) error
	disableAt func(servers ...string) error
	get       func() (sysproxy.Status, error)
	local     func(netip.Addr) bool // an address of this computer
	mu        sync.Mutex
}

func newSystemProxy(dir string) *systemProxy {
	return &systemProxy{dir: dir, enable: sysproxy.Enable, disableAt: sysproxy.DisableAt, get: sysproxy.Get, local: localAddr}
}

// localAddr: a is loopback, or an address one of this computer's
// interfaces has.
func localAddr(a netip.Addr) bool {
	if a.IsLoopback() {
		return true
	}
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return false
	}
	for _, x := range addrs {
		if n, ok := x.(*net.IPNet); ok {
			if ip, ok := netip.AddrFromSlice(n.IP); ok && ip.Unmap() == a {
				return true
			}
		}
	}
	return false
}

// proxyRecord is the address the Helper set last, kept in its folder.
type proxyRecord struct {
	Server string `json:"server"` // host:port
}

func (p *systemProxy) recordPath() string { return filepath.Join(p.dir, "system-proxy.json") }

func (p *systemProxy) record() string {
	b, err := os.ReadFile(p.recordPath())
	var r proxyRecord
	if err != nil || json.Unmarshal(b, &r) != nil {
		return ""
	}
	return r.Server
}

// parseLocalServer checks an address of the request: an IP address as
// text, never a name, and a real port.
func parseLocalServer(host string, port int) (netip.Addr, error) {
	a, err := netip.ParseAddr(host)
	if err != nil || a.Zone() != "" || a.IsUnspecified() || a.IsMulticast() {
		return netip.Addr{}, errors.New("the proxy host must be an IP address of this computer")
	}
	if port < 1 || port > 65535 {
		return netip.Addr{}, errors.New("the proxy port must be from 1 to 65535")
	}
	return a.Unmap(), nil
}

var (
	errNotLocal = errors.New("the Linker Helper only points the system proxy at this computer")
	errNotOurs  = errors.New("the Linker Helper did not set this system proxy, so it leaves it on")
)

func (p *systemProxy) set(host string, port int) error {
	a, err := parseLocalServer(host, port)
	if err != nil {
		return err
	}
	if !p.local(a) {
		return errNotLocal
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	server := net.JoinHostPort(a.String(), strconv.Itoa(port))
	before := p.record()
	if err := savePrivate(p.recordPath(), proxyRecord{Server: server}); err != nil {
		return err
	}
	if err := p.enable(a.String(), port); err != nil {
		// Some services may be set already: take those back, so none is
		// left pointing at a Linker that thinks its proxy is off.
		if cerr := p.disableAt(servers(server, before)...); cerr != nil {
			return errors.Join(err, cerr) // the record stays, for the next off
		}
		return errors.Join(err, os.Remove(p.recordPath()))
	}
	return nil
}

// clear turns off what the Helper set last, whichever address that was
// (the port may have changed since). host and port are only what Linker
// takes for its own: with nothing set here, a proxy that points there is
// an error, not a success that leaves it on.
func (p *systemProxy) clear(host string, port int) error {
	a, err := parseLocalServer(host, port)
	if err != nil {
		return err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	before := p.record()
	if before == "" {
		if !p.local(a) {
			return errNotLocal
		}
		st, err := p.get()
		if err == nil && st.Enabled && st.Server == net.JoinHostPort(a.String(), strconv.Itoa(port)) {
			err = errNotOurs
		}
		return err
	}
	if err := p.disableAt(before); err != nil {
		return err
	}
	if err := os.Remove(p.recordPath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// servers is the ones that are not empty, each once.
func servers(xs ...string) []string {
	var out []string
	for _, x := range xs {
		if x != "" && (len(out) == 0 || out[0] != x) {
			out = append(out, x)
		}
	}
	return out
}

func (p *systemProxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	fail := func(code int, msg string) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(struct{ Error string }{msg})
	}
	if owner, _ := r.Context().Value(sleepOwnerKey{}).(bool); !owner {
		fail(http.StatusForbidden, "the system proxy requires the Helper owner")
		return
	}
	var q struct {
		Enabled *bool  `json:"enabled"`
		Host    string `json:"host"`
		Port    int    `json:"port"`
	}
	d := json.NewDecoder(io.LimitReader(r.Body, 1024))
	d.DisallowUnknownFields()
	if d.Decode(&q) != nil || q.Enabled == nil || d.Decode(new(any)) != io.EOF {
		fail(http.StatusBadRequest, "expected only enabled, host and port")
		return
	}
	do, verb := p.clear, "off"
	if *q.Enabled {
		do, verb = p.set, "on"
	}
	if err := do(q.Host, q.Port); err != nil {
		log.Printf("linker helper: system proxy %s: %v", verb, err)
		fail(http.StatusInternalServerError, err.Error())
		return
	}
	log.Printf("linker helper: system proxy %s, as the owner asked", verb)
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write([]byte("{}\n"))
}
