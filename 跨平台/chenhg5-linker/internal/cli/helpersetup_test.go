package cli

import (
	"runtime"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/helper"
)

func TestHelperSetupCommand(t *testing.T) {
	want := map[string]string{"darwin": api.HelperSetupInstall, "linux": api.HelperSetupRun}[runtime.GOOS]
	if runtime.GOOS == "linux" && helper.ServiceManager() {
		want = api.HelperSetupInstall // systemd: installed as a service
	}
	got := helperSetup(defaultHelperLabel())
	if want == "" {
		if got != (api.HelperSetup{}) {
			t.Fatalf("%s: %+v, want none", runtime.GOOS, got)
		}
		return
	}
	if got.Mode != want || got.Command != "sudo linker helper "+want {
		t.Fatalf("default label: %+v", got)
	}
	if got := helperSetup("dev.linker.helper.test"); got.Command != "sudo linker helper "+want+" --label dev.linker.helper.test" {
		t.Fatalf("custom label: %+v", got)
	}
}
