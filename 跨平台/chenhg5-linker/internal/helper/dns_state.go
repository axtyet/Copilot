package helper

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"time"

	"github.com/chenhg5/linker/internal/netaudit"
)

// dnsSystem distinguishes a failed read from a successful DHCP/automatic read.
type dnsSystem interface {
	Services() ([]string, error)
	Read(string) ([]string, error)
	Write(string, []string) error
}
type dnsManager struct {
	dir string
	sys dnsSystem
}

func dnsBackupPath(dir string) string { return filepath.Join(dir, "dns-backup.json") }
func dnsReportPath(dir string) string { return filepath.Join(dir, "dns-report.json") }

// savePrivate replaces a record atomically; a failed write never truncates it.
func savePrivate(path string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".network-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(0o600); err == nil {
		_, err = f.Write(b)
	}
	if err == nil {
		err = f.Sync()
	}
	cerr := f.Close()
	if err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
func (d dnsManager) load() (*netaudit.DNSChanges, error) {
	b, err := os.ReadFile(dnsBackupPath(d.dir))
	if err != nil {
		return nil, err
	}
	var v netaudit.DNSChanges
	if err = json.Unmarshal(b, &v); err == nil && v.Version == 1 && v.Services != nil {
		return &v, validateDNSRecord(&v)
	}
	// Upgrade the old map format. The previous helper installed loopback DNS.
	var old map[string][]string
	if err = json.Unmarshal(b, &old); err != nil || old == nil {
		return nil, errors.New("invalid DNS recovery record; leaving settings and record untouched")
	}
	v = netaudit.DNSChanges{Version: 1, Services: map[string]*netaudit.DNSEntry{}}
	for svc, before := range old {
		v.Services[svc] = &netaudit.DNSEntry{Before: before, Installed: []string{"127.0.0.1"}, Status: "pending"}
	}
	return &v, validateDNSRecord(&v)
}
func (d dnsManager) save(v *netaudit.DNSChanges) error {
	v.At = time.Now().UTC()
	if err := savePrivate(dnsBackupPath(d.dir), v); err != nil {
		return err
	}
	return savePrivate(dnsReportPath(d.dir), v)
}
func dnsKeys(v *netaudit.DNSChanges) []string {
	keys := make([]string, 0, len(v.Services))
	for k := range v.Services {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
func (d dnsManager) prepare(addr string) error {
	v, err := d.load()
	if errors.Is(err, os.ErrNotExist) {
		svcs, e := d.sys.Services()
		if e != nil {
			return e
		}
		if len(svcs) == 0 {
			return errors.New("no network services could be inspected")
		}
		v = &netaudit.DNSChanges{Version: 1, Services: map[string]*netaudit.DNSEntry{}}
		for _, svc := range svcs {
			before, e := d.sys.Read(svc)
			if e != nil {
				return fmt.Errorf("read DNS before change: %w", e)
			}
			v.Services[svc] = &netaudit.DNSEntry{Before: before, Installed: []string{addr}, Status: "pending"}
		}
	} else if err != nil {
		return err
	}

	for _, entry := range v.Services {
		if !slices.Equal(entry.Installed, []string{addr}) {
			return errors.New("DNS listener changed; stop and recover the previous session first")
		}
	}
	return d.save(v)
}
func (d dnsManager) apply(addr string) error {
	if err := d.prepare(addr); err != nil {
		return err
	}
	v, err := d.load()
	if err != nil {
		return err
	}
	// Journal every planned write before performing any of them.
	if err = d.save(v); err != nil {
		return fmt.Errorf("save DNS recovery record: %w", err)
	}
	var errs []error
	for _, svc := range dnsKeys(v) {
		e := v.Services[svc]
		cur, rerr := d.sys.Read(svc)
		switch {
		case e.Status == "external_change":
			e.Error = "DNS changed outside Linker; not overwritten"
		case e.Status == "restored" && rerr == nil && !slices.Equal(cur, e.Before):
			e.Status = "external_change"
			e.Error = "restored DNS changed outside Linker; not overwritten"
		case rerr != nil:
			e.Status = "failed"
			e.Error = rerr.Error()
		case slices.Equal(cur, e.Installed):
			e.Status = "applied"
			e.Error = ""
		case e.Status == "applied" || e.Status == "external_change" || !slices.Equal(cur, e.Before):
			e.Status = "external_change"
			e.Error = "DNS changed outside Linker; not overwritten"
		default:
			e.Installed = []string{addr}
			if rerr = d.sys.Write(svc, e.Installed); rerr == nil {
				cur, rerr = d.sys.Read(svc)
				if rerr == nil && !slices.Equal(cur, e.Installed) {
					rerr = errors.New("DNS write did not persist")
				}
			}
			if rerr != nil {
				e.Status = "failed"
				e.Error = rerr.Error()
			} else {
				e.Status = "applied"
				e.Error = ""
			}
		}
		if e.Error != "" {
			errs = append(errs, fmt.Errorf("DNS service %q: %s", svc, e.Error))
		}
		if err = d.save(v); err != nil {
			return errors.Join(append(errs, err)...)
		}
	}
	return errors.Join(errs...)
}
func (d dnsManager) restore() error {
	v, err := d.load()
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var errs []error
	for _, svc := range dnsKeys(v) {
		e := v.Services[svc]
		// A previous external modification must never be claimed on a later retry.
		if e.Status == "external_change" || e.Status == "restored" {
			continue
		}
		cur, rerr := d.sys.Read(svc)
		switch {
		case rerr != nil:
			e.Status = "failed"
			e.Error = rerr.Error()
		case slices.Equal(cur, e.Before):
			e.Status = "restored"
			e.Error = ""
		case !slices.Equal(cur, e.Installed):
			e.Status = "external_change"
			e.Error = "preserved DNS changed outside Linker"
		default:
			if rerr = d.sys.Write(svc, e.Before); rerr == nil {
				cur, rerr = d.sys.Read(svc)
				if rerr == nil && !slices.Equal(cur, e.Before) {
					rerr = errors.New("DNS restore did not persist")
				}
			}
			if rerr != nil {
				e.Status = "failed"
				e.Error = rerr.Error()
			} else {
				e.Status = "restored"
				e.Error = ""
			}
		}
		if e.Status == "failed" {
			errs = append(errs, fmt.Errorf("restore DNS service %q: %s", svc, e.Error))
		}
	}
	// Keep the pending record on any failure, including a report write failure.
	if err = d.save(v); err != nil {
		return errors.Join(append(errs, err)...)
	}
	if len(errs) > 0 {
		return errors.Join(errs...)
	}
	return os.Remove(dnsBackupPath(d.dir))
}

func validateDNSRecord(v *netaudit.DNSChanges) error {
	for name, e := range v.Services {
		if name == "" || e == nil || len(e.Installed) != 1 {
			return errors.New("invalid DNS recovery entry; record preserved")
		}
		a, err := netip.ParseAddr(e.Installed[0])
		if err != nil || !a.IsLoopback() || !a.Is4() {
			return errors.New("invalid installed DNS in recovery entry")
		}
		for _, s := range e.Before {
			if _, err := netip.ParseAddr(s); err != nil {
				return errors.New("invalid original DNS in recovery entry")
			}
		}
		switch e.Status {
		case "pending", "applied", "restored", "external_change", "failed":
		default:
			return errors.New("invalid DNS recovery status")
		}
	}
	return nil
}
