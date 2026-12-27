package sysproxy

import (
	"errors"
	"net"
	"strconv"
	"strings"
)

// networkSetup is the macOS proxy settings, changed with networksetup.
// run runs it with args and returns its output; tests replace it.
type networkSetup struct {
	run func(args ...string) (string, error)
}

// proxyKinds are the settings Linker changes: networksetup's names for
// HTTP, HTTPS and SOCKS.
var proxyKinds = []string{"webproxy", "securewebproxy", "socksfirewallproxy"}

// adminRequired: networksetup refused because the change needs an
// administrator (a standard account, or System Settings › Privacy &
// Security › Advanced asks for one). It then exits with status 14 and
// says "Command requires admin privileges".
func adminRequired(exitCode int, out string) bool {
	return exitCode == 14 || strings.Contains(strings.ToLower(out), "requires admin privileges")
}

// services returns enabled network services (lines starting with * are disabled).
func (n networkSetup) services() ([]string, error) {
	out, err := n.run("-listallnetworkservices")
	if err != nil {
		return nil, err
	}
	var svcs []string
	for i, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if i == 0 || line == "" || strings.HasPrefix(line, "*") {
			continue // first line is an explanatory header
		}
		svcs = append(svcs, line)
	}
	return svcs, nil
}

func (n networkSetup) enable(host string, port int) error {
	svcs, err := n.services()
	if err != nil {
		return err
	}
	p := strconv.Itoa(port)
	var bypass []string
	for _, b := range Bypass {
		if b != "<local>" {
			bypass = append(bypass, b)
		}
	}
	for _, s := range svcs {
		for _, kind := range proxyKinds {
			if _, err := n.run("-set"+kind, s, host, p); err != nil {
				return err
			}
		}
		if _, err := n.run(append([]string{"-setproxybypassdomains", s}, bypass...)...); err != nil {
			return err
		}
	}
	return nil
}

func (n networkSetup) disable() error {
	svcs, err := n.services()
	if err != nil {
		return err
	}
	for _, s := range svcs {
		for _, kind := range proxyKinds {
			if _, err := n.run("-set"+kind+"state", s, "off"); err != nil {
				return err
			}
		}
	}
	return nil
}

// disableAt turns off only the settings that point at one of servers
// (host:port); any other proxy stays. It goes on past a failure, so one
// service cannot keep the others on.
func (n networkSetup) disableAt(servers ...string) error {
	svcs, err := n.services()
	if err != nil {
		return err
	}
	var errs []error
	for _, s := range svcs {
		for _, kind := range proxyKinds {
			on, server, err := n.read(kind, s)
			if err != nil {
				errs = append(errs, err)
				continue
			}
			if !on || !sameAny(server, servers) {
				continue
			}
			if _, err := n.run("-set"+kind+"state", s, "off"); err != nil {
				errs = append(errs, err)
			}
		}
	}
	return errors.Join(errs...)
}

func sameAny(server string, servers []string) bool {
	for _, x := range servers {
		if server == x {
			return true
		}
	}
	return false
}

// read is one proxy setting of service s: whether it is on, and its
// host:port.
func (n networkSetup) read(kind, s string) (on bool, server string, err error) {
	out, err := n.run("-get"+kind, s)
	if err != nil {
		return false, "", err
	}
	var host, port string
	for _, line := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		switch strings.TrimSpace(k) {
		case "Enabled":
			on = strings.TrimSpace(v) == "Yes"
		case "Server":
			host = strings.TrimSpace(v)
		case "Port":
			port = strings.TrimSpace(v)
		}
	}
	return on, net.JoinHostPort(host, port), nil
}

func (n networkSetup) get() (Status, error) {
	svcs, err := n.services()
	if err != nil {
		return Status{}, err
	}
	st := Status{}
	for _, s := range svcs {
		on, server, err := n.read("webproxy", s)
		if err != nil || !on {
			continue
		}
		st.Enabled = true
		st.Server = server
		st.Services = append(st.Services, s)
	}
	return st, nil
}
