package linkerkit

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"runtime/metrics"
	"runtime/pprof"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core/singbox"
	"github.com/chenhg5/linker/internal/profile"
)

// TestTunnelMemory measures the phone tunnel's memory and CPU with a
// realistic profile: 100 Shadowsocks lines (a subscription), an Auto
// url-test group over them, the default China rules with their geosite
// and geoip rule sets. It is not part of make test: it needs the rule
// set files, and its numbers are for a person to read.
//
//	LINKER_MEMBENCH=<dir with geosite-cn.srs, geoip-cn.srs> \
//	  go test -tags "$TAGS" -run TestTunnelMemory -v ./mobile/linkerkit
//
// With LINKER_MEMBENCH_TUN=1 the tunnel keeps its TUN inbound (stack
// LINKER_MEMBENCH_STACK, default mixed as on phones; MTU
// LINKER_MEMBENCH_MTU, default 4064 as sing-box sets in a Network
// Extension), and apps look names up through it and connect to the fake
// IPs, as on a phone. Run it as root in a namespace of its own:
//
//	go test -c -tags "$TAGS" -o /tmp/lk.test ./mobile/linkerkit
//	unshare -n sh -c 'ip link set lo up; LINKER_MEMBENCH=... LINKER_MEMBENCH_TUN=1 \
//	  /tmp/lk.test -test.run TestTunnelMemory -test.v'
//
// Optional: LINKER_MEMBENCH_GC (GC percent, default 50 as on iOS),
// LINKER_MEMBENCH_PROFILE (a directory for heap profiles),
// LINKER_MEMBENCH_TARGET (the target's address, default the first
// non-loopback IPv4: not one a DIRECT rule takes).
//
// The tunnel runs in this process with the iOS memory limit; the 100
// servers, the target and the clients run in a second process, so only
// the tunnel's memory is counted.
func TestTunnelMemory(t *testing.T) {
	rs := os.Getenv("LINKER_MEMBENCH")
	if rs == "" || os.Getenv("LINKER_MEMBENCH_ROLE") != "" {
		t.Skip("set LINKER_MEMBENCH to a directory with the rule set files")
	}
	gc := 50
	if v := os.Getenv("LINKER_MEMBENCH_GC"); v != "" {
		gc, _ = strconv.Atoi(v)
	}
	debug.SetMemoryLimit(MemoryLimit)
	old := debug.SetGCPercent(gc)
	defer debug.SetGCPercent(old)
	defer debug.SetMemoryLimit(-1)

	up := startUpstream(t)
	mixed := freePort(t)
	cfg := benchConfig(t, rs, up, mixed)
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, ConfigFile), cfg, 0o600); err != nil {
		t.Fatal(err)
	}
	base := readMem()
	tun, err := startTunnel(dir, singbox.New())
	if err != nil {
		t.Fatal(err)
	}
	defer tun.Close()
	time.Sleep(3 * time.Second) // the Auto group's first tests of all 100 lines
	report(t, "before the tunnel", base)
	report(t, "after start", readMem())
	heapProfile(t, "start")

	up.do(t, fmt.Sprintf("open?n=200&port=%d", mixed))
	time.Sleep(time.Second)
	report(t, "200 open connections", readMem())
	heapProfile(t, "open200")

	for _, b := range []struct{ n, mb int }{{50, 4}, {8, 64}} {
		var peak atomic.Uint64
		stop := make(chan struct{})
		go func() {
			for {
				select {
				case <-stop:
					return
				case <-time.After(20 * time.Millisecond):
					if u := usedNow(); u > peak.Load() {
						peak.Store(u)
					}
				}
			}
		}()
		cpu0, gcs0 := cpuTime(), gcCount()
		start := time.Now()
		out := up.do(t, fmt.Sprintf("burst?n=%d&mb=%d&port=%d", b.n, b.mb, mixed))
		took := time.Since(start)
		close(stop)
		cpu, gcs := cpuTime()-cpu0, gcCount()-gcs0
		total := float64(b.n * b.mb)
		t.Logf("burst %d x %d MB (with 200 open): %.0f MB/s, CPU %.2f s (%.2f ms per MB), %d GCs, peak used %.1f MiB; %s",
			b.n, b.mb, total/took.Seconds(), cpu.Seconds(), cpu.Seconds()*1000/total, gcs, mib(peak.Load()), out)
		report(t, fmt.Sprintf("after burst %dx%d", b.n, b.mb), readMem())
	}
	up.do(t, "close")
	time.Sleep(2 * time.Second)
	report(t, "connections closed", readMem())
}

