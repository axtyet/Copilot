package singbox

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A failure only warns, and what was not written is not removed.
// (scripts/gateway-e2e runs the rules themselves.)
func TestOneWayFailureOnlyWarns(t *testing.T) {
	opts, err := parse(boxContext(context.Background(), nil), []byte(`{"inbounds":[{"type":"tun","address":["172.19.0.1/30"],"auto_route":true,"auto_redirect":true,"include_interface":["lan0"]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	log := filepath.Join(dir, "log")
	write := func(end string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, "nft"), []byte("#!/bin/sh\necho \"run: $*\" >> "+log+"\n"+end+"\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", dir)
	var warned []string
	warn := func(m string) { warned = append(warned, m) }

	write("echo 'Error: no such thing' >&2; exit 1")
	startOneWay(opts, warn)()
	got, _ := os.ReadFile(log)
	if len(warned) != 1 || !strings.Contains(warned[0], "Error: no such thing") || strings.Count(string(got), "run: ") != 1 {
		t.Fatalf("warned %q, ran\n%s", warned, got)
	}

	write("exit 0")
	warned = nil
	stop := startOneWay(opts, warn)
	stop()
	got, _ = os.ReadFile(log)
	if len(warned) != 0 || !strings.HasSuffix(string(got), "}\n\nrun: delete table inet linker-gateway\n\n") {
		t.Fatalf("warned %q, ran\n%s", warned, got)
	}
}
