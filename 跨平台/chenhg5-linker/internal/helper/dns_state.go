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
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/netaudit"
)

// dnsSystem distinguishes a failed read from a successful DHCP/automatic read.
type dnsSystem interface {
	// Services lists the enabled services of the current network location.
	Services() ([]string, error)
	// Known lists that location's disabled services as well.
	Known() ([]string, error)
	Read(string) ([]string, error)
	Write(string, []string) error
}
type dnsManager struct {
	dir string
	sys dnsSystem
}

func dnsBackupPath(dir string) string { return filepath.Join(dir, "dns-backup.json") }
func dnsReportPath(dir string) string { return filepath.Join(dir, "dns-report.json") }

// dnsRemovedPath keeps the original DNS of services that were gone when it
// was time to restore them. A service of another network location is not
// deleted: it comes back, still pointing at Linker, when the user switches
// back.
func dnsRemovedPath(dir string) string { return filepath.Join(dir, "dns-removed.json") }

// dnsRemoved marks a recorded service macOS no longer has. It appears only in
// the report: the recovery record drops the service.
const dnsRemoved = "removed"

// parseNetworkServices reads `networksetup -listallnetworkservices`: a line
// of explanation, then a name per line, disabled ones marked with "*".
func parseNetworkServices(out string) (enabled, known []string) {
	for i, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if i == 0 || line == "" {
			continue
		}
		name, disabled := strings.CutPrefix(line, "*")
		known = append(known, strings.TrimSpace(name))
		if !disabled {
			enabled = append(enabled, line)
		}
	}
	return enabled, known
}

// gone reports whether svc no longer exists. Only a successful, non-empty
// list that lacks it says so; any doubt keeps the service to be retried.
func (d dnsManager) gone(svc string) bool {
	known, err := d.sys.Known()
	return err == nil && len(known) > 0 && !slices.Contains(known, svc)
}

// dropRemoved marks an entry whose service is gone, after setting aside the
// DNS it had, unless someone else had changed it or it was already restored.
func (d dnsManager) dropRemoved(svc string, e *netaudit.DNSEntry) error {
	if e.Status != "external_change" && e.Status != "restored" {
		aside := d.setAside()
		aside[svc] = &netaudit.DNSEntry{Before: e.Before, Installed: e.Installed, Status: "pending"}
		if err := d.saveAside(aside); err != nil {
			return fmt.Errorf("DNS service %q was removed; keep its original DNS: %w", svc, err)
		}
	}
	e.Status = dnsRemoved
	e.Error = "the network service no longer exists; nothing to restore"
	return nil
}

