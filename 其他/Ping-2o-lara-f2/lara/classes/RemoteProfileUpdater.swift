//
//  RemoteProfileUpdater.swift
//  lara
//
//  Profile-only signed offsets distribution:
//  - offsets come from the static profile mirror first, with the old Worker
//    (https://lara-f2.pages.dev/v1) only as a rare fallback
//  - Ed25519 signature verified with the embedded key (CryptoKit)
//  - cache in Library/Caches/offsets_profiles; startup uses a valid cache
//    within a jittered TTL with zero network requests
//  - network is contacted only when the cache is missing/expired/invalid or on
//    explicit manual refresh; conditional ETag requests are used only then
//  - negative cache for 404/unsupported builds; cleared on app update/manual refresh
//  - no bundled profiles, no hardcoded/fallback offsets; invalid/unsigned
//    profiles are rejected and never overwrite the cache
//

import Foundation
import CryptoKit

@_cdecl("lara_swift_ed25519_verify")
public func lara_swift_ed25519_verify(_ pub: UnsafePointer<UInt8>,
                                      _ msg: UnsafePointer<UInt8>,
                                      _ msgLen: Int,
                                      _ sig: UnsafePointer<UInt8>,
                                      _ sigLen: Int) -> Bool {
    guard sigLen == 64 else { return false }
    let keyData = Data(bytes: pub, count: 32)
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return false }
    let signature = Data(bytes: sig, count: sigLen)
    let message = Data(bytes: msg, count: msgLen)
    return key.isValidSignature(signature, for: message)
}

final class RemoteProfileUpdater {
    static let shared = RemoteProfileUpdater()

    // Primary static profile mirror (outside Worker invocations). Updated once
    // the static host is published; -profilebase / UserDefaults override it for
    // diagnostics. The old Worker is kept only as a fallback when the static
    // host is unavailable (transport/5xx), not for ordinary 404s.
    static let staticPrimaryBase = "https://lara-f2-profiles.pages.dev/v1"
    static let workerFallbackBase = "https://lara-f2.pages.dev/v1"

    private let session: URLSession
    private let fetchLock = NSLock()
    private let counterLock = NSLock()
    private var requestCountValue = 0
    private var startupCompleted = false
    private var startupResultValue = false

    private static let cacheMetaVersion = 2

    private struct CacheMeta {
        let appTag: String
        let fetchedAt: TimeInterval
        let ttl: TimeInterval
        let version: Int

