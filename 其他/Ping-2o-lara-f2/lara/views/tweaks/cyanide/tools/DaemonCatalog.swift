//
//  DaemonCatalog.swift
//  lara
//
//  Curated launchd daemon groups (ported from Cyanide daemon_catalog.m,
//  originally based on Nugget's daemon list, AGPL-3.0).
//

import Foundation

struct DaemonGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let summary: String
    let symbol: String
    let labels: [String]
    let caution: String?
    let advanced: Bool
}

enum DaemonCatalog {
    static let groups: [DaemonGroup] = [
        DaemonGroup(id: "ota", title: "Software Updates", summary: "iOS stops checking for and downloading updates. Same switch as OTA Updates.", symbol: "arrow.down.circle", labels: ["com.apple.mobile.softwareupdated", "com.apple.OTATaskingAgent", "com.apple.softwareupdateservicesd", "com.apple.mobile.NRDUpdated"], caution: nil, advanced: false),
        DaemonGroup(id: "usage", title: "Usage Tracking", summary: "Stops collecting app usage statistics.", symbol: "chart.bar", labels: ["com.apple.UsageTrackingAgent"], caution: nil, advanced: false),
        DaemonGroup(id: "screentime", title: "Screen Time", summary: "Screen Time limits, Ask to Buy and Family Sharing requests stop working.", symbol: "hourglass", labels: ["com.apple.ScreenTimeAgent", "com.apple.familycircled", "com.apple.familynotification", "com.apple.asktod"], caution: nil, advanced: false),
        DaemonGroup(id: "gamecenter", title: "Game Center", summary: "Game Center sign-in, achievements and leaderboards stop working.", symbol: "gamecontroller", labels: ["com.apple.gamed"], caution: nil, advanced: false),
        DaemonGroup(id: "tips", title: "Tips", summary: "No more Tips notifications.", symbol: "lightbulb", labels: ["com.apple.tipsd"], caution: nil, advanced: false),
        DaemonGroup(id: "followup", title: "Setup Suggestions", summary: "Removes Settings suggestions such as \"Finish setting up your iPhone\".", symbol: "exclamationmark.bubble", labels: ["com.apple.followupd"], caution: nil, advanced: false),
        DaemonGroup(id: "wapi", title: "Chinese WLAN (WAPI)", summary: "WAPI networks, used mainly in China, can no longer be joined.", symbol: "wifi", labels: ["com.apple.wifi.wapic"], caution: nil, advanced: false),
        DaemonGroup(id: "vpn", title: "IPsec VPN", summary: "The built-in IPsec (IKEv1) VPN stops working. VPN apps are not affected.", symbol: "lock.shield", labels: ["com.apple.racoon"], caution: nil, advanced: false),
        DaemonGroup(id: "assistivetouch", title: "AssistiveTouch", summary: "The AssistiveTouch button stops working.", symbol: "circle.circle", labels: ["com.apple.assistivetouchd"], caution: nil, advanced: false),
        DaemonGroup(id: "hotspot", title: "Personal Hotspot", summary: "Sharing your cellular connection stops working.", symbol: "personalhotspot", labels: ["com.apple.MobileInternetSharing"], caution: nil, advanced: false),
        DaemonGroup(id: "watchface", title: "Watch Face Sync", summary: "Apple Watch faces no longer sync from this iPhone.", symbol: "applewatch", labels: ["com.apple.nanotimekitcompaniond"], caution: nil, advanced: false),
        DaemonGroup(id: "musiccloud", title: "Music Cloud Library", summary: "Apple Music / iTunes cloud library sync stops.", symbol: "music.note", labels: ["com.apple.itunescloudd"], caution: nil, advanced: false),
        DaemonGroup(id: "diagnostics", title: "Diagnostics", summary: "Hardware and performance diagnostics stop, including sysdiagnose.", symbol: "stethoscope", labels: ["com.apple.diagnosticd", "com.apple.diagnosticextensionsd", "com.apple.diagnosticservicesd", "com.apple.diagnosticspushd", "com.apple.symptomsd-diag", "com.apple.sysdiagnose", "com.apple.sysdiagnose_helper"], caution: nil, advanced: true),
        DaemonGroup(id: "crashreports", title: "Logs & Crash Reports", summary: "System logging and crash reports stop.", symbol: "doc.text.magnifyingglass", labels: ["com.apple.ReportCrash", "com.apple.ReportMemoryException", "com.apple.OTACrashCopier", "com.apple.analyticsd", "com.apple.wifianalyticsd", "com.apple.aslmanager", "com.apple.coresymbolicationd", "com.apple.crash_mover", "com.apple.crashreportcopymobile", "com.apple.DumpBasebandCrash", "com.apple.DumpPanic", "com.apple.logd", "com.apple.logd_helper", "com.apple.logd_reporter", "com.apple.hangreporter", "com.apple.hangtracerd", "com.apple.spindump", "com.apple.tailspind", "com.apple.rtcreportingd", "com.apple.syslogd", "com.apple.signpost.signpost_reporter", "com.apple.pluginkit.pkreporter", "com.apple.ProxiedCrashCopier.ProxyingDevice", "com.apple.ReportSystemMemory"], caution: "Panic and crash logs are no longer saved, so a reboot from a failed run can't be diagnosed. Turn this back on before reporting a bug.", advanced: true),
        DaemonGroup(id: "spotlight", title: "Spotlight", summary: "Searching from the Home Screen and in apps stops working.", symbol: "magnifyingglass", labels: ["com.apple.searchd", "com.apple.corespotlightservice", "com.apple.spotlightknowledged", "com.apple.spotlightknowledged.updater", "com.apple.spotlight.IndexAgent"], caution: "Spotlight search, app search and Siri Suggestions stop working.", advanced: true),
        DaemonGroup(id: "siri", title: "Siri & Dictation", summary: "Siri, Voice Control and dictation stop working.", symbol: "waveform", labels: ["com.apple.assistant_service", "com.apple.assistantd", "com.apple.voiced"], caution: "Siri, \"Hey Siri\", Voice Control and keyboard dictation stop working.", advanced: true),
        DaemonGroup(id: "health", title: "HealthKit", summary: "The Health app and apps that use health data stop getting updates.", symbol: "heart", labels: ["com.apple.healthd"], caution: "Health data stops being recorded and synced, including from Apple Watch.", advanced: true),
        DaemonGroup(id: "wallet", title: "Wallet", summary: "Wallet passes and Apple Pay stop working.", symbol: "wallet.pass", labels: ["com.apple.passd"], caution: "Apple Pay, transit cards, car keys and all Wallet passes stop working.", advanced: true),
        DaemonGroup(id: "location", title: "Location Services", summary: "GPS and everything that needs your location stops working.", symbol: "location", labels: ["com.apple.locationd"], caution: "Maps, Find My, Weather, location-based reminders and the Location Services toggle stop working.", advanced: true),
        DaemonGroup(id: "thermal", title: "Thermal Monitor", summary: "iOS stops lowering performance when the device gets warm.", symbol: "thermometer.medium", labels: ["com.apple.thermalmonitord"], caution: "Without thermalmonitord iOS no longer throttles when hot. The device can get very warm under load; the hardware still shuts down at critical temperatures.", advanced: true)
    ]

