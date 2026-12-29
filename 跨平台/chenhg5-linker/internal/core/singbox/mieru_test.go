//go:build with_mieru

package singbox

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"testing"
	"time"

	mierucommon "github.com/enfein/mieru/v3/apis/common"
	mieruconstant "github.com/enfein/mieru/v3/apis/constant"
	mierumodel "github.com/enfein/mieru/v3/apis/model"
	mieruserver "github.com/enfein/mieru/v3/apis/server"
	mierutp "github.com/enfein/mieru/v3/apis/trafficpattern"
	mierupb "github.com/enfein/mieru/v3/pkg/appctl/appctlpb"
	box "github.com/sagernet/sing-box"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"google.golang.org/protobuf/proto"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
)

// mieruTestPattern is a traffic pattern with TCP fragmentation and fixed
// nonce bytes, both of which change what goes on the wire. (Each side
// shapes what it sends: a pattern is not a key, and a client without the
// server's still connects.)
var mieruTestPattern = mierutp.Encode(&mierupb.TrafficPattern{
	Seed:        proto.Int32(7),
	TcpFragment: &mierupb.TCPFragment{Enable: proto.Bool(true), MaxSleepMs: proto.Int32(1)},
	Nonce:       &mierupb.NoncePattern{Type: mierupb.NonceType_NONCE_TYPE_FIXED.Enum(), CustomHexStrings: []string{"00010203"}},
})

// mieruServer runs mieru's own server on 127.0.0.1 with user "alice"
// (password "secret"), over transport (TCP or UDP), and serves what its
// clients ask for: TCP connections and UDP associations to their
// destinations. pattern is the server's traffic pattern ("" none).
func mieruServer(t *testing.T, transport, pattern string) (port int) {
	t.Helper()
	proto_ := mierupb.TransportProtocol_TCP.Enum()
	if transport == "UDP" {
		proto_ = mierupb.TransportProtocol_UDP.Enum()
	}
	var tp *mierupb.TrafficPattern
	if pattern != "" {
		var err error
		if tp, err = mierutp.Decode(pattern); err != nil {
			t.Fatal(err)
		}
	}
	var s mieruserver.Server
	for try := 0; ; try++ {
		port = mieruFreePort(t, transport)
		s = mieruserver.NewServer()
		err := s.Store(&mieruserver.ServerConfig{Config: &mierupb.ServerConfig{
			ListenIPAddress: proto.String("127.0.0.1"),
			PortBindings:    []*mierupb.PortBinding{{Port: proto.Int32(int32(port)), Protocol: proto_}},
			Users:           []*mierupb.User{{Name: proto.String("alice"), Password: proto.String("secret")}},
			TrafficPattern:  tp,
		}})
		if err != nil {
			t.Fatal(err)
		}
		if err = s.Start(); err == nil {
			break
		}
		if try < 3 && portBusy(err) {
			continue
		}
		t.Fatalf("mieru server: %v", err)
	}
	t.Cleanup(func() { _ = s.Stop() })
	go func() {
		for {
			conn, req, err := s.Accept()
			if err != nil {
				if !s.IsRunning() {
					return
				}
				continue
			}
			go serveMieru(conn, req)
		}
	}()
	return port
}

func mieruFreePort(t *testing.T, transport string) int {
	if transport != "UDP" {
		return freePort(t)
	}
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()
	return pc.LocalAddr().(*net.UDPAddr).Port
}