// TestMemUpstream is the second process of TestTunnelMemory.
func TestMemUpstream(t *testing.T) {
	if os.Getenv("LINKER_MEMBENCH_ROLE") != "upstream" {
		t.Skip("run by TestTunnelMemory")
	}
	runUpstream(t)
}

type memStat struct {
	heap, used, stacks uint64
	goroutines         int
}

var memSamples = []metrics.Sample{
	{Name: "/memory/classes/heap/objects:bytes"},
	{Name: "/memory/classes/total:bytes"},
	{Name: "/memory/classes/heap/released:bytes"},
	{Name: "/memory/classes/heap/stacks:bytes"},
	{Name: "/gc/cycles/total:gc-cycles"},
}

// readMem is the live memory after a collection.
func readMem() memStat {
	runtime.GC()
	s := append([]metrics.Sample(nil), memSamples...)
	metrics.Read(s)
	return memStat{heap: s[0].Value.Uint64(), used: s[1].Value.Uint64() - s[2].Value.Uint64(), stacks: s[3].Value.Uint64(), goroutines: runtime.NumGoroutine()}
}

// usedNow is the memory the soft limit counts, without a collection.
func usedNow() uint64 {
	s := append([]metrics.Sample(nil), memSamples[1:3]...)
	metrics.Read(s)
	return s[0].Value.Uint64() - s[1].Value.Uint64()
}

func gcCount() uint64 {
	s := []metrics.Sample{memSamples[4]}
	metrics.Read(s)
	return s[0].Value.Uint64()
}

func cpuTime() time.Duration {
	var ru syscall.Rusage
	_ = syscall.Getrusage(syscall.RUSAGE_SELF, &ru)
	return time.Duration(ru.Utime.Nano() + ru.Stime.Nano())
}

func mib(b uint64) float64 { return float64(b) / (1 << 20) }

func report(t *testing.T, what string, m memStat) {
	t.Logf("%-22s heap %5.1f MiB, used %5.1f MiB, stacks %4.1f MiB, %d goroutines", what+":", mib(m.heap), mib(m.used), mib(m.stacks), m.goroutines)
}

