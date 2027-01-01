//go:build darwin || linux || freebsd

package singbox

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"github.com/chenhg5/linker/internal/ruleset"
)

// openFDs counts this process's open file descriptors.
func openFDs() int {
	n := 0
	for fd := range 1 << 17 {
		if _, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); err == nil {
			n++
		}
	}
	return n
}

// A reload gives back every file descriptor of the core it replaces: the
// rule-set file watchers, the listeners and the open connections. On macOS
// the watchers kept theirs, about 1,900 per reload with 43 lists, until the
// Helper could not open a file or accept a connection any more (#641).
func TestReloadsDoNotLeakFileDescriptors(t *testing.T) {
	const lists, reloads = 40, 50
	dir := t.TempDir()
	var sets, tags []string
	for i := range lists {
		data, err := ruleset.CompileBinary(ruleset.Set{Rules: []ruleset.SetRule{{Domain: []string{fmt.Sprintf("d%d.example", i)}}}})
		if err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(dir, fmt.Sprintf("%d.srs", i))
		if err := os.WriteFile(path, data, 0o600); err != nil {
			t.Fatal(err)
		}
		sets = append(sets, fmt.Sprintf(`{"type":"local","tag":"s%d","format":"binary","path":%q}`, i, path))
		tags = append(tags, fmt.Sprintf("%q", fmt.Sprintf("s%d", i)))
	}
	echo, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer echo.Close()
	go func() {
		for {
			c, err := echo.Accept()
			if err != nil {
				return
			}
			go func() {
				_, _ = c.Read(make([]byte, 1)) // until the core closes it
				c.Close()
			}()
		}
	}()
	mixed, speed := freePort(t), freePort(t)
	config := func(speedtest bool) []byte {
		in := fmt.Sprintf(`{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":%d}`, mixed)
		if speedtest {
			in += fmt.Sprintf(`,{"type":"mixed","tag":"speedtest","listen":"127.0.0.1","listen_port":%d}`, speed)
		}
		return []byte(fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[%s],"outbounds":[{"type":"direct","tag":"direct"}],
"route":{"rule_set":[%s],"rules":[{"rule_set":[%s],"action":"reject"}],"final":"direct"}}`,
			in, strings.Join(sets, ","), strings.Join(tags, ",")))
	}

	c := New()
	defer c.Stop()
	// reload starts the config (the speed test's listener comes and goes,
	// as it does during a speed test) with a connection open through it.
	reload := func(i int) {
		t.Helper()
		b := config(i%2 == 1)
		if err := c.Check(b); err != nil {
			t.Fatal(err)
		}
		if err := c.Start(b); err != nil {
			t.Fatalf("reload %d: %v", i, err)
		}
		conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", mixed))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", echo.Addr(), echo.Addr())
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		line := make([]byte, 12)
		if _, err := conn.Read(line); err != nil || !strings.Contains(string(line), "200") {
			t.Fatalf("CONNECT: %q %v", line, err)
		}
	}
	for i := range 4 {
		reload(i)
	}
	time.Sleep(200 * time.Millisecond) // the replaced core's connections close
	before := openFDs()
	for i := range reloads {
		reload(4 + i)
	}
	// The test's own ends of its connections stay open: one per reload.
	after := openFDs() - reloads
	for range 50 {
		if after <= before+10 {
			break
		}
		time.Sleep(50 * time.Millisecond)
		after = openFDs() - reloads
	}
	t.Logf("open file descriptors: %d after 4 reloads, %d after %d", before, after, 4+reloads)
	if after > before+10 {
		t.Fatalf("%d reloads leaked %d file descriptors (%d before, %d after)", reloads, after-before, before, after)
	}
}
