package tunmark

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"

	"github.com/chenhg5/linker/internal/core"
)

// testPrefix is a namespace of this test's own, so a real Linker on the
// same computer is not disturbed.
func testPrefix() string {
	return fmt.Sprintf("LinkerTest-%d-%d", os.Getpid(), time.Now().UnixNano())
}

// elevated skips a test that needs the namespace: CI runners run as
// administrator, where it must work.
func elevated(t *testing.T) {
	t.Helper()
	if !windows.GetCurrentProcessToken().IsElevated() {
		t.Skip("needs an elevated administrator, as on CI")
	}
}

// TestHelperProcessHoldsMark is not a test: run by the tests below, it
// holds the mark in the namespace LINKER_TUNMARK_PREFIX until stdin
// closes.
func TestHelperProcessHoldsMark(t *testing.T) {
	pfx := os.Getenv("LINKER_TUNMARK_PREFIX")
	if pfx == "" {
		t.Skip("helper process only")
	}
	if os.Getenv("LINKER_TUNMARK_NOACCESS") != "" {
		// A mark in the namespace that no one may open.
		ns, err := namespace(pfx, true)
		if err != nil {
			fmt.Println("error:", err)
			os.Exit(2)
		}
		defer closeNamespace(ns)
		sd, _ := windows.SecurityDescriptorFromString("D:P")
		sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
		p, _ := object(pfx)
		h, err := windows.CreateMutex(sa, false, p)
		if err != nil {
			fmt.Println("error:", err)
			os.Exit(2)
		}
		defer windows.CloseHandle(h)
		fmt.Println("held")
		_, _ = io.Copy(io.Discard, os.Stdin)
		return
	}
	release, err := hold(pfx)
	if err != nil || !marked() {
		fmt.Println("error:", err)
		os.Exit(2)
	}
	fmt.Println("held")
	_, _ = io.Copy(io.Discard, os.Stdin)
	release()
	os.Exit(0)
}

// otherProcess holds the mark in pfx in another process. stop ends it;
// kill kills it.
func otherProcess(t *testing.T, pfx string, env ...string) (stop, kill func()) {
	t.Helper()
	cmd := exec.Command(os.Args[0], "-test.run=^TestHelperProcessHoldsMark$")
	cmd.Env = append(append(os.Environ(), "LINKER_TUNMARK_PREFIX="+pfx), env...)
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 5)
	if _, err := io.ReadFull(out, buf); err != nil || string(buf) != "held\n" {
		cmd.Process.Kill()
		t.Fatalf("other process: %q %v", buf, err)
	}
	return func() { in.Close(); cmd.Wait() }, func() { cmd.Process.Kill(); cmd.Wait() }
}

// TestNamespaceElevated: elevated, the mark is really made, in the
// namespace.
func TestNamespaceElevated(t *testing.T) {
	elevated(t)
	pfx := testPrefix()
	release, err := hold(pfx)
	if err != nil {
		t.Fatal(err)
	}
	if !marked() {
		t.Fatal("elevated, yet no mark was made")
	}
	release()
	if marked() {
		t.Error("the mark stayed after release")
	}
}

