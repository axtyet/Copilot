//go:build !windows

package main

func dispatchHelper([]string) (bool, error) { return false, nil }
