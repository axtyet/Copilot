//
//  InstallerCatalog.swift
//  lara
//
//  Static catalog of installable/direct tools plus dynamic RepoTweaks
//  packages (ported from Cyanide installer/PackageCatalog, AGPL-3.0).
//

import Foundation

enum InstallerCatalog {
    static func staticPackages() -> [InstallerPackage] {
        var out: [InstallerPackage] = []

        out.append(InstallerPackage(
            id: "lara.quickloader", name: "QuickLoader",
            shortDescription: "Run local .js tweaks in JavaScriptCore",
            longDescription: "Loads a local JavaScript file, parses @param declarations into native controls, and runs it against SpringBoard through lara's RemoteCall bridge. Requires an open RemoteCall session and kernel R/W.",
            version: "1.0", author: "MinePlayer16 / Cyanide port", category: "JavaScript Tweaks",
            symbolName: "bolt.fill", kind: .toggle, enabledKey: QuickLoaderStore.enabledKey,
            directDestination: .quickLoader))

        out.append(InstallerPackage(
            id: "lara.repotweaks", name: "RepoTweaks",
            shortDescription: "Install and run tweaks from HTTPS JSON sources",
            longDescription: "Fetches sanitized HTTPS tweak feeds, caches their scripts and parameters, and runs enabled tweaks in isolated JavaScriptCore contexts. Script execution uses lara's RemoteCall bridge.",
            version: "1.0", author: "Cyanide port", category: "JavaScript Tweaks",
            symbolName: "tray.and.arrow.down.fill", kind: .toggle, enabledKey: "RepoTweaksEnabled",
            directDestination: .repoTweaks))

        out.append(InstallerPackage(
            id: "lara.sources", name: "Sources",
            shortDescription: "Manage RepoTweaks sources and packages",
            version: "1.0", author: "Cyanide port", category: "JavaScript Tweaks",
            symbolName: "list.bullet.rectangle", kind: .directTool, directDestination: .installerSources))

        out.append(InstallerPackage(
            id: "lara.jsdocs", name: "Build a JS Tweak",
            shortDescription: "Documentation for writing JavaScript tweaks",
            version: "1.0", author: "Cyanide port", category: "JavaScript Tweaks",
            symbolName: "doc.text", kind: .directTool, directDestination: .jsDocsTweak))

        out.append(InstallerPackage(
            id: "lara.repodocs", name: "Set Up a Repo",
            shortDescription: "Documentation for hosting a tweak repository",
            version: "1.0", author: "Cyanide port", category: "JavaScript Tweaks",
            symbolName: "server.rack", kind: .directTool, directDestination: .jsDocsRepo))

        out.append(InstallerPackage(
            id: "lara.cleaner", name: "Cache Cleaner",
            shortDescription: "Clear app caches, tmp folders, crash logs, and custom targets",
            longDescription: "Scans app data containers for Library/Caches and tmp usage, adds exact crash-log roots and user-defined custom targets, and clears only the selected disposable contents. Requires the sandbox escape.",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "trash.fill", kind: .directTool, directDestination: .cacheCleaner))

        out.append(InstallerPackage(
            id: "lara.daemons", name: "Daemon Manager",
            shortDescription: "Manage launchd disabled.plist services",
            longDescription: "Stages changes for a curated catalog of launchd daemon labels and writes launchd's disabled.plist through lara's VFS overwrite primitive. Changes take effect after a restart.",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "gearshape.2.fill", kind: .directTool, directDestination: .daemonManager))

        out.append(InstallerPackage(
            id: "lara.sysinfo", name: "System Info",
            shortDescription: "Device, kernel, battery, storage, and app sizes",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "info.circle.fill", kind: .directTool, directDestination: .systemInfo))

        out.append(InstallerPackage(
            id: "lara.plistedit", name: "Plist Editor",
            shortDescription: "Structured viewer/editor for plist files",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "list.bullet.indent", kind: .directTool, directDestination: .plistEditor))

        out.append(InstallerPackage(
            id: "lara.hidden", name: "Hidden Settings",
            shortDescription: "Nugget-style hidden preference toggles",
            version: "1.0", author: "Cyanide / lara port", category: "Tools",
            symbolName: "eye.slash.fill", kind: .directTool, directDestination: .hiddenSettings))

        out.append(InstallerPackage(
            id: "lara.jitcand", name: "JIT Enabler (Enhanced)",
            shortDescription: "List sideloaded apps whose profile allows get-task-allow",
            version: "1.0", author: "Cyanide / lara port", category: "Tools",
            symbolName: "bolt.horizontal.fill", kind: .directTool, directDestination: .jitCandidates))

        out.append(InstallerPackage(
            id: "lara.keepalive", name: "Keep Alive (Enhanced)",
            shortDescription: "Robust silent-audio background keepalive",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "waveform.badge.mic", kind: .directTool, directDestination: .keepAlive))

        out.append(InstallerPackage(
            id: "lara.update", name: "Update Checker",
            shortDescription: "Check GitHub releases for a newer lara-f2 build",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "arrow.triangle.2.circlepath", kind: .directTool, directDestination: .updateChecker))

        out.append(InstallerPackage(
            id: "lara.apppicker", name: "App Picker",
            shortDescription: "Browse and select installed apps by bundle ID",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "square.grid.2x2", kind: .directTool, directDestination: .appPicker))

        out.append(InstallerPackage(
            id: "lara.favorites", name: "File Browser Favorites",
            shortDescription: "Bookmark frequently used filesystem paths",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "star.fill", kind: .directTool, directDestination: .favorites))

        out.append(InstallerPackage(
            id: "lara.sizeanalyzer", name: "Folder Size Analyzer",
            shortDescription: "Show the largest folders under a path",
            version: "1.0", author: "Cyanide port", category: "Tools",
            symbolName: "chart.pie.fill", kind: .directTool, directDestination: .sizeAnalyzer))

        // Existing lara tweak screens exposed as direct-tool shortcuts.
        let shortcuts: [(String, String, String, String, InstallerDirectDestination)] = [
            ("App Decrypt", "Decrypt installed app binaries", "app.badge", "Apps", .decrypt),
            ("3-App Bypass", "Remove the free-profile 3-app limit", "square.stack.3d.up.fill", "Apps", .apps3),
            ("JIT Enabler", "Enable JIT for get-task-allow apps", "bolt.horizontal.fill", "Apps", .jit),
            ("Unblacklist", "Clear MobileIdentityData blacklists", "checkmark.shield", "Apps", .whitelist),
            ("VarClean", "Delete blacklisted residue paths", "trash.slash", "System", .varclean),
            ("MobileGestalt", "Device capability tweaks", "iphone.gen3", "User Interface", .gestalt),
            ("Show Hidden Icons", "Toggle SBIconVisibility", "eye", "User Interface", .hiddenIcons),
            ("Wallet Card Art", "Replace Wallet pass card images", "creditcard.fill", "User Interface", .card),
            ("Font Overwrite", "Replace system fonts", "textformat", "User Interface", .fontOverwrite),
            ("SystemColor Patcher", "Patch system colors", "paintpalette.fill", "User Interface", .systemColor),
            ("RemoteCall Customizer", "SpringBoard RemoteCall tweaks", "syringe", "SpringBoard", .remoteCall),
            ("OTA Updates", "Disable or enable OTA update daemons", "antenna.radiowaves.left.and.right", "System", .ota),
            ("Screen Time", "Disable or enable Screen Time daemons", "hourglass", "System", .screenTime),
            ("Custom Overwrite", "Overwrite any file from a local source", "arrow.up.doc", "System", .customOverwrite)
        ]
        for (name, desc, symbol, _, dest) in shortcuts {
            let id = "lara.tool." + dest.rawValue
            out.append(InstallerPackage(
                id: id, name: name, shortDescription: desc,
                version: "1.0", author: "lara", category: "lara Tweaks",
                symbolName: symbol, kind: .directTool, directDestination: dest))
        }
        return out
    }

