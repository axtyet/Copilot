package backup

// Windows does not provide os.File.Sync for directory handles. The file
// contents have already been synced before the completed file is renamed.
func syncDirectory(string) error { return nil }
