package remote

import (
	"errors"
	"fmt"
	"testing"

	"github.com/chenhg5/linker/internal/core"
)

// refusingCore refuses every start: enhanced mode runs for another account.
type refusingCore struct{ core.Core }

func (refusingCore) Name() string    { return "fixture" }
func (refusingCore) Version() string { return "fixture" }
func (refusingCore) Running() bool   { return false }
func (refusingCore) Start([]byte) error {
	return fmt.Errorf("sing-box: %w", core.ErrTUNOtherAccount)
}

// TestHelperTUNOtherAccount: the Linker Helper's refusal reaches Linker as
// core.ErrTUNOtherAccount, so it can say what to do.
func TestHelperTUNOtherAccount(t *testing.T) {
	c := serve(t, Handler(refusingCore{}))
	if err := c.Start([]byte(`{}`)); !errors.Is(err, core.ErrTUNOtherAccount) {
		t.Fatalf("start: %v", err)
	}
}
