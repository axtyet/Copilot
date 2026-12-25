//go:build !darwin && !windows

package appicon

import "errors"

func iconSource(string) string { return "" }

func extract(string, string) error { return errors.New("unsupported") }
