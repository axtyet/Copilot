//go:build !linux && !darwin

package killswitch

import "os"

type unsupported struct{}

func (unsupported) Apply(Plan) error { return ErrUnsupported }
func (unsupported) Clear() error     { return nil }

// System is this system's firewall: none here (Windows holds its block in
// the app, internal/appblock).
func System(dir string) Firewall { return unsupported{} }

// SelfNow names this process's traffic by its user.
func SelfNow() Self { return Self{UID: os.Getuid()} }
