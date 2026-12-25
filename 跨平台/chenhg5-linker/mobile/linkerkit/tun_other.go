//go:build !darwin && !linux

package linkerkit

import "errors"

// Only Apple systems hand the core a utun socket; elsewhere the package
// builds (for tests) but cannot open a tunnel.

func tunName(int32) (string, error) { return "", errors.New("no utun on this system") }

func dupFD(int) (int, error) { return -1, errors.New("no utun on this system") }

// UtunFileDescriptor is -1 off Apple systems.
func UtunFileDescriptor() int32 { return -1 }
