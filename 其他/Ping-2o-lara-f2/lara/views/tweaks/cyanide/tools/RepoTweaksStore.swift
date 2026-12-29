//
//  RepoTweaksStore.swift
//  lara
//
//  HTTPS JS tweak source store (ported from Cyanide RepoTweaks.m, AGPL-3.0).
//  Feed parsing/sanitizing and cache keys follow the original implementation;
//  script execution uses lara's JSTweakEngine.
//

import Foundation
import Combine
import CryptoKit

struct RepoTweakEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String
    let version: String
    let scriptURL: String
    let symbol: String?
    let author: String?
    let minIOS: String?
    let maxIOS: String?
    let compatibilityNote: String?
    let unsupportedMessage: String?

    var displaySymbol: String { (symbol?.isEmpty == false) ? symbol! : "shippingbox.and.arrow.down.fill" }
}

struct RepoSource: Identifiable, Hashable {
    let url: String
    let repoName: String
    let author: String
    let tweaks: [RepoTweakEntry]
    var id: String { url }
}

final class RepoTweaksStore: ObservableObject {
    static let shared = RepoTweaksStore()

    static let defaultRepoURL = "https://raw.githubusercontent.com/MinePlayer16/MinePlayer16.github.io/refs/heads/main/repotweaks.json"
    static let sourcesEnabledKey = "RepoSourcesEnabled"
    static let defaultRepoRemovedKey = "RepoTweaksDefaultRepoRemovedURL"
    static let defaultSeedVersionKey = "RepoTweaksDefaultReposSeedVersion"
    static let defaultSeedVersion = "7"

    static let urlsKey = "RepoTweaksURLs"
    static let cachesKey = "RepoTweaksCaches"
    static let maxRepoBytes = 512 * 1024
    static let maxScriptBytes = 512 * 1024
    static let maxTweaksPerRepo = 256
    static let maxRepoScriptBytes = 16 * 1024 * 1024

    @Published var sources: [RepoSource] = []
    @Published var sourcesEnabled: Bool {
        didSet {
            UserDefaults.standard.set(sourcesEnabled, forKey: Self.sourcesEnabledKey)
            if !sourcesEnabled { stopAll() }
        }
    }
    @Published var refreshing = false
    @Published var statusMessage: String?
    @Published var runningKeys: Set<String> = []
    @Published var revision = 0

    private var engines: [String: JSTweakEngine] = [:]
    private var fetchGeneration: [String: UInt64] = [:]
    private let lock = NSLock()

    private init() {
        let d = UserDefaults.standard
        if let raw = d.object(forKey: Self.sourcesEnabledKey) as? Bool {
            sourcesEnabled = raw
        } else {
            sourcesEnabled = true
        }
        loadFromDefaults()
    }

    // MARK: - Storage keys

