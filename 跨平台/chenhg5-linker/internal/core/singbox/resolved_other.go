//go:build !linux

package singbox

import (
	"context"

	"github.com/sagernet/sing-box/option"
)

func startKeepHostDNS(context.Context, option.Options) {}
