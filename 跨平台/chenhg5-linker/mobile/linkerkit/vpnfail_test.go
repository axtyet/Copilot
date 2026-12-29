package linkerkit

import (
	"encoding/json"
	"errors"
	"os"
	"testing"
	"time"
)

// refusingHost is a phone whose VPN does not come up.
type refusingHost struct {
	fakeHost
	err error
}

func (h *refusingHost) StartVPN() error { return h.err }

// A VPN that was not allowed, or that does not come up, has its reason code
// in the failed start and in the status after it (the tile, the widget), so
// the apps say it in the person's language.
func TestVPNFailuresHaveReasonCodes(t *testing.T) {
	old := startWait
	startWait = 50 * time.Millisecond
	t.Cleanup(func() { startWait = old })
	for name, c := range map[string]struct {
		err  error
		want string
	}{
		"not allowed, iOS":     {errors.New(VPNDenied), "core.vpn_denied"},
		"not allowed, Android": {errors.New("java.lang.IllegalStateException: " + VPNDenied), "core.vpn_denied"},
		"turned off again":     {errors.New(VPNHeld), "core.vpn_held"},
		"never up":             {nil, "core.vpn_timeout"},
		"another failure":      {errors.New("out of memory"), ""},
	} {
		t.Run(name, func(t *testing.T) {
			dir, err := os.MkdirTemp("", "lk")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.RemoveAll(dir) })
			swapTUN(t, freePort(t))
			m, err := NewManager(dir, &refusingHost{fakeHost{t: t, dir: dir}, c.err})
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = m.Close() })
			prof := call(t, m, "GET", "/v1/profile", nil)
			call(t, m, "PUT", "/v1/profile", map[string]any{"yaml": testProfile, "revision": prof["revision"]})
			r, err := m.Call("POST", "/v1/core/start", []byte("{}"))
			if err != nil {
				t.Fatal(err)
			}
			var e struct {
				ReasonCode string `json:"reason_code"`
			}
			if err := json.Unmarshal(r.Body, &e); err != nil || r.Status < 400 {
				t.Fatalf("start: %d %s", r.Status, r.Body)
			}
			if e.ReasonCode != c.want {
				t.Errorf("start: reason %q, want %q (%s)", e.ReasonCode, c.want, r.Body)
			}
			st := call(t, m, "GET", "/v1/status", nil)
			if got, _ := st["last_error_code"].(string); got != c.want {
				t.Errorf("status: reason %q, want %q", got, c.want)
			}
		})
	}
}
