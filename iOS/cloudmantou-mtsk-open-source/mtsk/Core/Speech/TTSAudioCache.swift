//
//  TTSAudioCache.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import CryptoKit
import Foundation

final class TTSAudioCache: @unchecked Sendable {
    static let shared = TTSAudioCache()

    private let fileManager: FileManager
    private let cacheDirectoryURL: URL
    private let ioQueue = DispatchQueue(label: "com.mtsk.tts.cache.io", qos: .utility)
    private let lock = NSLock()
    private var inFlight: [String: Task<TTSAudioArtifact, Error>] = [:]
    private var pinnedKeys: Set<String> = []
    private var cacheSizeLimit: Int64 = 1024 * 1024 * 1024
    var maxCacheSizeBytes: Int64 {
        get { ioQueue.sync { cacheSizeLimit } }
        set { ioQueue.sync { cacheSizeLimit = newValue } }
    }

    init(
        fileManager: FileManager = .default,
        customDirectoryURL: URL? = nil
    ) {
        self.fileManager = fileManager
        if let customDirectoryURL {
            self.cacheDirectoryURL = customDirectoryURL
        } else {
            let cachesDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.cacheDirectoryURL = cachesDir.appendingPathComponent("com.mtsk.tts.cache", isDirectory: true)
        }

        try? fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        cleanupStalePartialFiles()
    }

    // MARK: - Canonical Cache Key Calculation

    static func computeCanonicalKey(
        kind: TTSProviderKind,
        implementationVersion: Int = 1,
        endpoint: String,
        model: String,
        voice: String,
        speed: Double,
        pitch: Double? = nil,
        emotion: String? = nil,
        format: TTSAudioFormat = .mp3,
        text: String,
        spokenTextVariant: String? = nil,
        directorVersion: Int? = nil,
        directorInstructionHash: String? = nil
    ) -> String {
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedSpeed = String(format: "%.2f", speed)
        let formattedPitch = pitch != nil ? String(format: "%.2f", pitch!) : "0.00"
        let safeEmotion = emotion ?? "none"
        var rawKey = "\(kind.rawValue)|v\(implementationVersion)|\(endpoint)|\(model)|\(voice)|\(formattedSpeed)|\(formattedPitch)|\(safeEmotion)|\(format.rawValue)|\(normalizedText)"
        if let spokenTextVariant, !spokenTextVariant.isEmpty {
            rawKey += "|txt|\(spokenTextVariant)"
        }
        if let directorInstructionHash, !directorInstructionHash.isEmpty {
            let version = directorVersion ?? SpeechDirectorContext.currentVersion
            rawKey += "|dir\(version)|\(directorInstructionHash)"
        }

        let hash = SHA256.hash(data: Data(rawKey.utf8))
        return hash.compactMap { String(format: "%02x", $0) }.joined()
    }

    static func computeCacheKey(
        provider: String,
        baseURL: String,
        model: String,
        voice: String,
        speed: Double,
        text: String
    ) -> String {
        let kind = TTSProviderKind(rawValue: provider) ?? .openAICompatible
        return computeCanonicalKey(
            kind: kind,
            endpoint: baseURL,
            model: model,
            voice: voice,
            speed: speed,
            format: .mp3,
            text: text
        )
    }

    // MARK: - File Path Resolution

    func fileURL(for key: String, format: TTSAudioFormat) -> URL {
        cacheDirectoryURL.appendingPathComponent("\(key).\(format.fileExtension)")
    }

    private func fileURL(for key: String, fileExtension: String) -> URL {
        cacheDirectoryURL.appendingPathComponent("\(key).\(fileExtension)")
    }

