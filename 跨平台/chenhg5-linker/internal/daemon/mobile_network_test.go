package daemon

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/netinfo"
)

// On a phone the daemon reads the network when the app says it changed,
// and never lists the interfaces itself (Android refuses apps the netlink
// socket that takes).
func TestPhoneNetworkFollowsApp(t *testing.T) {
	var reads atomic.Int32
	wifi := netinfo.Snapshot{Interface: "wlan0", Type: netinfo.TypeWiFi, SSID: "Home"}
	s, err := New(Config{Home: t.TempDir(), Core: nopCore{}, Platform: PlatformAndroid,
		ReadNetwork: func(context.Context) (netinfo.Snapshot, error) {
			reads.Add(1)
			return wifi, nil
		}})
	if err != nil {
		t.Fatal(err)
	}
	if !s.usage.noLocals || s.usage.localAddrs() != nil {
		t.Fatal("a phone reads its own addresses")
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go s.WatchNetwork(ctx)
	// The read is counted before its result is kept: wait for the result.
	waitFor(t, func() bool { _, known := s.Network(); return known })
	if n, _ := s.Network(); n.SSID != "Home" || reads.Load() != 1 {
		t.Fatalf("network = %+v after %d reads", n, reads.Load())
	}
	// Reports collapse while a read is due; each one read is one read.
	s.NetworkChanged()
	waitFor(t, func() bool { return reads.Load() == 2 })
	s.NetworkChanged()
	s.NetworkChanged()
	waitFor(t, func() bool { return reads.Load() >= 3 })
	time.Sleep(50 * time.Millisecond)
	if n := reads.Load(); n > 4 {
		t.Fatalf("%d reads for 3 reports", n)
	}
}

// A desktop still reads its own addresses (to tell LAN devices apart).
func TestDesktopReadsLocalAddresses(t *testing.T) {
	s, err := New(Config{Home: t.TempDir(), Core: nopCore{}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	if s.usage.noLocals {
		t.Fatal("desktop skips its own addresses")
	}
	// NetworkChanged never blocks, even with no watcher.
	s.NetworkChanged()
	s.NetworkChanged()
}

func waitFor(t *testing.T, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatal("timed out")
		}
		time.Sleep(5 * time.Millisecond)
	}
}
