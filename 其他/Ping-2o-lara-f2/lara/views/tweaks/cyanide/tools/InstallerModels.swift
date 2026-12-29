//
//  InstallerModels.swift
//  lara
//
//  Models for the Installer-style package browser (ported from Cyanide's
//  installer/Package.h + PackageQueue, adapted to lara, AGPL-3.0).
//

import Foundation

enum InstallerPackageKind {
    case toggle
    case directTool
    case repoTweak
}

enum InstallerDirectDestination: String, Hashable {
    case quickLoader
    case repoTweaks
    case installerSources
    case cacheCleaner
    case daemonManager
    case systemInfo
    case plistEditor
    case hiddenSettings
    case jitCandidates
    case keepAlive
    case updateChecker
    case appPicker
    case favorites
    case sizeAnalyzer
    case jsDocsTweak
    case jsDocsRepo
    case decrypt
    case apps3
    case jit
    case varclean
    case gestalt
    case hiddenIcons
    case card
    case remoteCall
    case ota
    case screenTime
    case customOverwrite
    case whitelist
    case fontOverwrite
    case systemColor
}

struct InstallerPackage: Identifiable, Hashable {
    let id: String
    let name: String
    let shortDescription: String
    let longDescription: String
    let version: String
    let author: String
    let category: String
    let symbolName: String
    let kind: InstallerPackageKind
    let enabledKey: String?
    let isNew: Bool
    let repoURL: String?
    let repoTweakID: String?
    let repoName: String?
    let repoScriptURL: String?
    let directDestination: InstallerDirectDestination?
    let unstableWarning: String?
    let knownIssues: [String]?
    let installDisabledReason: String?

    init(id: String, name: String, shortDescription: String, longDescription: String = "",
         version: String = "1.0", author: String = "lara", category: String,
         symbolName: String, kind: InstallerPackageKind, enabledKey: String? = nil,
         isNew: Bool = false, repoURL: String? = nil, repoTweakID: String? = nil,
         repoName: String? = nil, repoScriptURL: String? = nil,
         directDestination: InstallerDirectDestination? = nil,
         unstableWarning: String? = nil, knownIssues: [String]? = nil,
         installDisabledReason: String? = nil) {
        self.id = id
        self.name = name
        self.shortDescription = shortDescription
        self.longDescription = longDescription.isEmpty ? shortDescription : longDescription
        self.version = version
        self.author = author
        self.category = category
        self.symbolName = symbolName
        self.kind = kind
        self.enabledKey = enabledKey
        self.isNew = isNew
        self.repoURL = repoURL
        self.repoTweakID = repoTweakID
        self.repoName = repoName
        self.repoScriptURL = repoScriptURL
        self.directDestination = directDestination
        self.unstableWarning = unstableWarning
        self.knownIssues = knownIssues
        self.installDisabledReason = installDisabledReason
    }

    static func == (lhs: InstallerPackage, rhs: InstallerPackage) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var isInstalled: Bool {
        switch kind {
        case .toggle:
            guard let key = enabledKey else { return false }
            return UserDefaults.standard.bool(forKey: key)
        case .directTool:
            return false
        case .repoTweak:
            guard let url = repoURL, let tid = repoTweakID else { return false }
            return RepoTweaksStore.shared.isInstalled(url: url, tweakID: tid)
        }
    }

    var isInstallDisabled: Bool {
        if installDisabledReason != nil { return true }
        if kind == .repoTweak, let url = repoURL, let tid = repoTweakID {
            if RepoTweaksStore.shared.cachedScript(url: url, tweakID: tid) == nil { return true }
            if let script = RepoTweaksStore.shared.cachedScript(url: url, tweakID: tid),
               RepoTweaksStore.scriptRequiresNativeBridge(script) { return true }
        }
        return false
    }
}

enum InstallerQueueIntent {
    case none
    case install
    case uninstall
}

enum InstallerCategory {
    static let order = ["JavaScript Tweaks", "Tools", "lara Tweaks"]

    static func icon(for category: String) -> String {
        switch category {
        case "JavaScript Tweaks": return "bolt.fill"
        case "Tools": return "wrench.and.screwdriver.fill"
        case "lara Tweaks": return "ant.fill"
        default: return "shippingbox.fill"
        }
    }
}