    static let legacyLabels: [String] = [
        "com.apple.atc.atwakeup",
        "com.apple.wapic",
        "com.apple.printd",
        "com.apple.sysdiagnose.darwinos",
        "com.apple.ReportCrash.Jetsam",
        "com.apple.logd.admin",
        "com.apple.logd.events",
        "com.apple.logd.watchdog",
        "com.apple.logd_reporter.report_statistics",
        "com.apple.system.logger",
        "com.apple.ProxiedCrashCopier"
    ]

    static let allLabels: Set<String> = {
        var set = Set<String>()
        for g in groups { set.formUnion(g.labels) }
        return set
    }()

    static func containsLabel(_ label: String) -> Bool {
        allLabels.contains(label)
    }

    static func isLegacyLabel(_ label: String) -> Bool {
        legacyLabels.contains(label)
    }

    static func changeIsAllowed(label: String, disable: Bool) -> Bool {
        if containsLabel(label) { return true }
        return !disable && isLegacyLabel(label)
    }

    static func legacyRecoveryGroup(disabled: [String: Bool]) -> DaemonGroup? {
        let present = legacyLabels.filter { disabled[$0] == true }
        guard !present.isEmpty else { return nil }
        return DaemonGroup(
            id: "legacy-recovery",
            title: "Legacy Disabled Services",
            summary: "Older versions could disable these labels. Their job presence is not checked on this OS; switch them on to remove the persisted entry.",
            symbol: "arrow.uturn.backward.circle",
            labels: present,
            caution: nil,
            advanced: true
        )
    }

    static func executableGuess(for label: String) -> String {
        let known = [
            "com.apple.ProxiedCrashCopier.ProxyingDevice": "ProxiedCrashCopier",
            "com.apple.spotlightknowledged.updater": "spotlightknowledged"
        ]
        if let hit = known[label] { return hit }
        return label.components(separatedBy: ".").last ?? label
    }
}
