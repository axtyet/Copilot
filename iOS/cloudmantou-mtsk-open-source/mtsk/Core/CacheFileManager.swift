//
//  CacheFileManager.swift
//  mtsk
//
//  File-based cache for legado book source JS extensions
//  Supports: cache.putFile(key, value), cache.getFile(key),
//           cache.cacheFile(url), cache.delete(key)
//

import Foundation
import CryptoKit

/// Manages file-based caching for book source JS execution
/// Mirrors legado's cache JS extension API
final class CacheFileManager: @unchecked Sendable {
    static let shared = CacheFileManager()

    private let lock = NSLock()
    private let fileManager = FileManager.default
    private let cacheDirectory: URL
    private let userDefaults: UserDefaults
    private let now: () -> Date

    init(
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        cacheDirectory: URL? = nil
    ) {
        self.userDefaults = userDefaults
        self.now = now

        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
            createCacheDirectoryIfNeeded()
        } else if let cachesDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            // Use app's caches directory
            self.cacheDirectory = cachesDir.appendingPathComponent("mtsk_js_cache", isDirectory: true)
            createCacheDirectoryIfNeeded()
        } else {
            // Fallback to temporary directory
            self.cacheDirectory = fileManager.temporaryDirectory.appendingPathComponent("mtsk_js_cache", isDirectory: true)
            createCacheDirectoryIfNeeded()
        }
    }

    private func createCacheDirectoryIfNeeded() {
        if !fileManager.fileExists(atPath: cacheDirectory.path) {
            try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true, attributes: nil)
        }
    }

    // MARK: - Public API (called from JS runtime)

    /// Store a string value to a file in cache
    /// - Parameters:
    ///   - key: the cache key (filename)
    ///   - value: the string value to store
    /// - Returns: true if successful
    @discardableResult
    func putFile(_ key: String, value: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key) else {
            return false
        }

        do {
            try value.write(to: fileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Read a string value from cache
    /// - Parameter key: the cache key (filename)
    /// - Returns: the stored value or empty string if not found
    func getFile(_ key: String) -> String {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key),
              fileManager.fileExists(atPath: fileURL.path) else {
            return ""
        }

        return (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    /// Resolve a source-visible file reference inside the managed cache root.
    /// - Parameter path: cache key or an already-issued path inside this cache root
    /// - Returns: resolved absolute file path, or empty string when the reference escapes the root
    func getFilePath(_ path: String) -> String {
        sourceFilePath(path)
    }

    /// Read raw bytes from cache.
    /// - Parameter key: the cache key (filename)
    /// - Returns: cached data or nil if not found
    func getData(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key),
              fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return try? Data(contentsOf: fileURL)
    }

    /// Read raw bytes from cache key or local path.
    /// Trusted Swift callers only: any host path is accepted, so book-source
    /// JavaScript must go through `readSourceFile` instead.
    /// - Parameter path: cache key (legacy default) or local path
    /// - Returns: raw file content, or nil if unreadable
    func readFile(_ path: String) -> Data? {
        fileURL(for: path).flatMap { url in
            do {
                return try Data(contentsOf: url)
            } catch {
                return nil
            }
        }
    }

    /// Read bytes on behalf of untrusted book-source JavaScript.
    ///
    /// Unlike `readFile`, this accepts only cache keys and paths that resolve to
    /// regular files under this manager's cache root. Resolving symlinks before
    /// checking containment prevents a link inside the cache from escaping it.
    func readSourceFile(_ reference: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = sourceFileURL(for: reference) else {
            return nil
        }
        return try? Data(contentsOf: fileURL, options: .mappedIfSafe)
    }

    /// Decode a source-visible cached text file without exposing host paths.
    func readSourceTxtFile(_ reference: String, charsetName: String? = nil) -> String {
        guard let data = readSourceFile(reference) else {
            return ""
        }
        return decodeText(data, charsetName: charsetName) ?? ""
    }

    /// Return the canonical path only when a source reference remains in cache.
    func sourceFilePath(_ reference: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return sourceFileURL(for: reference)?.path ?? ""
    }

    /// Read a text file from an absolute path, file URL, or cached file key.
    /// Trusted Swift callers only: any host path is accepted, so book-source
    /// JavaScript must go through `readSourceTxtFile` instead.
    /// - Parameters:
    ///   - path: local file path, file:// URL, or cache key returned by cacheFile/import helpers
    ///   - charsetName: optional IANA/Java charset name. When omitted, common Chinese encodings are auto-detected.
    /// - Returns: decoded text, or an empty string when the file is unavailable or decoding fails
    func readTxtFile(_ path: String, charsetName: String? = nil) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = readDataForFileReference(trimmed) else {
            return ""
        }
        return decodeText(data, charsetName: charsetName) ?? ""
    }

    /// Delete a cached file
    /// - Parameter key: the cache key (filename)
    /// - Returns: true if successful (including if file didn't exist); false for
    ///   keys naming the cache root or its parent, and for directories
    @discardableResult
    func deleteFile(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key) else {
            return false
        }
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return !fileManager.fileExists(atPath: fileURL.path)
        }
        // Cache entries are flat files. Unlinking a file or a symlink cannot
        // recurse, so a key can never take a directory tree with it.
        guard values.isRegularFile == true || values.isSymbolicLink == true else {
            return false
        }

        do {
            try fileManager.removeItem(at: fileURL)
            return true
        } catch {
            return false
        }
    }

    /// Check if a cached file exists
    /// - Parameter key: the cache key (filename)
    /// - Returns: true if file exists
    func exists(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key) else {
            return false
        }
        return fileManager.fileExists(atPath: fileURL.path)
    }

    /// Get the size of a cached file in bytes
    /// - Parameter key: the cache key (filename)
    /// - Returns: file size in bytes, or 0 if not found
    func fileSize(_ key: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: key),
              let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let size = attributes[.size] as? Int64 else {
            return 0
        }
        return size
    }

    /// Download and cache a file from URL
    /// - Parameters:
    ///   - urlString: the URL to download
    ///   - saveTime: optional save time in seconds (for expiration, not currently used)
    /// - Returns: the local cache key/filename, or empty string on failure
    func cacheFile(_ urlString: String, saveTime: Int? = nil) -> String {
        guard let url = URL(string: urlString) else {
            return ""
        }

        let key = cacheKeyFromURL(urlString)
        let sanitizedKey = sanitizeKey(key)
        let fileURL = cacheDirectory.appendingPathComponent(sanitizedKey)

        lock.lock()
        if fileManager.fileExists(atPath: fileURL.path) {
            lock.unlock()
            return sanitizedKey
        }
        lock.unlock()

        let semaphore = DispatchSemaphore(value: 0)
        let responseLock = NSLock()
        var resultData: Data?
        var resultError: Error?

        let task = URLSession.shared.dataTask(with: url) { data, _, error in
            responseLock.lock()
            resultData = data
            resultError = error
            responseLock.unlock()
            semaphore.signal()
        }
        task.resume()

        if semaphore.wait(timeout: .now() + .seconds(30)) == .timedOut {
            task.cancel()
            return ""
        }

        responseLock.lock()
        let data = resultData
        let error = resultError
        responseLock.unlock()

        guard let data, error == nil else {
            return ""
        }
        return storeDownloadedFile(data, sourceURL: urlString)
    }

    /// Download (on miss/expiry) and return a cached text file's CONTENT.
    ///
    /// Android parity (`java.cacheFile(url[, saveTime])`): both the hit and
    /// the miss branch return the decoded file text, never a cache key
    /// (oracle/cachefile-content). `saveTime` is seconds; `nil`/`0` means
    /// never expires (deadline 0, mirroring `CacheManager`).
    ///
    /// - Parameters:
    ///   - urlString: the remote text file URL (e.g. `.txt`/`.js`).
    ///   - saveTime: cache lifetime in seconds; `nil`/`0` never expires.
    ///   - fetcher: unified-transport download injected by the JS bridge.
    ///     `CacheFileManager` must not fetch via `URLSession.shared`: that
    ///     bypasses source headers/cookies/redirects (the n054 divergence).
    /// - Returns: decoded text, or `""` when the download fails (iOS bridges
    ///   return `""` instead of throwing into rule evaluation).
    func cacheFileContent(
        _ urlString: String,
        saveTime: Int? = nil,
        fetcher: (String) -> Data?
    ) -> String {
        let key = cacheKeyFromURL(urlString)
        let sanitizedKey = sanitizeKey(key)
        if !isExpired(sanitizedKey), let data = readDataForKey(sanitizedKey) {
            return decodeText(data, charsetName: nil) ?? ""
        }
        guard let data = fetcher(urlString) else {
            return ""
        }
        store(data, forKey: sanitizedKey)
        setExpiration(sanitizedKey, saveTime: saveTime)
        return decodeText(data, charsetName: nil) ?? ""
    }

    /// Persist already downloaded bytes using the same key scheme as cacheFile(url).
    /// This is used by java.downloadFile(url, headers), where networking is handled
    /// by the JS runtime so source headers, cookies, and redirects stay consistent.
    @discardableResult
    func storeDownloadedFile(_ data: Data, sourceURL: String) -> String {
        let key = cacheKeyFromURL(sourceURL)
        let sanitizedKey = sanitizeKey(key)
        let fileURL = cacheDirectory.appendingPathComponent(sanitizedKey)

        lock.lock()
        defer { lock.unlock() }

        do {
            try data.write(to: fileURL)
            return sanitizedKey
        } catch {
            return ""
        }
    }

    /// Import a JavaScript file from cache or URL
    /// - Parameter urlOrKey: either a URL to download and cache, or a local cache key
    /// - Returns: the script content, or empty string on failure
    func importScript(_ urlOrKey: String) -> String {
        // First check if it's a URL
        if urlOrKey.hasPrefix("http://") || urlOrKey.hasPrefix("https://") {
            let cachedKey = cacheKeyFromURL(urlOrKey)
            let cached = getFile(cachedKey)
            if !cached.isEmpty {
                return cached
            }
            let downloadedKey = cacheFile(urlOrKey)
            guard !downloadedKey.isEmpty else { return "" }
            return getFile(downloadedKey)
        }

        // Otherwise treat as cache key
        let cached = getFile(urlOrKey)
        if !cached.isEmpty {
            return cached
        }
        return readSourceTxtFile(urlOrKey)
    }

    /// Clear all cached files
    /// - Returns: number of files deleted
    @discardableResult
    func clearAll() -> Int {
        lock.lock()
        defer { lock.unlock() }

        var count = 0
        do {
            let files = try fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
            for file in files {
                try fileManager.removeItem(at: file)
                count += 1
            }
        } catch {
            // Ignore errors
        }
        return count
    }

    /// Get total cache size in bytes
    func totalCacheSize() -> Int64 {
        lock.lock()
        defer { lock.unlock() }

        var totalSize: Int64 = 0
        do {
            let files = try fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])
            for file in files {
                if let attributes = try? fileManager.attributesOfItem(atPath: file.path),
                   let size = attributes[.size] as? Int64 {
                    totalSize += size
                }
            }
        } catch {
            // Ignore errors
        }
        return totalSize
    }

    // MARK: - Private Helpers

    /// Deadline persistence for `cacheFileContent` (`saveTime` seconds).
    /// Absent deadline (or non-positive lifetime) means never expires,
    /// mirroring Android `CacheManager` deadline 0.
    private func expiryKey(for sanitizedKey: String) -> String {
        "mtsk.cacheFile.expiry.\(sanitizedKey)"
    }

    private func isExpired(_ sanitizedKey: String) -> Bool {
        let deadline = userDefaults.double(forKey: expiryKey(for: sanitizedKey))
        guard deadline > 0 else { return false }
        return deadline <= now().timeIntervalSince1970
    }

    private func setExpiration(_ sanitizedKey: String, saveTime: Int?) {
        let key = expiryKey(for: sanitizedKey)
        guard let saveTime, saveTime > 0 else {
            userDefaults.removeObject(forKey: key)
            return
        }
        userDefaults.set(now().timeIntervalSince1970 + Double(saveTime), forKey: key)
    }

    private func readDataForKey(_ sanitizedKey: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let fileURL = cacheDirectory.appendingPathComponent(sanitizedKey)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return try? Data(contentsOf: fileURL)
    }

    private func store(_ data: Data, forKey sanitizedKey: String) {
        lock.lock()
        defer { lock.unlock() }
        let fileURL = cacheDirectory.appendingPathComponent(sanitizedKey)
        try? data.write(to: fileURL, options: .atomic)
    }

    private func readDataForFileReference(_ path: String) -> Data? {
        guard let fileURL = fileURL(for: path) else {
            return nil
        }
        return try? Data(contentsOf: fileURL)
    }

    private func fileURL(for path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let fileURL = URL(string: trimmed), fileURL.isFileURL {
            return fileURL
        }
        if fileManager.fileExists(atPath: trimmed) {
            return URL(fileURLWithPath: trimmed)
        }

        lock.lock()
        defer { lock.unlock() }

        guard let fileURL = cacheFileURL(forKey: trimmed),
              fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return fileURL
    }

    /// Resolve a book-source reference. Caller must hold `lock`.
    private func sourceFileURL(for reference: String) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: URL
        if let url = URL(string: trimmed), url.isFileURL {
            candidate = url
        } else if (trimmed as NSString).isAbsolutePath {
            candidate = URL(fileURLWithPath: trimmed)
        } else {
            let components = trimmed
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains(where: { $0 == "." || $0 == ".." }) else {
                return nil
            }
            candidate = cacheDirectory.appendingPathComponent(sanitizeKey(trimmed))
        }

        let canonicalRoot = cacheDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let canonicalCandidate = candidate
            .standardizedFileURL
            .resolvingSymlinksInPath()

        guard isDescendant(canonicalCandidate, of: canonicalRoot),
              fileManager.fileExists(atPath: canonicalCandidate.path),
              let values = try? canonicalCandidate.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else {
            return nil
        }
        return canonicalCandidate
    }

    private func isDescendant(_ candidate: URL, of root: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return candidate.path.hasPrefix(rootPath)
    }

    private func decodeText(_ data: Data, charsetName: String?) -> String? {
        if let encoding = stringEncoding(named: charsetName) {
            return String(data: data, encoding: encoding)
        }

        for encoding in defaultTextEncodings() {
            if let text = String(data: data, encoding: encoding) {
                return text
            }
        }
        return nil
    }

    private func defaultTextEncodings() -> [String.Encoding] {
        [
            .utf8,
            gb18030Encoding(),
            big5Encoding(),
            .isoLatin1
        ]
    }

    private func stringEncoding(named rawName: String?) -> String.Encoding? {
        guard let rawName else { return nil }
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "utf-8", "utf8":
            return .utf8
        case "gbk", "gb2312", "gb-2312", "gb18030", "gb-18030":
            return gb18030Encoding()
        case "big5", "big-5":
            return big5Encoding()
        case "iso-8859-1", "latin1", "latin-1":
            return .isoLatin1
        case "us-ascii", "ascii":
            return .ascii
        case "utf-16", "utf16", "unicode":
            return .utf16
        case "utf-16le", "utf16le":
            return .utf16LittleEndian
        case "utf-16be", "utf16be":
            return .utf16BigEndian
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(rawName as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else {
                return nil
            }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    private func gb18030Encoding() -> String.Encoding {
        String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
    }

    private func big5Encoding() -> String.Encoding {
        String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue)
            )
        )
    }

    private func sanitizeKey(_ key: String) -> String {
        // Remove path separators and invalid characters
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let sanitized = key.components(separatedBy: invalidChars).joined()

        // Limit length
        if sanitized.count > 128 {
            return stableDigest(sanitized)
        }
        return sanitized
    }

    /// Map a source-supplied key to a file directly inside the cache root.
    /// Stripping separators can leave "", "." or ".." (e.g. "./." becomes
    /// ".."), which would name the root itself or `Library/Caches`; those
    /// keys resolve to nothing.
    private func cacheFileURL(forKey key: String) -> URL? {
        let sanitizedKey = sanitizeKey(key)
        guard !sanitizedKey.isEmpty, sanitizedKey != ".", sanitizedKey != ".." else {
            return nil
        }
        return cacheDirectory.appendingPathComponent(sanitizedKey)
    }

    private func cacheKeyFromURL(_ urlString: String) -> String {
        // Create a filename-safe key from URL
        guard let url = URL(string: urlString) else {
            return stableDigest(urlString)
        }

        var key = url.host ?? ""
        key += "_"
        key += url.lastPathComponent

        if key.count > 64 {
            key = "\(String(key.prefix(48)))_\(stableDigest(urlString).prefix(16))"
        }

        return key
    }

    private func stableDigest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
