package migration

import "path/filepath"

// Data-only layouts are shared so all platforms can be tested with fake homes.
func knownLocations(platform, home, data string) []location {
	if home == "" {
		return nil
	}
	verge := func(root string) location { return location{"Clash Verge Rev", root, "clash", "verge"} }
	party := func(root string) location { return location{"Mihomo Party", root, "clash", "party"} }
	switch platform {
	case "darwin":
		if data == "" {
			data = filepath.Join(home, "Library", "Application Support")
		}
		return []location{
			{"Surge", filepath.Join(data, "com.nssurge.surge-mac"), "surge", "flat"},
			{"Surge", filepath.Join(data, "com.nssurge.surge-mac", "Profiles"), "surge", "flat"},
			{"Surge (iCloud)", filepath.Join(home, "Library", "Mobile Documents", "iCloud~com~nssurge~inc~surge", "Documents"), "surge", "flat"},
			{"ClashX / ClashX Pro", filepath.Join(home, ".config", "clash"), "clash", "clashx"},
			verge(filepath.Join(data, "io.github.clash-verge-rev.clash-verge-rev")),
			party(filepath.Join(data, "mihomo-party")), party(filepath.Join(data, "clash-party")),
		}
	case "windows":
		if data == "" {
			data = filepath.Join(home, "AppData", "Roaming")
		}
		return []location{verge(filepath.Join(data, "io.github.clash-verge-rev.clash-verge-rev")), party(filepath.Join(data, "mihomo-party")), party(filepath.Join(data, "clash-party"))}
	case "linux":
		return []location{verge(filepath.Join(home, ".local", "share", "io.github.clash-verge-rev.clash-verge-rev")), party(filepath.Join(home, ".config", "mihomo-party")), party(filepath.Join(home, ".config", "clash-party"))}
	}
	return nil
}