    static func repoPackages(from sources: [RepoSource]) -> [InstallerPackage] {
        var out: [InstallerPackage] = []
        let store = RepoTweaksStore.shared
        for source in sources {
            for tweak in source.tweaks {
                let key = RepoTweaksStore.storageKey(url: source.url, tweakID: tweak.id)
                var disabled: String? = nil
                if let script = store.cachedScript(url: source.url, tweakID: tweak.id) {
                    if RepoTweaksStore.scriptRequiresNativeBridge(script) {
                        disabled = "This repo tweak needs a native bridge not present in lara."
                    }
                } else {
                    disabled = "Refresh this source before installing."
                }
                out.append(InstallerPackage(
                    id: "repo." + key,
                    name: tweak.name,
                    shortDescription: tweak.description.isEmpty ? "JavaScript tweak from \(source.repoName)" : tweak.description,
                    longDescription: tweak.description.isEmpty ? "JavaScript tweak from \(source.repoName)." : tweak.description,
                    version: tweak.version.isEmpty ? "1.0" : tweak.version,
                    author: tweak.author ?? (source.author.isEmpty ? source.repoName : source.author),
                    category: "JavaScript Tweaks",
                    symbolName: tweak.displaySymbol,
                    kind: .repoTweak,
                    repoURL: source.url,
                    repoTweakID: tweak.id,
                    repoName: source.repoName,
                    repoScriptURL: tweak.scriptURL,
                    unstableWarning: nil,
                    knownIssues: nil,
                    installDisabledReason: disabled
                ))
            }
        }
        return out
    }

    static func allPackages(sources: [RepoSource]) -> [InstallerPackage] {
        return staticPackages() + repoPackages(from: sources)
    }

    static func packagesByCategory(_ packages: [InstallerPackage]) -> [(String, [InstallerPackage])] {
        var buckets: [String: [InstallerPackage]] = [:]
        for p in packages {
            buckets[p.category, default: []].append(p)
        }
        var ordered: [(String, [InstallerPackage])] = []
        for cat in InstallerCategory.order {
            if let list = buckets[cat], !list.isEmpty {
                ordered.append((cat, list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }))
            }
        }
        return ordered
    }
}