// serveMieru answers one request on the server's side, as a mieru
// server's proxy does.
func serveMieru(conn net.Conn, req *mierumodel.Request) {
	defer conn.Close()
	ok := &mierumodel.Response{Reply: mieruconstant.Socks5ReplySuccess, BindAddr: mierumodel.AddrSpec{IP: net.IPv4zero}}
	switch req.Command {
	case mieruconstant.Socks5ConnectCmd:
		dst, err := net.DialTimeout("tcp", req.DstAddr.String(), 5*time.Second)
		if err != nil {
			return
		}
		defer dst.Close()
		if ok.WriteToSocks5(conn) != nil {
			return
		}
		go func() { _, _ = io.Copy(dst, conn); _ = dst.Close() }()
		_, _ = io.Copy(conn, dst)
	case mieruconstant.Socks5UDPAssociateCmd:
		if ok.WriteToSocks5(conn) != nil {
			return
		}
		pc := mierucommon.NewPacketOverStreamTunnel(conn)
		udp, err := net.ListenPacket("udp4", "127.0.0.1:0")
		if err != nil {
			return
		}
		defer udp.Close()
		go func() {
			b := make([]byte, 65535)
			for {
				n, from, err := udp.ReadFrom(b)
				if err != nil {
					return
				}
				var w bytes.Buffer
				w.Write([]byte{0, 0, 0})
				a := from.(*net.UDPAddr)
				_ = mierumodel.AddrSpec{IP: a.IP, Port: a.Port}.WriteToSocks5(&w)
				w.Write(b[:n])
				if _, err := pc.WriteTo(w.Bytes(), nil); err != nil {
					return
				}
			}
		}()
		b := make([]byte, 65535)
		for {
			n, _, err := pc.ReadFrom(b)
			if err != nil || n < 3 {
				return
			}
			r := bytes.NewReader(b[3:n])
			var to mierumodel.AddrSpec
			if to.ReadFromSocks5(r) != nil {
				return
			}
			payload, _ := io.ReadAll(r)
			ua, err := net.ResolveUDPAddr("udp", to.String())
			if err != nil {
				return
			}
			if _, err := udp.WriteTo(payload, ua); err != nil {
				return
			}
		}
	}
}

// udpEcho answers every packet with "echo: " and the packet.
func udpEcho(t *testing.T) *net.UDPAddr {
	t.Helper()
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = pc.Close() })
	go func() {
		b := make([]byte, 2048)
		for {
			n, from, err := pc.ReadFrom(b)
			if err != nil {
				return
			}
			_, _ = pc.WriteTo(append([]byte("echo: "), b[:n]...), from)
		}
	}()
	return pc.LocalAddr().(*net.UDPAddr)
}

// mieruBox is the core with one linker-mieru outbound (its options as
// JSON, without type and tag).
func mieruBox(t *testing.T, options string) *box.Box {
	t.Helper()
	conf := fmt.Sprintf(`{"log": {"level": "error"}, "outbounds": [{"type": %q, "tag": "m", %s}, {"type": "direct", "tag": "direct"}]}`, core.TypeMieru, options)
	ctx, cancel := context.WithCancel(New().baseContext())
	t.Cleanup(cancel)
	opts, err := parse(ctx, []byte(conf))
	if err != nil {
		t.Fatal(err)
	}
	b, err := box.New(box.Options{Options: opts, Context: ctx})
	if err != nil {
		t.Fatal(err)
	}
	if err := b.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = b.Close() })
	return b
}