// setAside reads the services set aside by dropRemoved. An unreadable record
// counts as empty: it must never keep enhanced mode from starting.
func (d dnsManager) setAside() map[string]*netaudit.DNSEntry {
	b, err := os.ReadFile(dnsRemovedPath(d.dir))
	var v netaudit.DNSChanges
	if err != nil || json.Unmarshal(b, &v) != nil || v.Services == nil || validateDNSRecord(&v) != nil {
		return map[string]*netaudit.DNSEntry{}
	}
	return v.Services
}
func (d dnsManager) saveAside(services map[string]*netaudit.DNSEntry) error {
	if len(services) == 0 {
		if err := os.Remove(dnsRemovedPath(d.dir)); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	return savePrivate(dnsRemovedPath(d.dir), &netaudit.DNSChanges{Version: 1, At: time.Now().UTC(), Services: services})
}

// restoreReturned gives services set aside earlier their DNS back once they
// exist again and still point at Linker. What fails stays set aside. A service
// in the recovery record is that record's to restore: what was set aside for
// it is out of date.
func (d dnsManager) restoreReturned(recorded map[string]*netaudit.DNSEntry) {
	aside := d.setAside()
	if len(aside) == 0 {
		return
	}
	known, err := d.sys.Known()
	if err != nil {
		return
	}
	changed := false
	for svc, e := range aside {
		if recorded[svc] != nil {
			delete(aside, svc)
			changed = true
			continue
		}
		if !slices.Contains(known, svc) {
			continue
		}
		cur, err := d.sys.Read(svc)
		if err != nil {
			continue
		}
		if slices.Equal(cur, e.Installed) && !slices.Equal(cur, e.Before) {
			if d.write(svc, e.Before) != nil {
				continue
			}
		}
		delete(aside, svc)
		changed = true
	}
	if changed {
		_ = d.saveAside(aside)
	}
}

// write changes a service's DNS and reads it back.
func (d dnsManager) write(svc string, ips []string) error {
	if err := d.sys.Write(svc, ips); err != nil {
		return err
	}
	cur, err := d.sys.Read(svc)
	if err == nil && !slices.Equal(cur, ips) {
		err = errors.New("DNS write did not persist")
	}
	return err
}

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
	pending := &netaudit.DNSChanges{Version: v.Version, At: v.At, Services: map[string]*netaudit.DNSEntry{}}
	for svc, e := range v.Services {
		if e.Status != dnsRemoved {
			pending.Services[svc] = e
		}
	}
	if err := savePrivate(dnsBackupPath(d.dir), pending); err != nil {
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
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	fresh := err != nil
	if !fresh {
		// A record left by an earlier session may name services removed
		// since. When nothing else is in it, it is as good as none.
		known, e := d.sys.Known()
		for _, svc := range dnsKeys(v) {
			if e != nil || len(known) == 0 || slices.Contains(known, svc) {
				continue
			}
			if _, e := d.sys.Read(svc); e == nil {
				continue // not listed, but it answers: keep it
			}
			if e := d.dropRemoved(svc, v.Services[svc]); e != nil {
				return e
			}
			delete(v.Services, svc)
		}
		fresh = len(v.Services) == 0
	}
	if fresh {
		svcs, e := d.sys.Services()
		if e != nil {
			return e
		}
		aside := d.setAside()
		v = &netaudit.DNSChanges{Version: 1, Services: map[string]*netaudit.DNSEntry{}}
		for _, svc := range svcs {
			before, e := d.sys.Read(svc)
			if e != nil {
				if d.gone(svc) {
					continue // removed since it was listed
				}
				return fmt.Errorf("read DNS before change: %w", e)
			}
			// Back after it was set aside, and still pointing at Linker:
			// what it had before that is its original DNS.
			if old := aside[svc]; old != nil && slices.Equal(before, old.Installed) {
				before = old.Before
			}
			v.Services[svc] = &netaudit.DNSEntry{Before: before, Installed: []string{addr}, Status: "pending"}
		}
		if len(v.Services) == 0 {
			return errors.New("no network services could be inspected")
		}
	}

	for _, entry := range v.Services {
		if !slices.Equal(entry.Installed, []string{addr}) {
			return errors.New("DNS listener changed; stop and recover the previous session first")
		}
	}
	if err := d.save(v); err != nil {
		return err
	}
	if fresh {
		d.restoreReturned(v.Services) // the record has them now
	}
	return nil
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
		case rerr != nil && d.gone(svc):
			if err = d.dropRemoved(svc, e); err != nil {
				errs = append(errs, err)
			}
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
			if rerr = d.write(svc, e.Installed); rerr != nil && d.gone(svc) {
				if err = d.dropRemoved(svc, e); err != nil {
					errs = append(errs, err)
				}
			} else if rerr != nil {
				e.Status = "failed"
				e.Error = rerr.Error()
			} else {
				e.Status = "applied"
				e.Error = ""
			}
		}
		if e.Error != "" && e.Status != dnsRemoved {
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
		d.restoreReturned(nil)
		return nil
	}
	if err != nil {
		return err
	}
	d.restoreReturned(v.Services)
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
			if rerr = d.write(svc, e.Before); rerr != nil {
				e.Status = "failed"
				e.Error = rerr.Error()
			} else {
				e.Status = "restored"
				e.Error = ""
			}
		}
		// A removed service has no DNS to restore and must not hold up the
		// others. Any other failure stays pending.
		if e.Status == "failed" && d.gone(svc) {
			if err := d.dropRemoved(svc, e); err != nil {
				errs = append(errs, err)
			}
		} else if e.Status == "failed" {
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
