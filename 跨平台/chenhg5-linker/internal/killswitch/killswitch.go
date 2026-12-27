// Package killswitch keeps traffic from leaving outside Linker in enhanced
// mode, even while the core is not running: a crash, or the computer
// starting before Linker. It runs where the core runs with administrator
// rights (the Helper on macOS and Linux) and leaves the firewall rules in
// the kernel, so they hold when that process dies.
//
// While the block is armed, these pass: loopback, the local network (DHCP
// and DNS to the router included), Linker's TUN while it exists, and
// Linker itself (the core, whose DIRECT and node connections leave by the
// physical interface). DNS (port 53) is Linker's alone where the system can
// tell: other apps keep the local network but not its DNS. Everything else
// is dropped. A Wi-Fi sign-in page cannot open while the block holds.
package killswitch

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// LocalV4 and LocalV6 are the destinations that stay reachable while the
// block holds: private, link-local, shared (CGNAT) and multicast ranges.
var (
	LocalV4 = []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10", "224.0.0.0/4", "255.255.255.255/32"}
	LocalV6 = []string{"fe80::/10", "fc00::/7", "ff00::/8"}
)

// Plan is what a firewall is asked to hold.
type Plan struct {
	// TUN is the name of Linker's interface while the core runs; "" when
	// it does not.
	TUN string
	// Self says how the firewall knows Linker's own traffic; see Self.
	Self Self
	// CoreUp: the core runs or is starting. Where Linker is known only by
	// its user (macOS: root), that user is limited to the local network and
	// DNS while the core is down; with it up, not at all (its DIRECT traffic
	// goes anywhere; apps go through the TUN).
	CoreUp bool
}

// Self names Linker's own traffic. On Linux it is the Helper's systemd
// cgroup when it has one (CgroupPath, CgroupLevel), else UID; on macOS UID.
type Self struct {
	UID         int
	CgroupPath  string // e.g. system.slice/dev.linker.helper.service
	CgroupLevel int
}

// Firewall holds or lifts the block.
type Firewall interface {
	Apply(Plan) error
	Clear() error
}

// ErrUnsupported: this system has no firewall Linker can use for it.
var ErrUnsupported = errors.New("the kill switch is not available on this system")

// state is kept in the Helper's folder, so a restarted Helper (after a
// crash, or at boot) holds the block again before anything else.
type state struct {
	Armed bool `json:"armed"`
}

// Manager arms and lifts the block and remembers it across restarts. A nil
// Manager has no block: Set refuses, the rest do nothing.
type Manager struct {
	dir  string
	fw   Firewall
	self Self

	// startLimit bounds Starting: a start that has not settled by then
	// is taken as failed, and the block holds again.
	startLimit time.Duration

	mu       sync.Mutex
	st       state
	up       bool
	tun      string
	starting uint64 // the Starting call not yet settled, 0 when none
	starts   uint64
}

// StartLimit is how long Starting lets Linker's own traffic through
// before the core reports it runs.
const StartLimit = 60 * time.Second

// New returns a Manager keeping its state in dir (the Helper's folder).
func New(dir string, fw Firewall, self Self) *Manager {
	return &Manager{dir: dir, fw: fw, self: self, startLimit: StartLimit}
}

func (m *Manager) path() string { return filepath.Join(m.dir, "kill-switch.json") }

func (m *Manager) load() (state, error) {
	var st state
	b, err := os.ReadFile(m.path())
	if errors.Is(err, os.ErrNotExist) {
		return st, nil
	}
	if err != nil {
		return st, err
	}
	if err := json.Unmarshal(b, &st); err != nil {
		return state{Armed: true}, fmt.Errorf("kill switch state: %v", err) // unreadable: keep blocking
	}
	return st, nil
}

func (m *Manager) save(st state) error {
	if !st.Armed {
		if err := os.Remove(m.path()); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	b, _ := json.Marshal(st)
	tmp := m.path() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, m.path())
}

// Restore holds the block again if it was armed when the last Helper
// ended. Call it when the Helper starts, before the core can.
func (m *Manager) Restore() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	st, err := m.load()
	m.st = st
	if !st.Armed {
		return err
	}
	if aerr := m.apply(); aerr != nil {
		return errors.Join(err, aerr)
	}
	return err
}

// Armed reports whether the block is armed.
func (m *Manager) Armed() bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.st.Armed
}

// Set arms (on) or lifts (off) the block.
func (m *Manager) Set(on bool) error {
	if m == nil {
		return ErrUnsupported
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if !on {
		err := m.fw.Clear()
		if err != nil {
			return err
		}
		m.st = state{}
		return m.save(m.st)
	}
	m.st.Armed = true
	if err := m.save(m.st); err != nil {
		return err
	}
	return m.apply()
}

// Follow says whether the core is up (running, or starting: up with no
// TUN yet) and which interface is its TUN ("" when none). An armed block
// lets the TUN through, and Linker's own traffic everywhere while up.
func (m *Manager) Follow(up bool, tun string) error {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.starting = 0
	return m.followLocked(up, tun)
}

func (m *Manager) followLocked(up bool, tun string) error {
	if !up {
		tun = ""
	}
	if m.up == up && m.tun == tun {
		return nil
	}
	m.up, m.tun = up, tun
	if !m.st.Armed {
		return nil
	}
	return m.apply()
}

// Starting says the core is about to start: Linker's own traffic is let
// through (a start may connect out) before its TUN is known. Follow or
// Settled ends it; if neither comes within the start limit, the block
// holds again as if the start had failed.
func (m *Manager) Starting() error {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.starts++
	id := m.starts
	m.starting = id
	time.AfterFunc(m.startLimit, func() { m.startTimedOut(id) })
	return m.followLocked(true, m.tun)
}

// Settled ends Starting with nothing changed: a start that failed while
// the core that ran before it still runs.
func (m *Manager) Settled() {
	if m == nil {
		return
	}
	m.mu.Lock()
	m.starting = 0
	m.mu.Unlock()
}

func (m *Manager) startTimedOut(id uint64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.starting != id {
		return
	}
	m.starting = 0
	log.Printf("linker helper: kill switch: the core did not start within %v; blocking again", m.startLimit)
	if err := m.followLocked(false, ""); err != nil {
		log.Printf("linker helper: kill switch: %v", err)
	}
}

func (m *Manager) apply() error {
	return m.fw.Apply(Plan{TUN: m.tun, Self: m.self, CoreUp: m.up})
}

// Lift clears the block of the Helper whose folder is dir, if it is armed:
// for uninstalling the Helper, after which nothing else could.
func Lift(dir string) error {
	m := New(dir, System(dir), Self{})
	st, _ := m.load() // unreadable reads as armed: clear it
	if !st.Armed {
		return nil
	}
	m.st = st
	return m.Set(false)
}
