package singbox

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"

	"github.com/sagernet/sing-box/option"
)

// startOneWay writes the table (oneWay) in router mode and returns what
// removes it again. Without the table router mode works as before it
// existed, so a failure is a line in the log, nothing more.
func startOneWay(opts option.Options, warnf func(string)) (stop func()) {
	w, ok := oneWayOf(opts)
	if !ok {
		return func() {}
	}
	rules, err := w.rules()
	if err == nil {
		err = nft(rules)
	}
	if err != nil {
		warnf(fmt.Sprintf("router mode: could not write the nftables table %s: %v. If another router forwards ports to a LAN server that uses this computer as its gateway, those connections will be reset", oneWayTable, err))
		return func() {}
	}
	return func() {
		if err := nft("delete table inet " + oneWayTable + "\n"); err != nil {
			warnf(fmt.Sprintf("router mode: could not remove the nftables table %s: %v", oneWayTable, err))
		}
	}
}

// nft has the nft command read the rules: all of them apply, or none.
func nft(rules string) error {
	path := ""
	for _, name := range []string{"nft", "/usr/sbin/nft", "/sbin/nft"} {
		if p, err := exec.LookPath(name); err == nil {
			path = p
			break
		}
	}
	if path == "" {
		return errors.New("the nft command is not installed (package nftables)")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// As an argument: "nft -f -" opens /dev/stdin, which small systems may
	// not have.
	out, err := exec.CommandContext(ctx, path, rules).CombinedOutput()
	if err != nil {
		if line, _, _ := strings.Cut(strings.TrimSpace(string(out)), "\n"); line != "" {
			return fmt.Errorf("%w: %s", err, line)
		}
	}
	return err
}
