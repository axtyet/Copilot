package migration

import "io/fs"

func platformClashXFiles(home string) []string { return nil }

func platformLocations(home, data string) []location { return knownLocations("windows", home, data) }
func cloudPlaceholder(info fs.FileInfo) bool         { return false }
