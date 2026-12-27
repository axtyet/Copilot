package dual

import (
	"context"

	"github.com/chenhg5/linker/internal/core"
)

var _ core.KillSwitch = (*Core)(nil)

// KillSwitch and SetKillSwitch go to the privileged side, which holds the
// block whichever core runs.
func (d *Core) KillSwitch(ctx context.Context) (core.KillSwitchState, error) {
	if k, ok := d.Remote.(core.KillSwitch); ok {
		return k.KillSwitch(ctx)
	}
	return core.KillSwitchState{}, core.ErrKillSwitchUnsupported
}

func (d *Core) SetKillSwitch(ctx context.Context, on bool) (core.KillSwitchState, error) {
	if k, ok := d.Remote.(core.KillSwitch); ok {
		return k.SetKillSwitch(ctx, on)
	}
	return core.KillSwitchState{}, core.ErrKillSwitchUnsupported
}