        func expired(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
            return now >= fetchedAt + ttl
        }
    }

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.httpAdditionalHeaders = ["User-Agent": "lara/0.2"]
        session = URLSession(configuration: cfg)
    }

    // MARK: - C bridge helpers

    private func currentIdentity() -> (machine: String, build: String, uuid: String) {
        let m = String(cString: lara_profile_current_machine())
        let b = String(cString: lara_profile_current_build())
        let u = String(cString: lara_profile_current_kernel_uuid())
        return (m, b, u)
    }

    private func currentAppTag() -> String {
        let v = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let b = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(v)(\(b))"
    }

    private func launchArg(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private func requestCount() -> Int {
        counterLock.lock()
        let v = requestCountValue
        counterLock.unlock()
        return v
    }

    private func noteRequest() {
        counterLock.lock()
        requestCountValue += 1
        counterLock.unlock()
    }

    private func cachePaths(machine: String, build: String) -> (profile: URL, etag: URL, source: URL, meta: URL, negative: URL) {
        let p: String = machine.withCString { m in
            build.withCString { b in
                String(cString: lara_profile_cached_path(m, b))
            }
        }
        let prof = URL(fileURLWithPath: p)
        let dir = prof.deletingLastPathComponent()
        let etag = dir.appendingPathComponent("\(machine)-\(build).etag")
        let source = dir.appendingPathComponent("\(machine)-\(build).source")
        let meta = dir.appendingPathComponent("\(machine)-\(build).meta")
        let negative = dir.appendingPathComponent("\(machine)-\(build).negative")
        return (prof, etag, source, meta, negative)
    }

    private func readMeta(_ url: URL) -> CacheMeta? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        guard let app = values["app"],
              let fetched = Double(values["fetched"] ?? ""),
              let ttl = Double(values["ttl"] ?? ""),
              fetched > 0, ttl > 0 else { return nil }
        let version = Int(values["v"] ?? "") ?? 0
        return CacheMeta(appTag: app, fetchedAt: fetched, ttl: ttl, version: version)
    }

    private func writeMeta(_ meta: CacheMeta, to url: URL) {
        let text = String(format: "v=%d\napp=%@\nfetched=%.0f\nttl=%.0f\n",
                          meta.version, meta.appTag, meta.fetchedAt, meta.ttl)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func profileTTL() -> TimeInterval {
        if let s = launchArg("-profilettl"), let v = Double(s), v > 0 {
            return v
        }
        // 48h +/- 12h random per fetch (36..60h).
        return TimeInterval(Int.random(in: 36...60) * 3600)
    }

    private func negativeTTL() -> TimeInterval {
        // Keep a short negative cache only for a current-version/current-build
        // 404. A profile published shortly afterwards must become reachable on
        // the next launch (old builds cached 12-24h and could strand devices
        // across app updates/reboots, #109).
        return 900
    }

    private func purgeStaleCacheArtifacts(appTag: String) {
        let p: String = {
            let (machine, build, _) = currentIdentity()
            return machine.withCString { m in
                build.withCString { b in String(cString: lara_profile_cached_path(m, b)) }
            }
        }()
        let dir = URL(fileURLWithPath: p).deletingLastPathComponent()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        var removed = 0
        for url in items {
            let name = url.lastPathComponent
            guard name.hasSuffix(".negative") || name.hasSuffix(".meta") || name.hasSuffix(".etag") else { continue }
            let meta = readMeta(url)
            if name.hasSuffix(".negative") {
                // A negative marker is valid only for the exact current app
                // version/build and current cache format; anything older is
                // ignored and deleted on startup.
                if meta == nil || meta!.version != Self.cacheMetaVersion || meta!.appTag != appTag {
                    try? fm.removeItem(at: url)
                    removed += 1
                }
            } else if name.hasSuffix(".meta") {
                if let meta, meta.appTag != appTag || meta.version != Self.cacheMetaVersion {
                    // Do not delete the profile body: keep it as offline
                    // fallback; startup will force one unconditional refresh.
                    try? fm.removeItem(at: url)
                    let etag = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: ".meta", with: ".etag"))
                    try? fm.removeItem(at: etag)
                    removed += 1
                }
            }
        }
        if removed > 0 {
            print("[remote] cache migration removed=\(removed) appTag=\(appTag)")
            fflush(stdout)
        }
    }

    private func verifySigned(_ data: Data, machine: String, build: String, apply: Bool = false) -> (Bool, String) {
        var err = [CChar](repeating: 0, count: 256)
        let ok: Bool = data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return err.withUnsafeMutableBufferPointer { eb in
                machine.withCString { m in
                    build.withCString { b in
                        lara_profile_verify_signed_bytes(ptr, raw.count, m, b, apply,
                                                         eb.baseAddress, eb.count)
                    }
                }
            }
        }
        let e = String(cString: err)
        return (ok, e)
    }

    private func verifyCached(machine: String, build: String) -> (Bool, String) {
        var err = [CChar](repeating: 0, count: 256)
        let ok: Bool = err.withUnsafeMutableBufferPointer { eb in
            machine.withCString { m in
                build.withCString { b in
                    lara_profile_load_cached_signed(m, b, false, eb.baseAddress, eb.count)
                }
            }
        }
        return (ok, String(cString: err))
    }

    private func encodedPathSegment(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func configuredBaseURLs() -> [String] {
        var bases: [String] = []
        if let override = launchArg("-profilebase") ?? UserDefaults.standard.string(forKey: "laraProfileBaseURL"),
           !override.isEmpty {
            var bases = [override.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
            if let fb = launchArg("-profilefallback"), !fb.isEmpty {
                let trimmed = fb.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if trimmed.caseInsensitiveCompare(bases[0]) != .orderedSame {
                    bases.append(trimmed)
                }
            }
            return bases
        }
        bases.append(Self.staticPrimaryBase)
        let fallback = Self.workerFallbackBase
        if !bases.contains(where: { $0.caseInsensitiveCompare(fallback) == .orderedSame }) {
            bases.append(fallback)
        }
        return bases
    }

    private func profileURLs(machine: String, build: String, mode: String) -> [String] {
        let m = encodedPathSegment(machine)
        let b = encodedPathSegment(build)
        if mode == "offline" {
            return ["http://127.0.0.1:9/v1/profile/\(m)/\(b).json"]
        }
        return configuredBaseURLs().map { "\($0)/profile/\(m)/\(b).json" }
    }

    // MARK: - HTTP

    private struct FetchResult {
        let status: Int
        let data: Data?
        let etag: String?
        let error: String
    }

    private func fetchOnce(urlString: String, etag: String?, timeout: TimeInterval) -> FetchResult {
        guard let url = URL(string: urlString) else {
            return FetchResult(status: 0, data: nil, etag: nil, error: "bad-url")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        // Always bypass the system URLCache (including manual Refresh): this
        // class owns TTL/meta decisions and ETag/If-None-Match revalidation.
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let e = etag, !e.isEmpty {
            req.setValue(e, forHTTPHeaderField: "If-None-Match")
        }
        noteRequest()
        let sem = DispatchSemaphore(value: 0)
        var result = FetchResult(status: 0, data: nil, etag: nil, error: "no-response")
        let task = session.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            if let error = error {
                result = FetchResult(status: 0, data: nil, etag: nil, error: error.localizedDescription)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                result = FetchResult(status: 0, data: nil, etag: nil, error: "not-http")
                return
            }
            let et = http.value(forHTTPHeaderField: "ETag")
            result = FetchResult(status: http.statusCode, data: data, etag: et, error: "")
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 2) == .timedOut {
            task.cancel()
            return FetchResult(status: 0, data: nil, etag: nil, error: "timeout")
        }
        return result
    }

    // MARK: - Optional index diagnostic (never called on startup)

    @discardableResult
    func runIndexDiagnostic() -> String {
        fetchLock.lock()
        defer { fetchLock.unlock() }
        let startReq = requestCount()
        for base in configuredBaseURLs() {
            let u = "\(base)/index.json"
            let r = fetchOnce(urlString: u, etag: nil, timeout: 5)
            if r.status == 200, let d = r.data,
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let builds = obj["builds"] as? [Any] {
                print("[remote] index diagnostic url=\(u) status=200 builds=\(builds.count) network_requests=\(requestCount() - startReq)")
                fflush(stdout)
                return "index-ok:\(builds.count)"
            }
            print("[remote] index diagnostic url=\(u) status=\(r.status) err=\(r.error)")
            fflush(stdout)
        }
        print("[remote] index diagnostic unavailable network_requests=\(requestCount() - startReq)")
        fflush(stdout)
        return "index-unavailable"
    }

    // MARK: - Main update

    @discardableResult
    private func runUpdate(mode: String, timeout: TimeInterval = 8, forceUnconditional: Bool = false) -> (ok: Bool, status: String) {
        let (machine, build, uuid) = currentIdentity()
        print("[remote] start mode=\(mode) machine=\(machine) build=\(build) kernel_uuid=\(uuid) key=\(String(cString: lara_profile_pubkey_fpr()))")
        fflush(stdout)

        let paths = cachePaths(machine: machine, build: build)
        var cachedEtag = ""
        // Only send If-None-Match when the matching cached profile file exists.
        // An older build's ETag file can outlive/rename the profile path; a 304
        // without a local body must never be treated as a cache hit.
        if !forceUnconditional,
           FileManager.default.fileExists(atPath: paths.profile.path),
           let s = try? String(contentsOf: paths.etag, encoding: .utf8) {
            cachedEtag = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let urls = profileURLs(machine: machine, build: build, mode: mode)
        var lastErr = "no-url"
        var saw404 = false
        var only404 = true
        for (_, url) in urls.enumerated() {
            let etag = cachedEtag
            var r = fetchOnce(urlString: url, etag: etag, timeout: timeout)
            if r.status == 304 {
                let (cok, cerr) = verifyCached(machine: machine, build: build)
                print("[remote] ETAG HIT url=\(url) etag=\(cachedEtag) cache_verify=\(cok ? 1 : 0) err=\(cerr)")
                fflush(stdout)
                if cok {
                    writeMeta(CacheMeta(appTag: currentAppTag(),
                                        fetchedAt: Date().timeIntervalSince1970,
                                        ttl: profileTTL(),
                                        version: Self.cacheMetaVersion), to: paths.meta)
                    try? FileManager.default.removeItem(at: paths.negative)
                    return (true, "etag-hit")
                }
                // Stale ETag (profile path/version changed or body missing):
                // drop the ETag and unconditionally refetch the full profile once.
                print("[remote] ETAG STALE cache_verify=0 err=\(cerr); refetching unconditionally")
                fflush(stdout)
                try? FileManager.default.removeItem(at: paths.etag)
                cachedEtag = ""
                r = fetchOnce(urlString: url, etag: nil, timeout: timeout)
                if r.status == 304 {
                    lastErr = "304-after-unconditional"
                    only404 = false
                    continue
                }
            }
            if r.status == 404 {
                print("[remote] fetch fail url=\(url) status=404 (not-found); trying next base if available")
                fflush(stdout)
                lastErr = "http-404"
                saw404 = true
                continue
            }
            if r.status != 200 {
                let detail = r.error.isEmpty ? "http-\(r.status)" : r.error
                print("[remote] fetch fail url=\(url) status=\(r.status) err=\(detail)")
                fflush(stdout)
                lastErr = detail
                only404 = false
                continue
            }
            guard let body = r.data, !body.isEmpty else {
                print("[remote] fetch fail url=\(url) empty-body")
                fflush(stdout)
                lastErr = "empty-body"
                only404 = false
                continue
            }
            let (ok, err) = verifySigned(body, machine: machine, build: build, apply: false)
            if !ok {
                print("[remote] REJECT url=\(url) bytes=\(body.count) reason=\(err)")
                fflush(stdout)
                lastErr = "reject:\(err)"
                only404 = false
                continue
            }
            // Atomic cache write + ETag/source/metadata.
            do {
                try FileManager.default.createDirectory(at: paths.profile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try body.write(to: paths.profile, options: .atomic)
                try (r.etag ?? "").write(to: paths.etag, atomically: true, encoding: .utf8)
                try url.write(to: paths.source, atomically: true, encoding: .utf8)
                writeMeta(CacheMeta(appTag: currentAppTag(),
                                    fetchedAt: Date().timeIntervalSince1970,
                                    ttl: profileTTL(),
                                    version: Self.cacheMetaVersion), to: paths.meta)
                try? FileManager.default.removeItem(at: paths.negative)
            } catch {
                print("[remote] cache write failed: \(error.localizedDescription)")
                fflush(stdout)
                lastErr = "cache-write-failed"
                only404 = false
                continue
            }
            let (cok, cerr) = verifyCached(machine: machine, build: build)
            print("[remote] ACCEPT url=\(url) bytes=\(body.count) etag=\((r.etag ?? "").isEmpty ? "none" : "present") cache_verify=\(cok ? 1 : 0) err=\(cerr) apply=next-restart")
            fflush(stdout)
            if cok {
                return (true, "accepted")
            }
            lastErr = "cache-verify-failed:\(cerr)"
            only404 = false
        }
        if saw404 && only404 {
            print("[remote] NO PROFILE (all bases not-found)")
            fflush(stdout)
            return (false, "not-found:http-404")
        }
        print("[remote] NO PROFILE available (unreachable/invalid) reason=\(lastErr)")
        fflush(stdout)
        return (false, "no-profile:\(lastErr)")
    }

    func ensureProfileForStartup() -> Bool {
        fetchLock.lock()
        defer { fetchLock.unlock() }
        if startupCompleted {
            print("[remote] startup already resolved result=\(startupResultValue ? 1 : 0) network_requests=0")
            fflush(stdout)
            return startupResultValue
        }
        let result = resolveProfileForStartupLocked()
        // Only latch success: a transient network failure at launch (for
        // example right after a reboot/panic while Wi-Fi is still coming up)
        // must be retryable without killing the app (#109).
        startupCompleted = result
        startupResultValue = result
        return result
    }

    private func resolveProfileForStartupLocked() -> Bool {
        clearCacheIfRequested()
        let startReq = requestCount()
        let (machine, build, _) = currentIdentity()
        let paths = cachePaths(machine: machine, build: build)
        let appTag = currentAppTag()
        let now = Date().timeIntervalSince1970
        purgeStaleCacheArtifacts(appTag: appTag)
        let (cok, cerr) = verifyCached(machine: machine, build: build)

        if cok {
            let meta = readMeta(paths.meta)
            if let meta, meta.appTag == appTag, !meta.expired(now: now) {
                let remain = max(0, meta.fetchedAt + meta.ttl - now)
                print("[remote] startup cache valid machine=\(machine) build=\(build) ttl_remaining=\(Int(remain))s network_requests=\(requestCount() - startReq)")
                fflush(stdout)
                return true
            }
            var staleReason = "no-meta"
            var forceUnconditional = false
            if let meta {
                if meta.appTag != appTag {
                    staleReason = "app-version-changed"
                    forceUnconditional = true
                } else if meta.expired(now: now) {
                    staleReason = "ttl-expired"
                }
            } else {
                // Legacy/partial cache (e.g. upgrade from v1.0.25) has no meta:
                // reset ETag/meta and make one unconditional request.
                forceUnconditional = true
            }
            if CommandLine.arguments.contains("-profilenetoffline") {
                print("[remote] startup offline cache fallback machine=\(machine) build=\(build) reason=\(staleReason) network_requests=\(requestCount() - startReq)")
                fflush(stdout)
                return true
            }
            // App version/build/cache-format change invalidates ETag/source/meta
            // so the next online launch performs one unconditional profile
            // request. The valid signed cached profile stays as offline fallback.
            if forceUnconditional {
                try? FileManager.default.removeItem(at: paths.etag)
                try? FileManager.default.removeItem(at: paths.meta)
                try? FileManager.default.removeItem(at: paths.source)
                try? FileManager.default.removeItem(at: paths.negative)
            }
            print("[remote] startup cache stale machine=\(machine) build=\(build) reason=\(staleReason); fetching profile")
            fflush(stdout)
            let r = runUpdate(mode: "startup", timeout: 6, forceUnconditional: forceUnconditional)
            let delta = requestCount() - startReq
            if r.ok {
                print("[remote] startup fetch result=1 status=\(r.status) network_requests=\(delta)")
                fflush(stdout)
                return true
            }
            print("[remote] startup fetch failed status=\(r.status); using valid cached profile (network_requests=\(delta))")
            fflush(stdout)
            return true
        }

        if CommandLine.arguments.contains("-profilenetoffline") {
            print("[remote] startup offline no valid cache machine=\(machine) build=\(build) network_requests=\(requestCount() - startReq)")
            fflush(stdout)
            return false
        }

        if let neg = readMeta(paths.negative) {
            let current = neg.version == Self.cacheMetaVersion && neg.appTag == appTag && !neg.expired(now: now)
            if current {
                let remain = max(0, neg.fetchedAt + neg.ttl - now)
                print("[remote] startup negative-cache hit machine=\(machine) build=\(build) remaining=\(Int(remain))s network_requests=\(requestCount() - startReq)")
                fflush(stdout)
                return false
            }
            print("[remote] stale negative-cache ignored machine=\(machine) build=\(build) v=\(neg.version) app=\(neg.appTag)")
            fflush(stdout)
            try? FileManager.default.removeItem(at: paths.negative)
        }

        print("[remote] startup no valid cache machine=\(machine) build=\(build) err=\(cerr); fetching profile")
        fflush(stdout)
        let r = runUpdate(mode: "startup", timeout: 6)
        let delta = requestCount() - startReq
        if !r.ok, r.status.hasPrefix("not-found") {
            let negTTL = negativeTTL()
            writeMeta(CacheMeta(appTag: appTag, fetchedAt: now, ttl: negTTL, version: Self.cacheMetaVersion), to: paths.negative)
            print("[remote] negative-cache stored machine=\(machine) build=\(build) ttl=\(Int(negTTL))s")
            fflush(stdout)
        }
        print("[remote] startup fetch result=\(r.ok ? 1 : 0) status=\(r.status) network_requests=\(delta)")
        fflush(stdout)
        return r.ok
    }

    // Manual "Refresh profile" action in Settings. Always performs exactly one
    // profile request (conditional ETag when a cached body+ETag exist), clears
    // the negative cache, and never fetches index/sha256 endpoints.
    func refreshProfile(completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.fetchLock.lock()
            let startReq = self.requestCount()
            let (machine, build, _) = self.currentIdentity()
            let paths = self.cachePaths(machine: machine, build: build)
            let appTag = self.currentAppTag()
            try? FileManager.default.removeItem(at: paths.negative)
            let r = self.runUpdate(mode: "manual", timeout: 8)
            let delta = self.requestCount() - startReq
            if !r.ok, r.status.hasPrefix("not-found") {
                self.writeMeta(CacheMeta(appTag: appTag,
                                         fetchedAt: Date().timeIntervalSince1970,
                                         ttl: self.negativeTTL(),
                                         version: Self.cacheMetaVersion), to: paths.negative)
            }
            print("[remote] manual refresh result=\(r.ok ? 1 : 0) status=\(r.status) network_requests=\(delta)")
            fflush(stdout)
            self.fetchLock.unlock()
            completion(r.ok, r.status)
        }
    }

    private func clearCacheIfRequested() {
        guard CommandLine.arguments.contains("-profileclear") else { return }
        let (machine, build, _) = currentIdentity()
        let paths = cachePaths(machine: machine, build: build)
        let fm = FileManager.default
        try? fm.removeItem(at: paths.profile)
        try? fm.removeItem(at: paths.etag)
        try? fm.removeItem(at: paths.source)
        try? fm.removeItem(at: paths.meta)
        try? fm.removeItem(at: paths.negative)
        print("[remote] cache cleared machine=\(machine) build=\(build)")
        fflush(stdout)
    }

    func runProbe(offline: Bool, bad: Bool, raw: Bool = false) -> Bool {
        fetchLock.lock()
        defer { fetchLock.unlock() }
        clearCacheIfRequested()
        let startReq = requestCount()
        let mode = offline ? "offline" : "normal"
        let r = runUpdate(mode: mode, timeout: offline ? 2 : 8)
        print("[profilenet] mode=\(mode) result=\(r.ok ? 1 : 0) status=\(r.status) network_requests=\(requestCount() - startReq)")
        fflush(stdout)
        return r.ok
    }

    // MARK: - Local signature/validation selftest

    private func loadCached(machine: String, build: String) -> Data? {
        let p: String = machine.withCString { m in
            build.withCString { b in String(cString: lara_profile_cached_path(m, b)) }
        }
        return try? Data(contentsOf: URL(fileURLWithPath: p))
    }

    func runSelfTest() -> Bool {
        fetchLock.lock()
        defer { fetchLock.unlock() }
        let machine = String(cString: lara_profile_current_machine())
        let build = String(cString: lara_profile_current_build())
        var pass = true
        func report(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("[profiletest] \(name)=\(ok ? 1 : 0) \(detail)")
            fflush(stdout)
            if !ok { pass = false }
        }
        guard let valid = loadCached(machine: machine, build: build) else {
            report("cache_loaded", false, "no cached signed profile for \(machine)/\(build)")
            return false
        }
        report("cache_loaded", true, "bytes=\(valid.count)")
        let (vok, verr) = verifySigned(valid, machine: machine, build: build)
        report("valid_accept", vok, "err=\(verr)")

        if var obj = (try? JSONSerialization.jsonObject(with: valid)) as? [String: Any],
           var sig = obj["signature_ed25519"] as? String {
            if let first = sig.first {
                sig.removeFirst()
                sig.append(first == "0" ? "1" : "0")
            }
            obj["signature_ed25519"] = sig
            if let bad = try? JSONSerialization.data(withJSONObject: obj) {
                let (ok, err) = verifySigned(bad, machine: machine, build: build)
                report("tampered_signature_reject", !ok, "err=\(err)")
            } else { report("tampered_signature_reject", false, "encode-failed") }
        } else { report("tampered_signature_reject", false, "parse-failed") }

        if var obj = (try? JSONSerialization.jsonObject(with: valid)) as? [String: Any] {
            obj["machine"] = "iPhone99,1"
            if let bad = try? JSONSerialization.data(withJSONObject: obj) {
                let (ok, err) = verifySigned(bad, machine: machine, build: build)
                report("tampered_machine_reject", !ok, "err=\(err)")
            } else { report("tampered_machine_reject", false, "encode-failed") }
        }

        if var obj = (try? JSONSerialization.jsonObject(with: valid)) as? [String: Any] {
            obj["build"] = "FAKE999"
            if let bad = try? JSONSerialization.data(withJSONObject: obj) {
                let (ok, err) = verifySigned(bad, machine: machine, build: build)
                report("tampered_build_reject", !ok, "err=\(err)")
            } else { report("tampered_build_reject", false, "encode-failed") }
        }

        if var obj = (try? JSONSerialization.jsonObject(with: valid)) as? [String: Any],
           var prof = obj["profile"] as? [String: Any],
           var lo = prof["lara_offsets"] as? [String: Any] {
            if let v = lo["off_proc_p_pid"] as? NSNumber {
                lo["off_proc_p_pid"] = NSNumber(value: v.uint64Value + 1)
                prof["lara_offsets"] = lo
                obj["profile"] = prof
                if let bad = try? JSONSerialization.data(withJSONObject: obj) {
                    let (ok, err) = verifySigned(bad, machine: machine, build: build)
                    report("tampered_payload_reject", !ok, "err=\(err)")
                } else { report("tampered_payload_reject", false, "encode-failed") }
            } else { report("tampered_payload_reject", false, "payload-shape") }
        }

        if var obj = (try? JSONSerialization.jsonObject(with: valid)) as? [String: Any] {
            obj["kernel_uuid"] = "00000000-0000-0000-0000-000000000000"
            if let bad = try? JSONSerialization.data(withJSONObject: obj) {
                let (ok, err) = verifySigned(bad, machine: machine, build: build)
                report("kernel_uuid_mismatch_reject", !ok, "err=\(err)")
            } else { report("kernel_uuid_mismatch_reject", false, "encode-failed") }
        }

        let supFake = "iPhone17,5".withCString { m in "FAKE999".withCString { b in lara_profile_supported(m, b) } }
        report("unknown_build_fail_closed", !supFake)

        // Remote validation of iPhone18,2 / 24A446 (wide-VA profile) without applying it locally.
        var r446 = FetchResult(status: 0, data: nil, etag: nil, error: "no-url")
        var usedURL = ""
        for url in profileURLs(machine: "iPhone18,2", build: "24A446", mode: "manual") {
            usedURL = url
            r446 = fetchOnce(urlString: url, etag: nil, timeout: 8)
            if r446.status == 200 { break }
        }
        if r446.status == 200, let d446 = r446.data {
            let (ok446, err446) = verifySigned(d446, machine: "iPhone18,2", build: "24A446")
            var wide = false
            if let obj = (try? JSONSerialization.jsonObject(with: d446)) as? [String: Any],
               let prof = obj["profile"] as? [String: Any],
               let ex = prof["extra_db_offsets"] as? [String: Any],
               let sb = ex["static_kernel_base"] as? NSNumber,
               let te = ex["text_exec_base"] as? NSNumber {
                let sbv = sb.uint64Value, tev = te.uint64Value
                wide = sbv >= 0xfffffe0000000000 && sbv < 0xfffffe8000000000 &&
                       tev > sbv && tev < sbv + 0x10000000
            }
            report("iphone18_2_24A446_remote", ok446 && wide, "url=\(usedURL) err=\(err446) wide_va=\(wide ? 1 : 0)")
        } else {
            report("iphone18_2_24A446_remote", false, "url=\(usedURL) http=\(r446.status) err=\(r446.error)")
        }

        let (cok, cerr) = verifyCached(machine: machine, build: build)
        print("[profiletest] cached_verify=\(cok ? 1 : 0) err=\(cerr)")
        fflush(stdout)
        print("[profiletest] result=\(pass ? 0 : 1)")
        fflush(stdout)
        return pass
    }
}
