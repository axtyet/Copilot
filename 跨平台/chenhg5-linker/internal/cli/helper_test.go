package cli

import (
	"strings"
	"testing"
)

// launchd starts the Linker Helper without $HOME; helper commands must
// still run.
func TestHelperCommandsNeedNoHome(t *testing.T) {
	t.Setenv("HOME", "")
	t.Setenv("LINKER_HOME", "")
	var out, errb strings.Builder
	code := Main([]string{"--json", "helper", "status", "--label", "dev.linker.helper.cli-test"}, strings.NewReader(""), &out, &errb)
	if code != 0 {
		t.Fatalf("exit %d: %s %s", code, out.String(), errb.String())
	}
	if !strings.Contains(out.String(), `"answering": false`) {
		t.Fatalf("output %s", out.String())
	}
	// Other commands still say what is missing.
	out.Reset()
	errb.Reset()
	if code := Main([]string{"--json", "status"}, strings.NewReader(""), &out, &errb); code == 0 {
		t.Fatal("status without a home should fail")
	}
}
