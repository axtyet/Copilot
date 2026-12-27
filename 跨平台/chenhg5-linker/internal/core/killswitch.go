package core

import (
	"context"
	"errors"
)

// KillSwitchState is where the kill switch stands.
type KillSwitchState struct {
	Armed bool `json:"armed"`
	// Blocking: armed while no core runs, so only the local network and
	// Linker itself get out.
	Blocking bool `json:"blocking"`
}

// KillSwitch is optional: the side that runs enhanced mode with
// administrator rights (the Helper; on Windows the elevated app) can hold
// a firewall block that keeps traffic from leaving outside Linker, even
// while the core is not running. Others do not have one.
type KillSwitch interface {
	KillSwitch(context.Context) (KillSwitchState, error)
	SetKillSwitch(ctx context.Context, on bool) (KillSwitchState, error)
}

// ErrKillSwitchHelperTooOld comes from a Linker Helper without a kill switch.
var ErrKillSwitchHelperTooOld = errors.New("this Linker Helper is older than Linker and has no kill switch")

// ErrKillSwitchUnsupported: this system has no firewall Linker can use for it.
var ErrKillSwitchUnsupported = errors.New("the kill switch is not available on this system")
