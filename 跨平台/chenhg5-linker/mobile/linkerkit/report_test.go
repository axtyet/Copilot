package linkerkit

import (
	"archive/zip"
	"bytes"
	"testing"

	"github.com/chenhg5/linker/internal/daemon"
)

// The phone apps share the problem report: Call hands its zip over whole.
func TestReportThroughCall(t *testing.T) {
	for _, platform := range []string{daemon.PlatformIOS, daemon.PlatformAndroid} {
		m, err := newManager(t.TempDir(), nil, platform)
		if err != nil {
			t.Fatal(err)
		}
		r, err := m.Call("GET", "/v1/diagnostics?format=zip", nil)
		if err != nil || r.Status != 200 {
			t.Fatalf("%s: %+v %v", platform, r, err)
		}
		z, err := zip.NewReader(bytes.NewReader(r.Body), int64(len(r.Body)))
		if err != nil {
			t.Fatal(err)
		}
		names := map[string]bool{}
		for _, f := range z.File {
			names[f.Name] = true
		}
		if !names["diagnostics.json"] || !names["logs.txt"] {
			t.Errorf("%s: %v", platform, names)
		}
		if err := m.Close(); err != nil {
			t.Fatal(err)
		}
	}
}
