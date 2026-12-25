package main

import (
	"errors"
	"flag"
	"io"

	"github.com/chenhg5/linker/internal/core/singbox"
	"github.com/chenhg5/linker/internal/helper"
)

// Service dispatch must precede appHome, profile/log access, single-instance
// detection and Wails. No system proxy or user daemon is initialized here.
func dispatchHelper(args []string) (bool, error) {
	if len(args) == 0 {
		return false, nil
	}
	mode := args[0]
	switch mode {
	case "--helper-run", "--install-helper", "--uninstall-helper":
	default:
		return false, nil
	}
	flags := flag.NewFlagSet("Linker helper", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	label := flags.String("label", helperLabel(), "helper service identity")
	owner := flags.String("owner-sid", "", "expected installer account")
	if err := flags.Parse(args[1:]); err != nil {
		return true, errors.New("invalid helper service arguments")
	}
	if flags.NArg() != 0 || *label != helperLabel() {
		return true, errors.New("helper label must match this App's stable/preview build")
	}
	if mode != "--install-helper" && *owner != "" {
		return true, errors.New("owner overrides are only allowed during installation")
	}
	switch mode {
	case "--helper-run":
		return true, helper.RunWindowsService(*label, singbox.New())
	case "--install-helper":
		return true, helper.InstallWindows(*label, *owner)
	default:
		return true, helper.Uninstall(*label)
	}
}
