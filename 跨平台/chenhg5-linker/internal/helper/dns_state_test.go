package helper

import (
	"encoding/json"
	"errors"
	"os"
	"runtime"
	"slices"
	"testing"

	"github.com/chenhg5/linker/internal/netaudit"
)

type testDNS struct {
	values                         map[string][]string
	readFail, writeFail, noPersist string
	writes                         []string
	disabled                       []string // listed as known, not as a service
	listFail                       bool
}

func (f *testDNS) Services() ([]string, error) {
	keys := []string{}
	for k := range f.values {
		if !slices.Contains(f.disabled, k) {
			keys = append(keys, k)
		}
	}
	return keys, nil
}
func (f *testDNS) Known() ([]string, error) {
	if f.listFail {
		return nil, errors.New("list failed")
	}
	keys := []string{}
	for k := range f.values {
		keys = append(keys, k)
	}
	return keys, nil
}
func (f *testDNS) Read(s string) ([]string, error) {
	if s == f.readFail {
		return nil, errors.New("read failed")
	}
	v, ok := f.values[s]
	if !ok {
		return nil, errors.New("service gone")
	}
	return slices.Clone(v), nil
}
func (f *testDNS) Write(s string, v []string) error {
	f.writes = append(f.writes, s)
	if s == f.writeFail {
		return errors.New("write failed")
	}
	if _, ok := f.values[s]; !ok {
		return errors.New("service gone")
	}
	if s != f.noPersist {
		f.values[s] = slices.Clone(v)
	}
	return nil
}
func fixtureDNS(t *testing.T) (dnsManager, *testDNS) {
	t.Helper()
	f := &testDNS{values: map[string][]string{"Wi-Fi": {"9.9.9.9"}, "Ethernet": nil}}
	return dnsManager{t.TempDir(), f}, f
}
func TestDNSRestoreVerified(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	f.values["New service"] = []string{"8.8.8.8"}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(f.values["Wi-Fi"], []string{"9.9.9.9"}) || len(f.values["Ethernet"]) != 0 || f.values["New service"][0] != "8.8.8.8" {
		t.Fatal(f.values)
	}
	if _, err := os.Stat(dnsBackupPath(d.dir)); !os.IsNotExist(err) {
		t.Fatal("recovery record retained after success", err)
	}
	st, err := os.Stat(dnsReportPath(d.dir))
	if err != nil {
		t.Fatal(err)
	}
	// Windows does not expose Unix permission bits through FileMode.
	if runtime.GOOS != "windows" && st.Mode().Perm() != 0600 {
		t.Fatal(st, err)
	}
}
func TestDNSPreservesExternalChange(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	f.values["Wi-Fi"] = []string{"1.1.1.1"}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	if f.values["Wi-Fi"][0] != "1.1.1.1" {
		t.Fatal("overwrote external DNS")
	}
}
func TestDNSFailuresRemainRetryable(t *testing.T) {
	for _, mode := range []string{"read", "write", "verify"} {
		t.Run(mode, func(t *testing.T) {
			d, f := fixtureDNS(t)
			if err := d.apply("127.0.0.1"); err != nil {
				t.Fatal(err)
			}
			switch mode {
			case "read":
				f.readFail = "Wi-Fi"
			case "write":
				f.writeFail = "Wi-Fi"
			case "verify":
				f.noPersist = "Wi-Fi"
			}
			if err := d.restore(); err == nil {
				t.Fatal("failure not reported")
			}
			if _, err := os.Stat(dnsBackupPath(d.dir)); err != nil {
				t.Fatal("lost pending recovery record", err)
			}
			f.readFail = ""
			f.writeFail = ""
			f.noPersist = ""
			if err := d.restore(); err != nil {
				t.Fatal(err)
			}
			if f.values["Wi-Fi"][0] != "9.9.9.9" {
				t.Fatal(f.values)
			}
		})
	}
}
func TestDNSReadFailureIsNotDHCP(t *testing.T) {
	d, f := fixtureDNS(t)
	f.readFail = "Wi-Fi"
	if err := d.apply("127.0.0.1"); err == nil {
		t.Fatal("read failure ignored")
	}
	if len(f.writes) != 0 {
		t.Fatal("changed DNS without a complete backup")
	}
}
func TestDNSApplyFailureCanRollback(t *testing.T) {
	d, f := fixtureDNS(t)
	f.writeFail = "Wi-Fi"
	if err := d.apply("127.0.0.1"); err == nil {
		t.Fatal("write failure ignored")
	}
	f.writeFail = ""
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	if len(f.values["Ethernet"]) != 0 {
		t.Fatal("DHCP not restored")
	}
}
func TestDNSCorruptRecordNotDestroyed(t *testing.T) {
	d, f := fixtureDNS(t)
	p := dnsBackupPath(d.dir)
	if err := os.WriteFile(p, []byte("{broken"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := d.restore(); err == nil {
		t.Fatal("corrupt record ignored")
	}
	if err := d.apply("127.0.0.1"); err == nil {
		t.Fatal("corrupt record overwritten")
	}
	if len(f.writes) != 0 {
		t.Fatal("mutated DNS")
	}
	b, _ := os.ReadFile(p)
	if string(b) != "{broken" {
		t.Fatal("lost record")
	}
}
func TestDNSLegacyRecovery(t *testing.T) {
	d, f := fixtureDNS(t)
	f.values["Wi-Fi"] = []string{"127.0.0.1"}
	if err := os.WriteFile(dnsBackupPath(d.dir), []byte(`{"Wi-Fi":["9.9.9.9"]}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	if f.values["Wi-Fi"][0] != "9.9.9.9" {
		t.Fatal(f.values)
	}
}
func TestDNSReloadDoesNotReclaimExternalSetting(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	f.values["Wi-Fi"] = []string{"1.1.1.1"}
	if err := d.apply("127.0.0.1"); err == nil {
		t.Fatal("external change not reported")
	}
	if f.values["Wi-Fi"][0] != "1.1.1.1" {
		t.Fatal("reclaimed external setting")
	}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
}

func TestDNSPartialRecoveryDoesNotReclaimExternalOnRetry(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	f.values["Wi-Fi"] = []string{"1.1.1.1"}
	f.writeFail = "Ethernet"
	if err := d.restore(); err == nil {
		t.Fatal("restore failure ignored")
	}
	// A later coincidental value does not let a retry reclaim the service.
	f.values["Wi-Fi"] = []string{"127.0.0.1"}
	f.writeFail = ""
	before := len(f.writes)
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	for _, svc := range f.writes[before:] {
		if svc == "Wi-Fi" {
			t.Fatal("reclaimed externally modified DNS on retry")
		}
	}
}

func TestDNSMalformedEntryPreserved(t *testing.T) {
	for _, record := range []string{`{"version":1,"services":{"Wi-Fi":null}}`, `{"version":1,"services":{"Wi-Fi":{"before":[],"installed":[],"status":"pending"}}}`} {
		d, f := fixtureDNS(t)
		if err := os.WriteFile(dnsBackupPath(d.dir), []byte(record), 0600); err != nil {
			t.Fatal(err)
		}
		if err := d.restore(); err == nil {
			t.Fatal("malformed entry accepted")
		}
		if len(f.writes) != 0 {
			t.Fatal("malformed record mutated DNS")
		}
	}
}

func TestDNSPrepareCapturesBeforeCoreStart(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.prepare("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if len(f.writes) != 0 {
		t.Fatal("preparation changed DNS")
	}
	v, err := d.load()
	if err != nil || v.Services["Wi-Fi"].Before[0] != "9.9.9.9" {
		t.Fatal("no original snapshot", err)
	}
	if err := d.prepare("127.0.0.2"); err == nil {
		t.Fatal("changed listener without recovering")
	}
}

func TestDNSApplyAfterPartialRecoveryDoesNotReclaimExternal(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	f.values["Wi-Fi"] = []string{"1.1.1.1"}
	f.writeFail = "Ethernet"
	if err := d.restore(); err == nil {
		t.Fatal("expected partial recovery")
	}
	f.values["Wi-Fi"] = []string{"127.0.0.1"}
	f.writeFail = ""
	if err := d.apply("127.0.0.1"); err == nil {
		t.Fatal("coincidental installed value reclaimed")
	}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	if f.values["Wi-Fi"][0] != "127.0.0.1" {
		t.Fatal("external DNS overwritten")
	}
}

func wantNoBackup(t *testing.T, d dnsManager) {
	t.Helper()
	if _, err := os.Stat(dnsBackupPath(d.dir)); !os.IsNotExist(err) {
		t.Fatal("recovery record retained", err)
	}
}

func dnsReport(t *testing.T, d dnsManager) netaudit.DNSChanges {
	t.Helper()
	b, err := os.ReadFile(dnsReportPath(d.dir))
	if err != nil {
		t.Fatal(err)
	}
	var v netaudit.DNSChanges
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

// #649: a VPN service deleted while enhanced mode ran.
func TestDNSServiceRemovedBeforeRestore(t *testing.T) {
	d, f := fixtureDNS(t)
	f.values["VPN"] = []string{"10.0.0.53"}
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	delete(f.values, "VPN")
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	wantNoBackup(t, d)
	if !slices.Equal(f.values["Wi-Fi"], []string{"9.9.9.9"}) || len(f.values["Ethernet"]) != 0 {
		t.Fatal(f.values)
	}
	if e := dnsReport(t, d).Services["VPN"]; e == nil || e.Status != dnsRemoved || e.Error == "" {
		t.Fatalf("report does not note the removed service: %+v", e)
	}
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
}

// What an older Helper left behind: the other services restored, the removed
// one failed, and the record kept.
func TestDNSLeftoverRecordNamesRemovedService(t *testing.T) {
	const record = `{"version":1,"services":{
		"Wi-Fi":{"before":["9.9.9.9"],"installed":["127.0.0.1"],"status":"restored"},
		"VPN":{"before":null,"installed":["127.0.0.1"],"status":"failed","error":"exit status 4"}}}`
	for _, first := range []string{"restore", "apply"} {
		t.Run(first, func(t *testing.T) {
			d, f := fixtureDNS(t)
			if err := os.WriteFile(dnsBackupPath(d.dir), []byte(record), 0600); err != nil {
				t.Fatal(err)
			}
			if first == "restore" { // the Helper's start
				if err := d.restore(); err != nil {
					t.Fatal(err)
				}
				wantNoBackup(t, d)
			}
			if err := d.apply("127.0.0.1"); err != nil {
				t.Fatal(err)
			}
			if f.values["Wi-Fi"][0] != "127.0.0.1" {
				t.Fatal(f.values)
			}
			if err := d.restore(); err != nil {
				t.Fatal(err)
			}
			wantNoBackup(t, d)
			if f.values["Wi-Fi"][0] != "9.9.9.9" {
				t.Fatal(f.values)
			}
		})
	}
}

// A record naming only removed services is as good as none.
func TestDNSLeftoverRecordOnlyRemovedServices(t *testing.T) {
	d, f := fixtureDNS(t)
	if err := os.WriteFile(dnsBackupPath(d.dir), []byte(`{"version":1,"services":{"VPN":{"before":null,"installed":["127.0.0.2"],"status":"failed"}}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if f.values["Wi-Fi"][0] != "127.0.0.1" || f.values["Ethernet"][0] != "127.0.0.1" {
		t.Fatal(f.values)
	}
}

// Between the record and the write, and while it runs (a reload).
func TestDNSServiceRemovedBeforeApply(t *testing.T) {
	d, f := fixtureDNS(t)
	f.values["VPN"] = nil
	if err := d.prepare("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	delete(f.values, "VPN")
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	delete(f.values, "Ethernet")
	if err := d.apply("127.0.0.1"); err != nil {
		t.Fatal(err)
	}
	if err := d.restore(); err != nil {
		t.Fatal(err)
	}
	wantNoBackup(t, d)
}

// A failure on a service that exists, is only disabled, or cannot be looked
// up is not a removal.
func TestDNSFailureIsNotRemoval(t *testing.T) {
	for _, mode := range []string{"exists", "disabled", "list fails"} {
		t.Run(mode, func(t *testing.T) {
			d, f := fixtureDNS(t)
			if err := d.apply("127.0.0.1"); err != nil {
				t.Fatal(err)
			}
			f.readFail = "Wi-Fi"
			switch mode {
			case "disabled":
				f.disabled = []string{"Wi-Fi"}
			case "list fails":
				f.listFail = true
			}
			if err := d.apply("127.0.0.1"); err == nil {
				t.Fatal("apply: failure not reported")
			}
			if err := d.restore(); err == nil {
				t.Fatal("restore: failure not reported")
			}
			v, err := d.load()
			if err != nil || v.Services["Wi-Fi"] == nil || v.Services["Wi-Fi"].Status != "failed" {
				t.Fatal("lost pending recovery", v, err)
			}
			f.readFail, f.listFail = "", false
			if err := d.restore(); err != nil {
				t.Fatal(err)
			}
			if f.values["Wi-Fi"][0] != "9.9.9.9" {
				t.Fatal(f.values)
			}
		})
	}
}

// Switching network location hides a service without deleting it. When it
// comes back pointing at Linker, it gets its own DNS again.
func TestDNSServiceComesBack(t *testing.T) {
	leave := func(t *testing.T) (dnsManager, *testDNS) {
		d, f := fixtureDNS(t)
		if err := d.apply("127.0.0.1"); err != nil {
			t.Fatal(err)
		}
		delete(f.values, "Wi-Fi")
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		return d, f
	}
	gone := func(t *testing.T, d dnsManager) {
		t.Helper()
		if _, err := os.Stat(dnsRemovedPath(d.dir)); !os.IsNotExist(err) {
			t.Fatal("still set aside", err)
		}
	}
	t.Run("before the Helper starts", func(t *testing.T) {
		d, f := leave(t)
		f.values["Wi-Fi"] = []string{"127.0.0.1"}
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		if f.values["Wi-Fi"][0] != "9.9.9.9" {
			t.Fatal(f.values)
		}
		gone(t, d)
	})
	t.Run("before enhanced mode starts", func(t *testing.T) {
		d, f := leave(t)
		f.values["Wi-Fi"] = []string{"127.0.0.1"}
		if err := d.apply("127.0.0.1"); err != nil {
			t.Fatal(err)
		}
		gone(t, d)
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		if f.values["Wi-Fi"][0] != "9.9.9.9" {
			t.Fatal(f.values)
		}
	})
	t.Run("with another DNS", func(t *testing.T) {
		d, f := leave(t)
		f.values["Wi-Fi"] = []string{"1.1.1.1"}
		if err := d.apply("127.0.0.1"); err != nil {
			t.Fatal(err)
		}
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		if f.values["Wi-Fi"][0] != "1.1.1.1" {
			t.Fatal("old DNS brought back", f.values)
		}
	})
	t.Run("write fails", func(t *testing.T) {
		d, f := leave(t)
		f.values["Wi-Fi"] = []string{"127.0.0.1"}
		f.writeFail = "Wi-Fi"
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		f.writeFail = ""
		if err := d.restore(); err != nil {
			t.Fatal(err)
		}
		if f.values["Wi-Fi"][0] != "9.9.9.9" {
			t.Fatal("not retried", f.values)
		}
	})
}

func TestParseNetworkServices(t *testing.T) {
	enabled, known := parseNetworkServices("An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n*Thunderbolt Bridge\nTest VPN\n")
	if !slices.Equal(enabled, []string{"Wi-Fi", "Test VPN"}) || !slices.Equal(known, []string{"Wi-Fi", "Thunderbolt Bridge", "Test VPN"}) {
		t.Fatal(enabled, known)
	}
}
