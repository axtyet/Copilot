package killswitch

import (
	"fmt"
	"regexp"
	"strings"
)

// NFTTable is the nftables table that holds the block on Linux for the
// Helper whose folder is named label (each Helper has its own).
func NFTTable(label string) string { return "linker_killswitch_" + clean(label) }

// PFAnchor is the pf anchor that holds the block on macOS for the Helper
// whose folder is named label. The system's pf.conf evaluates every anchor
// under com.apple/.
func PFAnchor(label string) string { return "com.apple/linker.killswitch." + clean(label) }

func clean(label string) string {
	b := []byte(label)
	for i, c := range b {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			b[i] = '_'
		}
	}
	return string(b)
}

var ifaceName = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,15}$`)

func validIface(name string) error {
	if name != "" && !ifaceName.MatchString(name) {
		return fmt.Errorf("kill switch: bad interface name %q", name)
	}
	return nil
}

// NFT is the nftables ruleset for p: one table, replaced as a whole.
func NFT(table string, p Plan) (string, error) {
	if err := validIface(p.TUN); err != nil {
		return "", err
	}
	var b strings.Builder
	// Declaring the table first makes the delete below valid when it does
	// not exist yet, so the whole file replaces the table atomically.
	fmt.Fprintf(&b, "table inet %s {}\ndelete table inet %s\n", table, table)
	fmt.Fprintf(&b, "table inet %s {\n\tchain output {\n\t\ttype filter hook output priority 0; policy drop;\n", table)
	b.WriteString("\t\toifname \"lo\" accept\n")
	if p.TUN != "" {
		fmt.Fprintf(&b, "\t\toifname %q accept\n", p.TUN)
	}
	if p.Self.CgroupPath != "" {
		fmt.Fprintf(&b, "\t\tsocket cgroupv2 level %d %q accept\n", p.Self.CgroupLevel, p.Self.CgroupPath)
	} else {
		fmt.Fprintf(&b, "\t\tmeta skuid %d accept\n", p.Self.UID)
	}
	// DNS is Linker's alone: other apps keep the local network, not its DNS.
	b.WriteString("\t\tmeta l4proto { tcp, udp } th dport 53 drop\n")
	fmt.Fprintf(&b, "\t\tip daddr { %s } accept\n", strings.Join(LocalV4, ", "))
	fmt.Fprintf(&b, "\t\tip6 daddr { %s } accept\n", strings.Join(LocalV6, ", "))
	b.WriteString("\t\tudp sport 68 udp dport 67 accept\n")
	b.WriteString("\t\tudp sport 546 udp dport 547 accept\n")
	b.WriteString("\t}\n}\n")
	return b.String(), nil
}

// PF is the pf ruleset for p, loaded into PFAnchor.
func PF(p Plan) (string, error) {
	if err := validIface(p.TUN); err != nil {
		return "", err
	}
	var b strings.Builder
	b.WriteString("block drop out all\n")
	b.WriteString("pass out quick on lo0 all\n")
	if p.TUN != "" {
		fmt.Fprintf(&b, "pass out quick on %s all\n", p.TUN)
	}
	if p.CoreUp {
		// The core runs or starts: its DIRECT traffic goes anywhere.
		fmt.Fprintf(&b, "pass out quick proto { tcp, udp } all user %d\n", p.Self.UID)
	}
	// DNS is Linker's alone: other apps keep the local network, not its DNS.
	fmt.Fprintf(&b, "pass out quick proto { tcp, udp } to any port 53 user %d\n", p.Self.UID)
	b.WriteString("block drop out quick proto { tcp, udp } to any port 53\n")
	fmt.Fprintf(&b, "pass out quick inet to { %s }\n", strings.Join(LocalV4, ", "))
	fmt.Fprintf(&b, "pass out quick inet6 to { %s }\n", strings.Join(LocalV6, ", "))
	b.WriteString("pass out quick inet proto udp from port 68 to port 67\n")
	b.WriteString("pass out quick inet6 proto udp from port 546 to port 547\n")
	return b.String(), nil
}