// TestMieruEndToEnd runs Linker's mieru outbound against mieru's own
// server, in this process, over both transports: a TCP connection, a
// UDP association (both ways), and the control (a wrong password) that
// must not get through.
func TestMieruEndToEnd(t *testing.T) {
	if os.Getenv("LINKER_SKIP_E2E") != "" {
		t.Skip("LINKER_SKIP_E2E set")
	}
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "hello via mieru")
	}))
	defer backend.Close()
	echoAddr := udpEcho(t)
	for _, tc := range []struct {
		name, transport, serverPattern, clientPattern, password, extra string
		fails                                                          bool
	}{
		{name: "TCP", transport: "TCP", password: "secret"},
		{name: "UDP", transport: "UDP", password: "secret"},
		{name: "TCP-pattern", transport: "TCP", serverPattern: mieruTestPattern, clientPattern: mieruTestPattern, password: "secret",
			extra: `, "multiplexing": "MULTIPLEXING_HIGH"`},
		{name: "UDP-no-wait", transport: "UDP", password: "secret", extra: `, "handshake_mode": "HANDSHAKE_NO_WAIT", "mtu": 1300`},
		{name: "wrong-password", transport: "TCP", password: "wrong", fails: true},
		{name: "UDP-wrong-password", transport: "UDP", password: "wrong", fails: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			port := mieruServer(t, tc.transport, tc.serverPattern)
			opts := fmt.Sprintf(`"server": "127.0.0.1", "server_port": %d, "transport": %q, "username": "alice", "password": %q`, port, tc.transport, tc.password)
			if tc.clientPattern != "" {
				opts += fmt.Sprintf(`, "traffic_pattern": %q`, tc.clientPattern)
			}
			b := mieruBox(t, opts+tc.extra)
			out, ok := b.Outbound().Outbound("m")
			if !ok {
				t.Fatal("no outbound")
			}
			wait := 5 * time.Second
			if tc.fails {
				wait = 2 * time.Second
			}
			ctx, cancel := context.WithTimeout(context.Background(), wait)
			defer cancel()
			hc := &http.Client{Timeout: wait, Transport: &http.Transport{DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
				return out.DialContext(ctx, N.NetworkTCP, M.ParseSocksaddr(addr))
			}}}
			resp, err := hc.Get(backend.URL)
			var body []byte
			if err == nil {
				body, _ = io.ReadAll(resp.Body)
				resp.Body.Close()
			}
			if tc.fails {
				if string(body) == "hello via mieru" {
					t.Fatalf("%s got through", tc.name)
				}
				return
			}
			if err != nil || string(body) != "hello via mieru" {
				t.Fatalf("TCP through mieru: %q, %v", body, err)
			}

			pc, err := out.ListenPacket(ctx, M.SocksaddrFromNet(echoAddr))
			if err != nil {
				t.Fatalf("UDP association: %v", err)
			}
			defer pc.Close()
			_ = pc.SetDeadline(time.Now().Add(wait))
			if _, err := pc.WriteTo([]byte("ping"), echoAddr); err != nil {
				t.Fatalf("UDP write: %v", err)
			}
			buf := make([]byte, 64)
			n, from, err := pc.ReadFrom(buf)
			if err != nil || string(buf[:n]) != "echo: ping" {
				t.Fatalf("UDP through mieru: %q, %v", buf[:n], err)
			}
			if got := M.SocksaddrFromNet(from); got.Port != uint16(echoAddr.Port) {
				t.Fatalf("UDP answer from %v, want %v", from, echoAddr)
			}

			// A UDP "connection" (DialContext with udp) writes to its one peer.
			c, err := out.DialContext(ctx, N.NetworkUDP, M.SocksaddrFromNet(echoAddr))
			if err != nil {
				t.Fatalf("UDP dial: %v", err)
			}
			defer c.Close()
			_ = c.SetDeadline(time.Now().Add(wait))
			if _, err := c.Write([]byte("pong")); err != nil {
				t.Fatal(err)
			}
			if n, err = c.Read(buf); err != nil || string(buf[:n]) != "echo: pong" {
				t.Fatalf("UDP conn through mieru: %q, %v", buf[:n], err)
			}
		})
	}
}

// TestMieruFromProfile imports mieru lines the ways people bring them (a
// mierus:// link, mihomo's Clash proxy) and sends a request through
// Linker's compiled config, as a user's request goes.
func TestMieruFromProfile(t *testing.T) {
	if os.Getenv("LINKER_SKIP_E2E") != "" {
		t.Skip("LINKER_SKIP_E2E set")
	}
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "hello via "+r.Header.Get("X-Case"))
	}))
	defer backend.Close()
	for _, tc := range []struct {
		name, transport string
		entry           func(port int) string
	}{
		{"MIERUS", "TCP", func(p int) string {
			return fmt.Sprintf(`{uri: "mierus://alice:secret@127.0.0.1?profile=MIERUS&port=%d&protocol=TCP&multiplexing=MULTIPLEXING_LOW"}`, p)
		}},
		{"CLASH-UDP", "UDP", func(p int) string {
			return fmt.Sprintf(`{name: CLASH-UDP, type: mieru, server: localhost, port: %d, username: alice, password: secret, mieru: {transport: UDP}}`, p)
		}},
		{"PORT-RANGE", "TCP", func(p int) string {
			// The server's port as a one-port range.
			return fmt.Sprintf(`{name: PORT-RANGE, type: mieru, server: localhost, port: %d, ports: ["%d-%d"], username: alice, password: secret}`, p, p, p)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			port := mieruServer(t, tc.transport, "")
			mixed := freePort(t)
			y := fmt.Sprintf("mode: rule\nlisten: 127.0.0.1:%d\ndns: {remote: [], direct: [system]}\nproxies:\n  - %s\ngroups:\n  - {name: Proxy, type: select, proxies: [%s]}\nrules:\n  - MATCH,Proxy\n", mixed, tc.entry(port), tc.name)
			cfg := compileProfile(t, y, compile.Options{})
			if typ := outboundField(t, cfg, tc.name, "type"); typ != core.TypeMieru {
				t.Fatalf("outbound type %v, want %s", typ, core.TypeMieru)
			}
			c := New()
			if err := c.Start(cfg); err != nil {
				t.Fatalf("client: %v\n%s", err, cfg)
			}
			defer c.Stop()
			req, _ := http.NewRequest(http.MethodGet, backend.URL, nil)
			req.Header.Set("X-Case", tc.name)
			body, err := getVia(mixed, req)
			if err != nil || body != "hello via "+tc.name {
				t.Fatalf("through %s: %q, %v", tc.name, body, err)
			}
		})
	}
}

