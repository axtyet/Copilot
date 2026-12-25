package integration

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/cli"
	"github.com/chenhg5/linker/internal/client"
)

func TestDeviceAPIAndLiveSource(t *testing.T) {
	h := newHarness(t)
	h.ok(nil, "core", "start") // no system proxy; fakeProxy also prevents OS writes
	var lan api.LAN
	h.ok(&lan, "device", "setup")
	if lan.Port != h.mixed || lan.AllowLAN || !lan.Running {
		t.Fatalf("LAN: %+v", lan)
	}
	h.ok(nil, "settings", "set", "--allow-lan", "true")
	h.ok(&lan, "device", "setup")
	if !lan.AllowLAN || lan.Listen != "[::]:"+strconv.Itoa(h.mixed) {
		t.Fatalf("sharing: %+v", lan)
	}

	started, release := make(chan struct{}), make(chan struct{})
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-release
		io.WriteString(w, "device test")
	}))
	defer backend.Close()
	defer close(release)
	proxy, _ := url.Parse("http://127.0.0.1:" + strconv.Itoa(h.mixed))
	tr := &http.Transport{Proxy: http.ProxyURL(proxy)}
	defer tr.CloseIdleConnections()
	hc := &http.Client{Transport: tr, Timeout: 5 * time.Second}
	go func() {
		res, err := hc.Get(backend.URL)
		if err == nil {
			io.Copy(io.Discard, res.Body)
			res.Body.Close()
		}
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("proxy never reached local backend")
	}
	var cs api.ConnectionList
	h.ok(&cs, "conn", "list")
	if len(cs.Connections) != 1 || cs.Connections[0].SourceIP != "127.0.0.1" || cs.Connections[0].SourcePort == "" {
		t.Fatalf("source: %+v", cs)
	}
	var devices api.DeviceList
	h.ok(&devices, "device", "list")
	if len(devices.Devices) != 0 {
		t.Fatalf("local client was listed as LAN: %+v", devices)
	}
	code, _, _ := h.run("device", "route", "--ip", "192.0.2.50", "--via", "direct", "--dry-run")
	if code != cli.ExitDryRun {
		t.Fatalf("dry run exit %d", code)
	}
	h.ok(&devices, "device", "list")
	if len(devices.Devices) != 0 {
		t.Fatal("dry run created device rule")
	}
	h.ok(nil, "device", "route", "--ip", "192.0.2.50", "--via", "reject")
	h.ok(&devices, "device", "list")
	if len(devices.Devices) != 1 || devices.Devices[0].Route != "reject" {
		t.Fatalf("rule device %+v", devices)
	}
	h.ok(nil, "device", "route", "--ip", "192.0.2.50", "--via", "follow")
	// The generic Go client shares the same API contract.
	c, err := client.New(h.home)
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Do(context.Background(), "GET", "/v1/devices", nil, &devices); err != nil || len(devices.Devices) != 0 {
		t.Fatalf("client: %+v %v", devices, err)
	}
}
