package core

import (
	"errors"
	"strings"
)

// Why the VPN a phone's core runs in did not come up (mobile/linkerkit).
// The daemon keeps a failed start as text, so VPNFailure finds them there.
var (
	ErrVPNDenied  = errors.New("the VPN was not allowed")
	ErrVPNTimeout = errors.New("the VPN did not start; check the system's VPN settings")
)

// VPNFailure is which of these errors a failed start's text has, or nil.
func VPNFailure(text string) error {
	for _, err := range []error{ErrVPNDenied, ErrVPNTimeout} {
		if strings.Contains(text, err.Error()) {
			return err
		}
	}
	return nil
}
