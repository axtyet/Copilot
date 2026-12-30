package singbox

import (
	"context"
	"os/exec"
	"time"

	"github.com/sagernet/sing-box/option"
)

// startKeepHostDNS runs keepHostDNS in the background where it is needed,
// until ctx ends with the box.
func startKeepHostDNS(ctx context.Context, opts option.Options) {
	addr := lanOnlyTUN(opts)
	if !addr.IsValid() {
		return
	}
	path, err := exec.LookPath("resolvectl")
	if err != nil {
		return // no systemd-resolved (OpenWrt)
	}
	go keepHostDNS(ctx, func(ctx context.Context, args ...string) (string, error) {
		ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, path, args...).Output()
		return string(out), err
	}, addr, interfaceWith)
}
