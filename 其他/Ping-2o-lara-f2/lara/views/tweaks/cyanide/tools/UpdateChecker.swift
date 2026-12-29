//
//  UpdateChecker.swift
//  lara
//
//  GitHub release update checker (ported from Cyanide UpdateChecker.m,
//  AGPL-3.0), pointed at the lara-f2 repository.
//

import Foundation
import Combine

final class UpdateCheckerLogic: ObservableObject {
    static let shared = UpdateCheckerLogic()
    static let releasesAPI = "https://api.github.com/repos/Ping-2o/lara-f2/releases/latest"
    static let releasesPage = "https://github.com/Ping-2o/lara-f2/releases"
    static let skippedVersionKey = "lara.update.skippedVersion"
    static let snoozeUntilKey = "lara.update.snoozeUntil"
    static let lastCheckAtKey = "lara.update.lastCheckAt"
    static let snoozeDuration: TimeInterval = 24 * 60 * 60
    static let autoCheckMinInterval: TimeInterval = 24 * 60 * 60

    @Published var checking = false
    @Published var status: String?
    @Published var latestVersion: String?
    @Published var latestURL: String?
    @Published var releaseNotes: String?
    @Published var updateAvailable = false

    private var didCompleteAutoCheckThisProcess = false

    private init() {}

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }

    private func normalize(_ tag: String) -> String {
        if tag.hasPrefix("v") || tag.hasPrefix("V") { return String(tag.dropFirst()) }
        return tag
    }

    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let aParts = a.components(separatedBy: ".")
        let bParts = b.components(separatedBy: ".")
        let n = max(aParts.count, bParts.count)
        for i in 0..<n {
            let ai = i < aParts.count ? (Int(aParts[i]) ?? 0) : 0
            let bi = i < bParts.count ? (Int(bParts[i]) ?? 0) : 0
            if ai < bi { return .orderedAscending }
            if ai > bi { return .orderedDescending }
        }
        return .orderedSame
    }

    func checkIfNeeded() {
        let d = UserDefaults.standard
        let processNeedsCheck = !didCompleteAutoCheckThisProcess
        var throttleElapsed = true
        if let last = d.object(forKey: Self.lastCheckAtKey) as? Date {
            let since = -last.timeIntervalSinceNow
            throttleElapsed = since < 0 || since >= Self.autoCheckMinInterval
        }
        guard processNeedsCheck || throttleElapsed else {
            cyLog("Update check throttled")
            return
        }
        check(manual: false)
    }

    func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        if manual { status = "Checking for updates..." }
        guard let url = URL(string: Self.releasesAPI) else {
            checking = false
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("lara-f2", forHTTPHeaderField: "User-Agent")
        let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                if let error {
                    self.status = "Check failed: \(error.localizedDescription)"
                    cyLog("Update check failed: \(error.localizedDescription)")
                    return
                }
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    self.status = "GitHub returned HTTP \(http.statusCode)."
                    return
                }
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data, options: []),
                      let release = obj as? [String: Any],
                      let tag = release["tag_name"] as? String,
                      let htmlURL = release["html_url"] as? String else {
                    self.status = "Could not parse release feed."
                    return
                }
                let latest = self.normalize(tag)
                let current = self.currentVersion
                self.latestVersion = latest
                self.latestURL = htmlURL
                self.releaseNotes = release["body"] as? String
                let d = UserDefaults.standard
                if Self.compareVersions(latest, current) != .orderedDescending {
                    self.updateAvailable = false
                    self.status = manual ? "You're up to date (v\(current))." : "Up to date."
                    self.markAutoCheckTimestamp()
                    return
                }
                self.updateAvailable = true
                self.status = "Update available: v\(latest) (current v\(current))."
                if !manual {
                    if d.string(forKey: Self.skippedVersionKey) == latest {
                        self.markAutoCheckTimestamp()
                        return
                    }
                    if let until = d.object(forKey: Self.snoozeUntilKey) as? Date, until > Date() {
                        self.markAutoCheckTimestamp()
                        return
                    }
                }
                self.markAutoCheckTimestamp()
            }
        }
        task.resume()
    }

    private func markAutoCheckTimestamp() {
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckAtKey)
        didCompleteAutoCheckThisProcess = true
    }

    func skipLatest() {
        if let v = latestVersion {
            UserDefaults.standard.set(v, forKey: Self.skippedVersionKey)
            status = "Skipped v\(v)."
        }
    }

    func snoozeLatest() {
        UserDefaults.standard.set(Date().addingTimeInterval(Self.snoozeDuration), forKey: Self.snoozeUntilKey)
        status = "Reminded in 24 hours."
    }
}