// TestObjectsElsewhereRefuseNothing: an object with the mark's name made
// outside the namespace, by anyone and with any permissions, is not the
// mark: it neither refuses a start nor counts as in use.
func TestObjectsElsewhereRefuseNothing(t *testing.T) {
	pfx := testPrefix()
	sd, err := windows.SecurityDescriptorFromString("D:P") // no one has access
	if err != nil {
		t.Fatal(err)
	}
	sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}
	for _, name := range []string{`Global\` + boundary, `Global\` + pfx + `\` + leaf, `Global\` + leaf + "-" + pfx, `Local\` + pfx + `\` + leaf} {
		p, _ := windows.UTF16PtrFromString(name)
		h, err := windows.CreateMutex(sa, false, p)
		if err != nil {
			continue // a name this account may not use: nothing to squat
		}
		defer windows.CloseHandle(h)
	}
	if inUse(pfx) {
		t.Error("an object outside the namespace counts as in use")
	}
	release, err := hold(pfx)
	if err != nil {
		t.Fatalf("an object outside the namespace refused enhanced mode: %v", err)
	}
	release()
}

// TestHoldRefusedWhileAnotherProcessHolds: another process's mark refuses
// this one, and is gone once that process ends, even when it is killed.
func TestHoldRefusedWhileAnotherProcessHolds(t *testing.T) {
	elevated(t)
	for _, end := range []string{"stop", "kill"} {
		pfx := testPrefix()
		stop, kill := otherProcess(t, pfx)
		if !inUse(pfx) {
			t.Errorf("%s: inUse: the other process's mark is not seen", end)
		}
		if release, err := hold(pfx); !errors.Is(err, core.ErrTUNOtherAccount) {
			if err == nil {
				release()
			}
			kill()
			t.Fatalf("%s: hold while another process holds it: %v", end, err)
		}
		if end == "stop" {
			stop()
		} else {
			kill()
		}
		release, err := hold(pfx)
		if err != nil || !marked() {
			t.Fatalf("%s: hold after the other process ended: %v", end, err)
		}
		release()
	}
}

// TestHoldRefusedWithoutAccess: a mark in Linker's namespace that this
// process may not open is another elevated process's. (A process can have
// the namespace open once, so another process makes that mark.)
func TestHoldRefusedWithoutAccess(t *testing.T) {
	elevated(t)
	pfx := testPrefix()
	stop, _ := otherProcess(t, pfx, "LINKER_TUNMARK_NOACCESS=1")
	defer stop()
	if release, err := hold(pfx); !errors.Is(err, core.ErrTUNOtherAccount) {
		if err == nil {
			release()
		}
		t.Fatalf("hold of a mark without access: %v", err)
	}
	if !inUse(pfx) {
		t.Error("inUse: a mark without access is not seen")
	}
}

// TestHoldAcrossReload: this process's own cores share one mark, as when a
// reload starts the new box before the old one stops; it goes with the
// last.
func TestHoldAcrossReload(t *testing.T) {
	elevated(t)
	pfx := testPrefix()
	first, err := hold(pfx)
	if err != nil {
		t.Fatal(err)
	}
	second, err := hold(pfx) // the reloaded core, before the old one stops
	if err != nil {
		t.Fatalf("a reload refused itself: %v", err)
	}
	first()
	first() // releasing twice changes nothing
	if !marked() {
		t.Fatal("the mark went while a core still runs")
	}
	second()
	if marked() || inUse(pfx) {
		t.Error("the mark stayed after the last core stopped")
	}
	release, err := hold(pfx)
	if err != nil {
		t.Fatalf("hold again: %v", err)
	}
	release()
}

// TestHoldManyTimes: Hold, InUse and release over and over, so a fault in
// the descriptor or handle handling shows on CI.
func TestHoldManyTimes(t *testing.T) {
	pfx := testPrefix()
	for i := 0; i < 1000; i++ {
		release, err := hold(pfx)
		if err != nil {
			t.Fatalf("round %d: %v", i, err)
		}
		inUse(pfx)
		release()
		if inUse(pfx) {
			t.Fatalf("round %d: still in use after release", i)
		}
	}
}

// TestFailOpenWithoutNamespace: where the namespace cannot be opened (not
// elevated), enhanced mode goes on without a mark rather than being
// refused, and nothing counts as in use.
func TestFailOpenWithoutNamespace(t *testing.T) {
	if windows.GetCurrentProcessToken().IsElevated() {
		t.Skip("not elevated only")
	}
	pfx := testPrefix()
	release, err := hold(pfx)
	if err != nil {
		t.Fatalf("refused without a namespace: %v", err)
	}
	if marked() || inUse(pfx) {
		t.Error("a mark without a namespace")
	}
	release()
}

// TestMarkPermissions: the namespace and the mark give only SYSTEM and
// Administrators access.
func TestMarkPermissions(t *testing.T) {
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		t.Fatal(err)
	}
	if got := sd.String(); got != "D:P(A;;GA;;;SY)(A;;GA;;;BA)" {
		t.Errorf("descriptor %s", got)
	}
}
