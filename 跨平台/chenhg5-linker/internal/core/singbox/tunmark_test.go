package singbox

import (
	"errors"
	"fmt"
	"testing"

	"github.com/chenhg5/linker/internal/core"
)

// TestTUNOtherAccountKeepsRunningConfig: a config with enhanced mode is
// refused while another account holds the mark, before the running box
// stops or a TUN is made; the running one keeps going.
func TestTUNOtherAccountKeepsRunningConfig(t *testing.T) {
	old := tunHold
	t.Cleanup(func() { tunHold = old })
	holds, releases := 0, 0
	tunHold = func() (func(), error) {
		holds++
		return func() { releases++ }, nil
	}

	c := New()
	t.Cleanup(func() { c.Stop() })
	normal := fmt.Sprintf(`{"log":{"level":"error"},"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"direct"}]}`, freePort(t))
	if err := c.Start([]byte(normal)); err != nil {
		t.Fatal(err)
	}
	if holds != 0 {
		t.Fatalf("a config without enhanced mode took the mark %d times", holds)
	}

	tunHold = func() (func(), error) { return nil, core.ErrTUNOtherAccount }
	tun := `{"log":{"level":"error"},"inbounds":[{"type":"tun","tag":"tun-in","address":["172.19.0.1/30"],"auto_route":true}],"outbounds":[{"type":"direct"}]}`
	err := c.Start([]byte(tun))
	if !errors.Is(err, core.ErrTUNOtherAccount) {
		t.Fatalf("enhanced mode while another account has it: %v", err)
	}
	if !c.Running() {
		t.Fatal("the running config stopped")
	}
	c.mu.Lock()
	still := string(c.runConfig) == string(canonical([]byte(normal)))
	c.mu.Unlock()
	if !still {
		t.Error("the running config changed")
	}
	if err := c.Stop(); err != nil {
		t.Fatal(err)
	}
	if releases != 0 {
		t.Errorf("released %d marks never taken", releases)
	}
}
