//go:build !windows

package wininstall

// DefaultMachineLayout is empty outside Windows: there is no all-users
// install there.
func DefaultMachineLayout() MachineLayout { return MachineLayout{} }
