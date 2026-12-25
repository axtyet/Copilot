//go:build !linux

package main

import "errors"

func installHelperLinux() error { return errors.New("Linux only") }