    func cachedAudioURL(for key: String, format: TTSAudioFormat) -> URL? {
        ioQueue.sync {
            let preferredURL = fileURL(for: key, format: format)
            if fileManager.fileExists(atPath: preferredURL.path) {
                try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: preferredURL.path)
                return preferredURL
            }
            for ext in TTSAudioFormat.candidateCacheExtensions where ext != format.fileExtension {
                let candidateURL = fileURL(for: key, fileExtension: ext)
                if fileManager.fileExists(atPath: candidateURL.path) {
                    try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: candidateURL.path)
                    return candidateURL
                }
            }
            return nil
        }
    }

    /// 播放期间钉住当前/预取章节的缓存键，避免后台播放时被 LRU 配额淘汰。
    func setPinnedKeys(_ keys: Set<String>) {
        ioQueue.async { [weak self] in
            self?.pinnedKeys = keys
        }
    }

    func removeFile(at url: URL) {
        ioQueue.sync {
            guard url.deletingLastPathComponent().standardizedFileURL == cacheDirectoryURL.standardizedFileURL else { return }
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Atomic Store & Retrieve

    @discardableResult
    func store(data: Data, format: TTSAudioFormat, for key: String) throws -> URL {
        let resolvedExtension = TTSAudioFormat.sniff(in: data)?.fileExtension ?? format.fileExtension
        let result: (URL, Int64) = try ioQueue.sync {
            guard !data.isEmpty else { throw TTSServiceError.emptyAudioData }
            let finalURL = fileURL(for: key, fileExtension: resolvedExtension)
            // Foundation uses its own temporary file and atomically replaces the destination.
            // The same serial queue owns writes, quota eviction and explicit cache clearing.
            try fileManager.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
            try data.write(to: finalURL, options: .atomic)
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: finalURL.path)
            for ext in TTSAudioFormat.candidateCacheExtensions where ext != resolvedExtension {
                let staleURL = fileURL(for: key, fileExtension: ext)
                if fileManager.fileExists(atPath: staleURL.path) {
                    try? fileManager.removeItem(at: staleURL)
                }
            }
            return (finalURL, cacheSizeLimit)
        }
        enforceQuota(maxSizeBytes: result.1)
        return result.0
    }

    // MARK: - In-Flight Deduplication

    func executeWithDeduplication(
        key: String,
        producer: @escaping @Sendable () async throws -> TTSAudioArtifact
    ) async throws -> TTSAudioArtifact {
        lock.lock()
        if let existingTask = inFlight[key] {
            lock.unlock()
            return try await existingTask.value
        }

        let task = Task<TTSAudioArtifact, Error> {
            defer {
                self.removeInFlight(key: key)
            }
            return try await producer()
        }

        inFlight[key] = task
        lock.unlock()

        return try await task.value
    }

    private func removeInFlight(key: String) {
        lock.lock()
        defer { lock.unlock() }
        inFlight.removeValue(forKey: key)
    }

    // MARK: - Disk Space & LRU Eviction

    func currentDiskUsageBytes() -> Int64 {
        ioQueue.sync {
            guard let files = try? fileManager.contentsOfDirectory(at: cacheDirectoryURL, includingPropertiesForKeys: [.fileSizeKey]) else {
                return 0
            }
            return files.reduce(Int64(0)) { total, file in
                total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
    }

    func cleanupStalePartialFiles(olderThan age: TimeInterval = 3600) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            guard let fileURLs = try? self.fileManager.contentsOfDirectory(
                at: self.cacheDirectoryURL,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-age)
            for url in fileURLs where url.pathExtension == "partial" {
                if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   date < cutoff {
                    try? self.fileManager.removeItem(at: url)
                }
            }
        }
    }

    func enforceQuota(maxSizeBytes: Int64) {
        guard maxSizeBytes > 0 else { return }

        ioQueue.async { [weak self] in
            guard let self else { return }
            guard let fileURLs = try? self.fileManager.contentsOfDirectory(
                at: self.cacheDirectoryURL,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            struct FileItem {
                let url: URL
                let size: Int64
                let modDate: Date
            }

            var items: [FileItem] = []
            var currentTotal: Int64 = 0

            for url in fileURLs {
                // Only remove abandoned temporary files from older app versions.
                if url.pathExtension == "partial" {
                    if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       date < Date().addingTimeInterval(-3600) {
                        try? self.fileManager.removeItem(at: url)
                    }
                    continue
                }

                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize,
                      let date = values.contentModificationDate else { continue }
                currentTotal += Int64(size)
                let key = url.deletingPathExtension().lastPathComponent
                if !self.pinnedKeys.contains(key) {
                    items.append(FileItem(url: url, size: Int64(size), modDate: date))
                }
            }

            guard currentTotal > maxSizeBytes else { return }

            items.sort { $0.modDate < $1.modDate }

            for item in items {
                try? self.fileManager.removeItem(at: item.url)
                currentTotal -= item.size
                if currentTotal <= maxSizeBytes {
                    break
                }
            }
        }
    }

    func clearAll(preservingPlayback: Bool = false) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let files = (try? self.fileManager.contentsOfDirectory(at: self.cacheDirectoryURL, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                if preservingPlayback, self.pinnedKeys.contains(file.deletingPathExtension().lastPathComponent) {
                    continue
                }
                try? self.fileManager.removeItem(at: file)
            }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