    static func storageKey(url: String, tweakID: String) -> String {
        let input = url + "\n" + tweakID
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func enabledKey(url: String, tweakID: String) -> String {
        "RepoTweakEnabled_" + storageKey(url: url, tweakID: tweakID)
    }

    static func scriptKey(url: String, tweakID: String) -> String {
        "RepoTweakScript_" + storageKey(url: url, tweakID: tweakID)
    }

    static func scriptSourceKey(url: String, tweakID: String) -> String {
        "RepoTweakScriptSource_" + storageKey(url: url, tweakID: tweakID)
    }

    static func valuesKey(url: String, tweakID: String) -> String {
        "RepoTweakValues_" + storageKey(url: url, tweakID: tweakID)
    }

    static func installedVersionKey(url: String, tweakID: String) -> String {
        "RepoTweakInstalledVersion_" + storageKey(url: url, tweakID: tweakID)
    }

    static func installedScriptHashKey(url: String, tweakID: String) -> String {
        "RepoTweakInstalledScriptHash_" + storageKey(url: url, tweakID: tweakID)
    }

    static func seenKey(url: String, tweakID: String) -> String {
        "RepoTweakSeen_" + storageKey(url: url, tweakID: tweakID)
    }

    // MARK: - Load / persist

    private func loadFromDefaults() {
        let d = UserDefaults.standard
        let urls = (d.array(forKey: Self.urlsKey) as? [String]) ?? []
        let caches = d.dictionary(forKey: Self.cachesKey) ?? [:]
        var loaded: [RepoSource] = []
        for url in urls {
            guard let repo = caches[url] as? [String: Any] else { continue }
            loaded.append(parseCache(url: url, dict: repo))
        }
        sources = loaded
    }

    private func parseCache(url: String, dict: [String: Any]) -> RepoSource {
        let repoName = (dict["repoName"] as? String) ?? "Repository"
        let author = (dict["author"] as? String) ?? ""
        let tweaksRaw = (dict["tweaks"] as? [[String: Any]]) ?? []
        var tweaks: [RepoTweakEntry] = []
        for t in tweaksRaw {
            guard let id = t["id"] as? String, let name = t["name"] as? String,
                  let scriptURL = t["scriptURL"] as? String else { continue }
            tweaks.append(RepoTweakEntry(
                id: id,
                name: name,
                description: (t["description"] as? String) ?? "",
                version: (t["version"] as? String) ?? "",
                scriptURL: scriptURL,
                symbol: t["symbol"] as? String,
                author: t["author"] as? String,
                minIOS: t["minIOS"] as? String,
                maxIOS: t["maxIOS"] as? String,
                compatibilityNote: t["compatibilityNote"] as? String,
                unsupportedMessage: t["unsupportedMessage"] as? String
            ))
        }
        return RepoSource(url: url, repoName: repoName, author: author, tweaks: tweaks)
    }

    private func persist() {
        let d = UserDefaults.standard
        let urls = sources.map(\.url)
        var caches: [String: Any] = [:]
        for source in sources {
            var tweaks: [[String: Any]] = []
            for t in source.tweaks {
                var dict: [String: Any] = [
                    "id": t.id,
                    "name": t.name,
                    "description": t.description,
                    "version": t.version,
                    "scriptURL": t.scriptURL
                ]
                if let v = t.symbol { dict["symbol"] = v }
                if let v = t.author { dict["author"] = v }
                if let v = t.minIOS { dict["minIOS"] = v }
                if let v = t.maxIOS { dict["maxIOS"] = v }
                if let v = t.compatibilityNote { dict["compatibilityNote"] = v }
                if let v = t.unsupportedMessage { dict["unsupportedMessage"] = v }
                tweaks.append(dict)
            }
            caches[source.url] = ["repoName": source.repoName, "author": source.author, "tweaks": tweaks]
        }
        d.set(urls, forKey: Self.urlsKey)
        d.set(caches, forKey: Self.cachesKey)
        d.synchronize()
        revision &+= 1
    }

    // MARK: - Seeding / URLs

    func seedDefaultRepos() {
        let d = UserDefaults.standard
        var changed = false
        let removedByUser = d.string(forKey: Self.defaultRepoRemovedKey) == Self.defaultRepoURL
        if !removedByUser && !sources.contains(where: { $0.url == Self.defaultRepoURL }) {
            sources.append(RepoSource(url: Self.defaultRepoURL,
                                      repoName: "MinePlayer16's Repository",
                                      author: "MinePlayer16/Iggy05",
                                      tweaks: []))
            changed = true
        }
        let seed = d.string(forKey: Self.defaultSeedVersionKey) ?? ""
        if seed != Self.defaultSeedVersion {
            d.set(Self.defaultSeedVersion, forKey: Self.defaultSeedVersionKey)
            changed = true
        }
        if changed { persist() }
    }

    static func isHTTPS(_ string: String) -> Bool {
        guard let comps = URLComponents(string: string) else { return false }
        return comps.scheme?.lowercased() == "https" && (comps.host?.isEmpty == false)
    }

    func refreshSource(url: String, addIfMissing: Bool, completion: ((Bool, String) -> Void)? = nil) {
        guard Self.isHTTPS(url) else {
            finishCompletion(completion, false, "Repository URL must be HTTPS.")
            return
        }
        guard sourcesEnabled else {
            finishCompletion(completion, false, "Repo sources are turned off.")
            return
        }
        if !addIfMissing && !sources.contains(where: { $0.url == url }) {
            finishCompletion(completion, false, "Source is not configured.")
            return
        }
        let gen = bumpFetchGeneration(url)
        guard let request = Self.makeRequest(url: url, timeout: 20) else {
            finishCompletion(completion, false, "Repository URL is invalid.")
            return
        }
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.finishOnMain(completion, false, error.localizedDescription)
                return
            }
            if let http = response as? HTTPURLResponse {
                guard (200..<300).contains(http.statusCode) else {
                    self.finishOnMain(completion, false, "Repository returned HTTP \(http.statusCode).")
                    return
                }
                let ctype = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if ctype.contains("text/html") {
                    self.finishOnMain(completion, false, "Repository did not return JSON.")
                    return
                }
            }
            guard let data, !data.isEmpty, data.count <= Self.maxRepoBytes else {
                self.finishOnMain(completion, false, "Repository JSON is empty or too large.")
                return
            }
            guard let json = try? JSONSerialization.jsonObject(with: data, options: []),
                  let sanitized = Self.sanitizedRepo(json) else {
                self.finishOnMain(completion, false, "Repository JSON is invalid.")
                return
            }
            // Download every listed script off-main before publishing the feed.
            var downloaded: [String: String] = [:]
            var budget = Self.maxRepoScriptBytes
            var allScriptsOK = true
            for tweak in sanitized.tweaks {
                guard budget > 0 else {
                    allScriptsOK = false
                    continue
                }
                let limit = min(Self.maxScriptBytes, budget)
                let result = Self.downloadScriptSync(url: url, tweakID: tweak.id,
                                                     scriptURL: tweak.scriptURL,
                                                     maxBytes: limit, timeout: 20)
                if result.ok, let script = result.script {
                    downloaded[tweak.id] = script
                    budget -= script.utf8.count
                } else {
                    allScriptsOK = false
                }
            }
            DispatchQueue.main.async {
                guard self.fetchGeneration[url] == gen else {
                    completion?(false, "A newer refresh of this source replaced this one.")
                    return
                }
                if !addIfMissing && !self.sources.contains(where: { $0.url == url }) {
                    completion?(false, "Source was removed during refresh.")
                    return
                }
                let d = UserDefaults.standard
                let now = Date().timeIntervalSince1970
                if let old = self.sources.first(where: { $0.url == url }) {
                    // Detect removed tweaks and clean their per-tweak state.
                    let newIDs = Set(sanitized.tweaks.map(\.id))
                    for oldTweak in old.tweaks where !newIDs.contains(oldTweak.id) {
                        self.forgetTweakState(url: url, tweakID: oldTweak.id)
                    }
                }
                for tweak in sanitized.tweaks {
                    let key = Self.storageKey(url: url, tweakID: tweak.id)
                    let seenKey = "RepoTweakSeen_" + key
                    let oldVersion = d.string(forKey: Self.installedVersionKey(url: url, tweakID: tweak.id))
                    if oldVersion == nil || oldVersion != tweak.version || d.double(forKey: seenKey) == 0 {
                        d.set(now, forKey: seenKey)
                    }
                    if let script = downloaded[tweak.id] {
                        let scriptKey = Self.scriptKey(url: url, tweakID: tweak.id)
                        let srcKey = Self.scriptSourceKey(url: url, tweakID: tweak.id)
                        d.set(script, forKey: scriptKey)
                        d.set(tweak.scriptURL, forKey: srcKey)
                    } else if d.string(forKey: Self.scriptSourceKey(url: url, tweakID: tweak.id)) != tweak.scriptURL {
                        // New script URL failed to download: old cached code is
                        // no longer current and must not run under the new entry.
                        d.removeObject(forKey: Self.scriptSourceKey(url: url, tweakID: tweak.id))
                    }
                }
                let newSource = RepoSource(url: url, repoName: sanitized.repoName,
                                           author: sanitized.author, tweaks: sanitized.tweaks)
                if let idx = self.sources.firstIndex(where: { $0.url == url }) {
                    self.sources[idx] = newSource
                } else {
                    self.sources.append(newSource)
                }
                self.persist()
                let message = allScriptsOK ? "Refreshed." : "Refreshed, but one or more scripts failed to download."
                self.statusMessage = "\(newSource.repoName): \(message)"
                cyLog("RepoTweaks refreshed \(url): \(message)")
                completion?(allScriptsOK, message)
            }
        }
        task.resume()
    }

    func addSource(url: String, completion: ((Bool, String) -> Void)? = nil) {
        refreshSource(url: url, addIfMissing: true, completion: completion)
    }

    func refreshAll(completion: ((String) -> Void)? = nil) {
        seedDefaultRepos()
        let urls = sources.map(\.url)
        guard !urls.isEmpty else {
            completion?("No repository sources are configured.")
            return
        }
        refreshing = true
        let group = DispatchGroup()
        var successes = 0
        var failures = 0
        var messages: [String] = []
        let resultLock = NSLock()
        for url in urls {
            group.enter()
            refreshSource(url: url, addIfMissing: false) { ok, message in
                resultLock.lock()
                if ok { successes += 1 } else {
                    failures += 1
                    if !message.isEmpty { messages.append("\(url) — \(message)") }
                }
                resultLock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.refreshing = false
            let summary: String
            if failures == 0 {
                summary = "All sources refreshed."
            } else if successes > 0 {
                summary = "Refreshed \(successes) source(s); \(failures) failed."
            } else {
                summary = messages.isEmpty ? "All configured sources failed to refresh." : messages.joined(separator: "\n")
            }
            self?.statusMessage = summary
            completion?(summary)
        }
    }

    func removeSource(url: String) {
        if let source = sources.first(where: { $0.url == url }) {
            for tweak in source.tweaks {
                stopTweak(url: url, tweakID: tweak.id)
                forgetTweakState(url: url, tweakID: tweak.id)
            }
        }
        sources.removeAll { $0.url == url }
        if url == Self.defaultRepoURL {
            UserDefaults.standard.set(url, forKey: Self.defaultRepoRemovedKey)
        }
        persist()
        cyLog("RepoTweaks removed source \(url)")
    }

    private func forgetTweakState(url: String, tweakID: String) {
        let d = UserDefaults.standard
        d.removeObject(forKey: Self.enabledKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.scriptKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.scriptSourceKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.valuesKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.installedVersionKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.installedScriptHashKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.seenKey(url: url, tweakID: tweakID))
        if QuickLoaderStore.repoURL == url && QuickLoaderStore.tweakID == tweakID {
            QuickLoaderStore.clear()
        }
        d.synchronize()
    }

    // MARK: - Feed sanitizing

    private static func stringOrEmpty(_ value: Any?) -> String {
        (value as? String) ?? ""
    }

    static func sanitizedRepo(_ raw: Any) -> RepoSource? {
        guard let dict = raw as? [String: Any],
              let rawTweaks = dict["tweaks"] as? [Any] else { return nil }
        var tweaks: [RepoTweakEntry] = []
        var seen = Set<String>()
        for entry in rawTweaks {
            if tweaks.count >= maxTweaksPerRepo { break }
            guard let t = entry as? [String: Any] else { continue }
            let id = stringOrEmpty(t["id"])
            let name = stringOrEmpty(t["name"])
            let scriptURL = stringOrEmpty(t["scriptURL"])
            guard !id.isEmpty, !name.isEmpty, !scriptURL.isEmpty, isHTTPS(scriptURL) else { continue }
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            let symbol = stringOrEmpty(t["symbol"])
            let author = stringOrEmpty(t["author"])
            let minIOS = stringOrEmpty(t["minIOS"])
            let maxIOS = stringOrEmpty(t["maxIOS"])
            let note = stringOrEmpty(t["compatibilityNote"])
            let unsupported = stringOrEmpty(t["unsupportedMessage"])
            tweaks.append(RepoTweakEntry(
                id: id,
                name: name,
                description: stringOrEmpty(t["description"]),
                version: stringOrEmpty(t["version"]),
                scriptURL: scriptURL,
                symbol: symbol.isEmpty ? nil : symbol,
                author: author.isEmpty ? nil : author,
                minIOS: minIOS.isEmpty ? nil : minIOS,
                maxIOS: maxIOS.isEmpty ? nil : maxIOS,
                compatibilityNote: note.isEmpty ? nil : note,
                unsupportedMessage: unsupported.isEmpty ? nil : unsupported
            ))
        }
        guard !tweaks.isEmpty else { return nil }
        let repoName = stringOrEmpty(dict["repoName"])
        return RepoSource(url: "", repoName: repoName.isEmpty ? "Repository" : repoName,
                          author: stringOrEmpty(dict["author"]), tweaks: tweaks)
    }

    // MARK: - Networking helpers

    private static func makeRequest(url: String, timeout: TimeInterval) -> URLRequest? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("lara-f2", forHTTPHeaderField: "User-Agent")
        return req
    }

    private static func downloadScriptSync(url: String, tweakID: String, scriptURL: String,
                                           maxBytes: Int, timeout: TimeInterval) -> (ok: Bool, script: String?) {
        guard isHTTPS(scriptURL), let u = URL(string: scriptURL) else { return (false, nil) }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("application/javascript, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("lara-f2", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        var script: String?
        let task = URLSession.shared.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            if error != nil { return }
            if let http = response as? HTTPURLResponse {
                guard (200..<300).contains(http.statusCode) else { return }
                let ctype = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if ctype.contains("text/html") { return }
            }
            guard let data, !data.isEmpty, data.count <= maxBytes,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
            ok = true
            script = text
        }
        task.resume()
        _ = sem.wait(timeout: .now() + timeout + 5)
        return (ok, script)
    }

    private func bumpFetchGeneration(_ url: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let next = (fetchGeneration[url] ?? 0) + 1
        fetchGeneration[url] = next
        return next
    }

    private func finishCompletion(_ completion: ((Bool, String) -> Void)?, _ ok: Bool, _ message: String) {
        DispatchQueue.main.async { completion?(ok, message) }
    }

    private func finishOnMain(_ completion: ((Bool, String) -> Void)?, _ ok: Bool, _ message: String) {
        DispatchQueue.main.async { completion?(ok, message) }
    }

    // MARK: - Tweak state queries

    func source(for url: String) -> RepoSource? {
        sources.first { $0.url == url }
    }

    func tweak(url: String, tweakID: String) -> (RepoSource, RepoTweakEntry)? {
        guard let source = source(for: url),
              let tweak = source.tweaks.first(where: { $0.id == tweakID }) else { return nil }
        return (source, tweak)
    }

    func cachedScript(url: String, tweakID: String) -> String? {
        UserDefaults.standard.string(forKey: Self.scriptKey(url: url, tweakID: tweakID))
    }

    func cachedScriptIsCurrent(url: String, tweakID: String) -> Bool {
        guard let (_, tweak) = tweak(url: url, tweakID: tweakID) else { return false }
        let d = UserDefaults.standard
        guard let storedSource = d.string(forKey: Self.scriptSourceKey(url: url, tweakID: tweakID)),
              storedSource == tweak.scriptURL,
              let script = d.string(forKey: Self.scriptKey(url: url, tweakID: tweakID)),
              !script.isEmpty else { return false }
        return true
    }

    func values(url: String, tweakID: String) -> [String: String] {
        let raw = (UserDefaults.standard.dictionary(forKey: Self.valuesKey(url: url, tweakID: tweakID)) ?? [:])
        var out: [String: String] = [:]
        for (k, v) in raw { if let s = v as? String { out[k] = s } }
        return out
    }

    func setValues(_ values: [String: String], url: String, tweakID: String) {
        UserDefaults.standard.set(values, forKey: Self.valuesKey(url: url, tweakID: tweakID))
    }

    func params(url: String, tweakID: String) -> [JSTweakParam] {
        guard let script = cachedScript(url: url, tweakID: tweakID) else { return [] }
        return JSTweakParams.parse(script)
    }

    func isInstalled(url: String, tweakID: String) -> Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: Self.enabledKey(url: url, tweakID: tweakID)) &&
            !(d.string(forKey: Self.scriptKey(url: url, tweakID: tweakID)) ?? "").isEmpty
    }

    func installedVersion(url: String, tweakID: String) -> String? {
        UserDefaults.standard.string(forKey: Self.installedVersionKey(url: url, tweakID: tweakID))
    }

    func hasUpdate(url: String, tweak: RepoTweakEntry) -> Bool {
        guard isInstalled(url: url, tweakID: tweak.id) else { return false }
        let d = UserDefaults.standard
        if let installed = d.string(forKey: Self.installedVersionKey(url: url, tweakID: tweak.id)),
           !tweak.version.isEmpty,
           Self.compareVersions(tweak.version, installed) == .orderedDescending {
            return true
        }
        if let installedHash = d.string(forKey: Self.installedScriptHashKey(url: url, tweakID: tweak.id)),
           let script = d.string(forKey: Self.scriptKey(url: url, tweakID: tweak.id)),
           !script.isEmpty {
            return installedHash != Self.hashScript(script)
        }
        return false
    }

    var availableUpdateCount: Int {
        var count = 0
        for source in sources {
            for tweak in source.tweaks where hasUpdate(url: source.url, tweak: tweak) {
                count += 1
            }
        }
        return count
    }

    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        if a.isEmpty && b.isEmpty { return .orderedSame }
        if a.isEmpty { return .orderedAscending }
        if b.isEmpty { return .orderedDescending }
        return a.compare(b, options: .numeric)
    }

    static func hashScript(_ script: String) -> String {
        let digest = SHA256.hash(data: Data(script.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func compatibilityNote(_ tweak: RepoTweakEntry) -> String? {
        if let note = tweak.compatibilityNote, !note.isEmpty { return note }
        if let minIOS = tweak.minIOS, let maxIOS = tweak.maxIOS {
            return "Tested on iOS \(minIOS)–\(maxIOS)"
        }
        if let maxIOS = tweak.maxIOS { return "Tested on iOS \(maxIOS) and below" }
        if let minIOS = tweak.minIOS { return "Requires iOS \(minIOS) or newer" }
        return nil
    }

    static func scriptRequiresNativeBridge(_ script: String) -> Bool {
        script.contains("nativeCallBuff") || script.contains("runOnMainEvaluate") || script.contains("Native.callSymbol")
    }

    // MARK: - Install / run / stop

    private func startEngine(url: String, tweak: RepoTweakEntry, script: String, values: [String: String]) {
        let key = Self.storageKey(url: url, tweakID: tweak.id)
        let work = {
            let compiled = JSTweakParams.compile(script: script, values: values)
            self.setValues(compiled.values, url: url, tweakID: tweak.id)
            let engine = self.engines[key] ?? JSTweakEngine(label: "repo.\(key.prefix(12))")
            self.engines[key] = engine
            self.runningKeys.insert(key)
            engine.run(script: compiled.code, name: tweak.name, values: compiled.values) { [weak self] ok in
                if !ok || !engine.hasActiveTimers {
                    self?.runningKeys.remove(key)
                    self?.revision &+= 1
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }

    func installTweakSync(url: String, tweak: RepoTweakEntry) -> Bool {
        guard sourcesEnabled else {
            cyLog("Repo sources are turned off.")
            return false
        }
        let d = UserDefaults.standard
        let scriptKey = Self.scriptKey(url: url, tweakID: tweak.id)
        let srcKey = Self.scriptSourceKey(url: url, tweakID: tweak.id)
        var script = d.string(forKey: scriptKey)
        let current = cachedScriptIsCurrent(url: url, tweakID: tweak.id)
        if !current || script == nil {
            let result = Self.downloadScriptSync(url: url, tweakID: tweak.id,
                                                 scriptURL: tweak.scriptURL,
                                                 maxBytes: Self.maxScriptBytes, timeout: 20)
            guard result.ok, let downloaded = result.script else {
                cyLog("RepoTweaks: failed to download script for \(tweak.name)")
                return false
            }
            script = downloaded
            d.set(downloaded, forKey: scriptKey)
            d.set(tweak.scriptURL, forKey: srcKey)
        }
        guard let finalScript = script, !finalScript.isEmpty else { return false }
        if Self.scriptRequiresNativeBridge(finalScript) {
            cyLog("RepoTweaks: \(tweak.name) needs a native bridge not present in lara")
            return false
        }
        let params = JSTweakParams.parse(finalScript)
        let resolvedValues = JSTweakParams.defaultValues(for: params, existing: values(url: url, tweakID: tweak.id))
        setValues(resolvedValues, url: url, tweakID: tweak.id)
        d.set(true, forKey: Self.enabledKey(url: url, tweakID: tweak.id))
        d.set(tweak.version, forKey: Self.installedVersionKey(url: url, tweakID: tweak.id))
        d.set(Self.hashScript(finalScript), forKey: Self.installedScriptHashKey(url: url, tweakID: tweak.id))
        d.set(Date().timeIntervalSince1970, forKey: Self.seenKey(url: url, tweakID: tweak.id))
        d.synchronize()
        startEngine(url: url, tweak: tweak, script: finalScript, values: resolvedValues)
        cyLog("RepoTweaks installed \(tweak.name) (\(tweak.version))")
        DispatchQueue.main.async { self.revision &+= 1 }
        return true
    }

    func installTweak(url: String, tweak: RepoTweakEntry, completion: ((Bool) -> Void)? = nil) {
        guard sourcesEnabled else { completion?(false); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = self.installTweakSync(url: url, tweak: tweak)
            DispatchQueue.main.async { completion?(ok) }
        }
    }

    func uninstallTweakSync(url: String, tweakID: String) {
        stopTweak(url: url, tweakID: tweakID)
        let d = UserDefaults.standard
        d.set(false, forKey: Self.enabledKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.installedVersionKey(url: url, tweakID: tweakID))
        d.removeObject(forKey: Self.installedScriptHashKey(url: url, tweakID: tweakID))
        d.synchronize()
        if QuickLoaderStore.repoURL == url && QuickLoaderStore.tweakID == tweakID {
            QuickLoaderStore.clear()
        }
        cyLog("RepoTweaks uninstalled \(tweakID)")
        DispatchQueue.main.async { self.revision &+= 1 }
    }

    func uninstallTweak(url: String, tweakID: String, completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.uninstallTweakSync(url: url, tweakID: tweakID)
            DispatchQueue.main.async { completion?() }
        }
    }

    func stopTweak(url: String, tweakID: String) {
        let key = Self.storageKey(url: url, tweakID: tweakID)
        let work = {
            if let engine = self.engines[key] {
                engine.stop()
                self.engines.removeValue(forKey: key)
            }
            self.runningKeys.remove(key)
            self.revision &+= 1
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func stopAll() {
        let work = {
            for (_, engine) in self.engines { engine.stop() }
            self.engines.removeAll()
            self.runningKeys.removeAll()
            self.revision &+= 1
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func runEnabledTweaks() {
        stopAll()
        var started = 0
        for source in sources {
            for tweak in source.tweaks {
                let d = UserDefaults.standard
                guard d.bool(forKey: Self.enabledKey(url: source.url, tweakID: tweak.id)) else { continue }
                guard cachedScriptIsCurrent(url: source.url, tweakID: tweak.id),
                      let script = cachedScript(url: source.url, tweakID: tweak.id),
                      !Self.scriptRequiresNativeBridge(script) else {
                    cyLog("RepoTweaks: skipping \(tweak.name) (script missing or out of date)")
                    continue
                }
                let params = JSTweakParams.parse(script)
                let vals = JSTweakParams.defaultValues(for: params, existing: values(url: source.url, tweakID: tweak.id))
                startEngine(url: source.url, tweak: tweak, script: script, values: vals)
                started += 1
            }
        }
        cyLog("RepoTweaks started \(started) enabled tweak(s)")
    }
}