func getVia(proxyPort int, req *http.Request) (string, error) {
	client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(mustURL(fmt.Sprintf("http://127.0.0.1:%d", proxyPort)))}, Timeout: 10 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	return string(b), err
}

// TestMieruOptions checks what the outbound refuses before it starts,
// and that a config that is only built starts no client.
func TestMieruOptions(t *testing.T) {
	good := mieruOptions{Transport: "tcp", Username: "u", Password: "p"}
	good.Server, good.ServerPort = "example.com", 8964
	good.ServerPorts = []string{"2000:2010", "8964"}
	p, err := MieruProfile(good)
	if err != nil {
		t.Fatal(err)
	}
	srv := p.GetServers()[0]
	if srv.GetDomainName() != "example.com" || len(srv.GetPortBindings()) != 2 {
		t.Fatalf("server %v", srv)
	}
	if b := srv.GetPortBindings()[0]; b.GetPortRange() != "2000-2010" || b.GetProtocol() != mierupb.TransportProtocol_TCP {
		t.Fatalf("binding %v", b)
	}
	for name, change := range map[string]func(*mieruOptions){
		"no user":        func(o *mieruOptions) { o.Username = "" },
		"transport":      func(o *mieruOptions) { o.Transport = "QUIC" },
		"multiplexing":   func(o *mieruOptions) { o.Multiplexing = "MAX" },
		"handshake":      func(o *mieruOptions) { o.HandshakeMode = "FAST" },
		"pattern":        func(o *mieruOptions) { o.TrafficPattern = "%%%" },
		"range":          func(o *mieruOptions) { o.ServerPorts = []string{"9-1"} },
		"no port at all": func(o *mieruOptions) { o.ServerPort, o.ServerPorts = 0, nil },
	} {
		o := good
		change(&o)
		if _, err := MieruProfile(o); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	// Built (as when a config is checked) but never dialled: no client.
	b := mieruBox(t, `"server": "127.0.0.1", "server_port": 9, "username": "u", "password": "p"`)
	out, _ := b.Outbound().Outbound("m")
	if out.(*mieruLine).client != nil {
		t.Fatal("a client started before the first connection")
	}
	if err := out.(*mieruLine).Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := out.DialContext(context.Background(), N.NetworkTCP, M.ParseSocksaddr("127.0.0.1:80")); err == nil {
		t.Fatal("dialled after Close")
	}
}

func mustURL(s string) *url.URL {
	u, err := url.Parse(s)
	if err != nil {
		panic(err)
	}
	return u
}

// One mieru line with an internationalized server name (сервер.рф) used
// to stop the whole configuration: mieru took it for an IP address.
func TestMieruIDNServerChecks(t *testing.T) {
	y := "mode: rule\nlisten: 127.0.0.1:18089\ndns: {remote: [], direct: [system]}\nproxies:\n" +
		"  - {name: SS, type: shadowsocks, server: 203.0.113.1, port: 8388, method: aes-128-gcm, password: pw}\n" +
		"  - {name: IDN, type: mieru, server: сервер.рф, port: 8964, username: u, password: pw}\n" +
		"groups:\n  - {name: Proxy, type: select, proxies: [SS, IDN]}\nrules:\n  - MATCH,Proxy\n"
	cfg := compileProfile(t, y, compile.Options{})
	if err := New().Check(cfg); err != nil {
		t.Fatalf("check: %v", err)
	}
}