func heapProfile(t *testing.T, name string) {
	d := os.Getenv("LINKER_MEMBENCH_PROFILE")
	if d == "" {
		return
	}
	runtime.GC()
	f, err := os.Create(filepath.Join(d, name+".heap"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	_ = pprof.Lookup("heap").WriteTo(f, 0)
}

// benchConfig is the phone config of the bench profile, its TUN inbound
// swapped for a mixed port (a test cannot open a utun).
func benchConfig(t *testing.T, rs string, up *upstream, mixed int) []byte {
	var y strings.Builder
	fmt.Fprintf(&y, "mode: rule\ntest_url: http://%s/\ndns: {remote: [https://1.1.1.1/dns-query], direct: [system]}\nproxies:\n", up.Target)
	var names []string
	for i, p := range up.Ports {
		n := fmt.Sprintf("HK %03d", i)
		names = append(names, strconv.Quote(n))
		fmt.Fprintf(&y, "  - {name: %q, type: shadowsocks, server: 127.0.0.1, port: %d, method: aes-128-gcm, password: bench-%d}\n", n, p, i)
	}
	fmt.Fprintf(&y, "groups:\n  - {name: Proxy, type: select, proxies: [Auto, %s]}\n  - {name: Auto, type: url-test, proxies: [%s]}\n", strings.Join(names, ", "), strings.Join(names, ", "))
	y.WriteString("rules:\n")
	for _, r := range profile.Default().Rules {
		fmt.Fprintf(&y, "  - %s\n", r)
	}
	p, err := profile.Parse([]byte(y.String()))
	if err != nil {
		t.Fatal(err)
	}
	r, err := p.Resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	files := map[string]compile.LocalRuleSet{}
	for _, tag := range []string{"geosite-cn", "geoip-cn"} {
		files[profile.GeoRuleSetName(tag)] = compile.LocalRuleSet{Path: filepath.Join(rs, tag+".srs"), Format: "binary"}
	}
	opt := compile.Options{Platform: compile.PlatformIOS, RuleSetFiles: files}
	if _, err := os.Stat("/proc/sys/net/ipv6"); benchTUN() && err != nil {
		opt.TUNIPv4Only = true // a kernel without IPv6
	}
	res, err := compile.SingBox(r, opt)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if err := json.Unmarshal(res.JSON(), &m); err != nil {
		t.Fatal(err)
	}
	if b, _ := json.Marshal(m["route"].(map[string]any)["rule_set"]); !strings.Contains(string(b), "geosite-cn.srs") {
		t.Fatalf("rule sets not from the files: %s", b)
	}
	if benchTUN() {
		in := m["inbounds"].([]any)[0].(map[string]any)
		in["stack"] = envOr("LINKER_MEMBENCH_STACK", "mixed")
		in["mtu"], _ = strconv.Atoi(envOr("LINKER_MEMBENCH_MTU", "4064"))
		t.Logf("TUN: stack %v, MTU %v", in["stack"], in["mtu"])
	} else {
		m["inbounds"] = []any{map[string]any{"type": "mixed", "tag": "tun-in", "listen": "127.0.0.1", "listen_port": mixed}}
	}
	b, _ := json.Marshal(m)
	return b
}

// upstream is the second process: Shadowsocks servers, the target and
// the clients.
type upstream struct {
	Ports   []int  `json:"ports"`
	Target  string `json:"target"`
	Control string `json:"control"`
}

func startUpstream(t *testing.T) *upstream {
	cmd := exec.Command(os.Args[0], "-test.run=^TestMemUpstream$", "-test.v")
	cmd.Env = append(os.Environ(), "LINKER_MEMBENCH_ROLE=upstream")
	cmd.Stderr = os.Stderr
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
	sc := bufio.NewScanner(out)
	for sc.Scan() {
		if line, ok := strings.CutPrefix(sc.Text(), "UPSTREAM "); ok {
			var u upstream
			if err := json.Unmarshal([]byte(line), &u); err != nil {
				t.Fatal(err)
			}
			go func() { _, _ = io.Copy(io.Discard, out) }()
			return &u
		}
	}
	t.Fatal("upstream did not start")
	return nil
}

func (u *upstream) do(t *testing.T, q string) string {
	resp, err := http.Get("http://" + u.Control + "/" + q)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 {
		t.Fatalf("%s: %s", q, b)
	}
	return strings.TrimSpace(string(b))
}

func benchTUN() bool { return os.Getenv("LINKER_MEMBENCH_TUN") != "" }

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

// benchName is the target's name with a TUN: apps look it up through
// the tunnel (a fake IP); the servers resolve it to 127.0.0.1.
const benchName = "bench.test"

func targetIP() string {
	if benchTUN() {
		return "127.0.0.1"
	}
	if v := os.Getenv("LINKER_MEMBENCH_TARGET"); v != "" {
		return v
	}
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLoopback() && !n.IP.IsPrivate() {
			return n.IP.String()
		}
	}
	return "127.0.0.1"
}

func runUpstream(t *testing.T) {
	// The target: / for the url tests, /hold keeps a connection open,
	// /dl?mb= sends that many MB.
	chunk := make([]byte, 64<<10)
	tl, err := net.Listen("tcp", net.JoinHostPort(targetIP(), "0"))
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		_ = http.Serve(tl, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			switch r.URL.Path {
			case "/hold":
				w.WriteHeader(200)
				w.(http.Flusher).Flush()
				<-r.Context().Done()
			case "/dl":
				mb, _ := strconv.Atoi(r.URL.Query().Get("mb"))
				w.Header().Set("Content-Length", strconv.Itoa(mb<<20))
				for i := 0; i < mb*16; i++ {
					if _, err := w.Write(chunk); err != nil {
						return
					}
				}
			default:
				w.WriteHeader(204)
			}
		}))
	}()
	// 100 Shadowsocks servers, one core.
	var ins []any
	var ports []int
	var lns []net.Listener // held until all are chosen: no port twice
	for i := 0; i < 100; i++ {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		lns = append(lns, ln)
		p := ln.Addr().(*net.TCPAddr).Port
		ports = append(ports, p)
		ins = append(ins, map[string]any{"type": "shadowsocks", "listen": "127.0.0.1", "listen_port": p, "method": "aes-128-gcm", "password": fmt.Sprintf("bench-%d", i)})
	}
	for _, ln := range lns {
		ln.Close()
	}
	scfg, _ := json.Marshal(map[string]any{"log": map[string]any{"level": "error"}, "inbounds": ins, "outbounds": []any{map[string]any{"type": "direct"}},
		"dns":   map[string]any{"servers": []any{map[string]any{"type": "hosts", "tag": "hosts", "predefined": map[string]any{benchName: []string{"127.0.0.1"}}}}},
		"route": map[string]any{"default_domain_resolver": "hosts"}})
	s := singbox.New()
	if err := s.Start(scfg); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()

	target := tl.Addr().String()
	tport := tl.Addr().(*net.TCPAddr).Port
	if benchTUN() {
		target = net.JoinHostPort(benchName, strconv.Itoa(tport))
	}
	// An app's lookup: through the TUN (the DNS hijack answers), a fake IP.
	res := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, _, _ string) (net.Conn, error) {
		var d net.Dialer
		return d.DialContext(ctx, "udp", "1.0.0.1:53")
	}}
	var mu sync.Mutex
	var held []net.Conn
	connect := func(port int, path string) (net.Conn, *bufio.Reader, error) {
		if benchTUN() {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			ips, err := res.LookupIP(ctx, "ip4", benchName)
			cancel()
			if err != nil || len(ips) == 0 {
				return nil, nil, fmt.Errorf("lookup: %v", err)
			}
			c, err := net.DialTimeout("tcp", net.JoinHostPort(ips[0].String(), strconv.Itoa(tport)), 5*time.Second)
			if err != nil {
				return nil, nil, err
			}
			fmt.Fprintf(c, "GET %s HTTP/1.1\r\nHost: %s\r\n\r\n", path, target)
			return c, bufio.NewReader(c), nil
		}
		c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 5*time.Second)
		if err != nil {
			return nil, nil, err
		}
		fmt.Fprintf(c, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", target, target)
		br := bufio.NewReader(c)
		resp, err := http.ReadResponse(br, nil)
		if err != nil || resp.StatusCode != 200 {
			c.Close()
			return nil, nil, fmt.Errorf("connect: %v %v", resp, err)
		}
		fmt.Fprintf(c, "GET %s HTTP/1.1\r\nHost: %s\r\n\r\n", path, target)
		return c, br, nil
	}
	cl, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := json.Marshal(upstream{Ports: ports, Target: target, Control: cl.Addr().String()})
	fmt.Printf("UPSTREAM %s\n", b)
	_ = http.Serve(cl, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		port, _ := strconv.Atoi(q.Get("port"))
		n, _ := strconv.Atoi(q.Get("n"))
		switch r.URL.Path {
		case "/open":
			for i := 0; i < n; i++ {
				c, br, err := connect(port, "/hold")
				if err == nil {
					_, err = http.ReadResponse(br, nil)
				}
				if err != nil {
					http.Error(w, err.Error(), 500)
					return
				}
				mu.Lock()
				held = append(held, c)
				mu.Unlock()
			}
			fmt.Fprintf(w, "%d open\n", n)
		case "/burst":
			mb, _ := strconv.Atoi(q.Get("mb"))
			var wg sync.WaitGroup
			var fails atomic.Int32
			var got atomic.Int64
			for i := 0; i < n; i++ {
				wg.Add(1)
				go func() {
					defer wg.Done()
					c, br, err := connect(port, fmt.Sprintf("/dl?mb=%d", mb))
					if err != nil {
						fails.Add(1)
						return
					}
					defer c.Close()
					resp, err := http.ReadResponse(br, nil)
					if err != nil {
						fails.Add(1)
						return
					}
					k, _ := io.Copy(io.Discard, resp.Body)
					got.Add(k)
				}()
			}
			wg.Wait()
			fmt.Fprintf(w, "%d MB received, %d failed\n", got.Load()>>20, fails.Load())
		case "/close":
			mu.Lock()
			for _, c := range held {
				c.Close()
			}
			held = nil
			mu.Unlock()
		}
	}))
}
