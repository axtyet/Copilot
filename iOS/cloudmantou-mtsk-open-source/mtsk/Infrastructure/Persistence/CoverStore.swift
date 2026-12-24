//
//  CoverStore.swift
//  mtsk
//
//  Created by Codex on 2026/3/26.
//

import CryptoKit
import Foundation

actor CoverStore {
    typealias DataTransformer = (Data) async -> Data?

    private let fileManager: FileManager
    private let directoryURL: URL
    private let session: URLSession
    private enum DownloadOutcome {
        case stored(String)
        /// HTTP 4xx/5xx or a non-image body: retrying soon will not help.
        case permanentFailure
        /// Timeout, offline or connection reset: worth retrying shortly.
        case transientFailure
    }

    private var inFlightDownloads: [String: Task<DownloadOutcome, Never>] = [:]
    private var failedDownloadTimes: [String: (at: Date, ttl: TimeInterval)] = [:]
    private let permanentFailureTTL: TimeInterval = 600
    private let transientFailureTTL: TimeInterval = 20
    private let requestTimeout: TimeInterval = 20

    init(fileManager: FileManager = .default, directoryURL: URL? = nil, session: URLSession = .shared) {
        self.fileManager = fileManager
        self.session = session
        let coverDirectory: URL
        if let directoryURL {
            coverDirectory = directoryURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let root = base.appendingPathComponent("mtsk", isDirectory: true)
            coverDirectory = root.appendingPathComponent("cover-cache", isDirectory: true)
        }
        try? fileManager.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        self.directoryURL = coverDirectory
    }

    func cachedPath(forRemoteURL remoteURLString: String?, cacheKeySalt: String? = nil) -> String? {
        guard let remoteURLString = normalizedRemoteURLString(remoteURLString) else { return nil }
        let localURL = localFileURL(forRemoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        guard fileManager.fileExists(atPath: localURL.path) else {
            return nil
        }
        return localURL.path
    }

    func cacheCoverIfNeeded(
        remoteURLString: String?,
        cacheKeySalt: String? = nil,
        requestHeaders: [String: String] = [:],
        dataTransformer: DataTransformer? = nil
    ) async -> String? {
        guard let remoteURLString = normalizedRemoteURLString(remoteURLString) else { return nil }
        if let existing = cachedPath(forRemoteURL: remoteURLString, cacheKeySalt: cacheKeySalt) {
            return existing
        }
        guard let remoteURL = URL(string: remoteURLString) else { return nil }
        let requestKey = coverRequestKey(remoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        guard !isRecentlyFailed(requestKey) else {
            return nil
        }
        if let inFlight = inFlightDownloads[requestKey] {
            if case .stored(let path) = await inFlight.value { return path }
            return nil
        }

        let task = Task { [remoteURL, remoteURLString, cacheKeySalt, requestHeaders, dataTransformer] in
            await self.downloadAndCacheCover(
                remoteURL: remoteURL,
                remoteURLString: remoteURLString,
                cacheKeySalt: cacheKeySalt,
                requestHeaders: requestHeaders,
                dataTransformer: dataTransformer
            )
        }
        inFlightDownloads[requestKey] = task
        let outcome = await task.value
        inFlightDownloads[requestKey] = nil
        switch outcome {
        case .stored(let path):
            failedDownloadTimes[requestKey] = nil
            return path
        case .permanentFailure:
            failedDownloadTimes[requestKey] = (Date(), permanentFailureTTL)
            return nil
        case .transientFailure:
            failedDownloadTimes[requestKey] = (Date(), transientFailureTTL)
            return nil
        }
    }

    private func downloadAndCacheCover(
        remoteURL: URL,
        remoteURLString: String,
        cacheKeySalt: String?,
        requestHeaders: [String: String],
        dataTransformer: DataTransformer?
    ) async -> DownloadOutcome {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = requestTimeout
        for (key, value) in requestHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard !data.isEmpty else { return .permanentFailure }

            if let http = response as? HTTPURLResponse,
               !(200 ... 299).contains(http.statusCode) {
                // 5xx 多为站点瞬时抖动，短时间后值得再试；4xx 通常是防盗链/不存在。
                return http.statusCode >= 500 ? .transientFailure : .permanentFailure
            }

            let imageData: Data
            if let dataTransformer {
                guard let transformed = await dataTransformer(data), !transformed.isEmpty else {
                    return .permanentFailure
                }
                imageData = transformed
            } else {
                if let mimeType = response.mimeType?.lowercased(),
                   !mimeType.hasPrefix("image/") {
                    return .permanentFailure
                }
                imageData = data
            }

            let localURL = localFileURL(
                forRemoteURLString: remoteURLString,
                cacheKeySalt: cacheKeySalt
            )
            try imageData.write(to: localURL, options: [.atomic])
            return .stored(localURL.path)
        } catch {
            return .transientFailure
        }
    }

    private func coverRequestKey(remoteURLString: String, cacheKeySalt: String?) -> String {
        [remoteURLString, cacheKeySalt ?? ""].joined(separator: "|")
    }

    private func isRecentlyFailed(_ requestKey: String, now: Date = Date()) -> Bool {
        guard let failure = failedDownloadTimes[requestKey] else {
            return false
        }
        guard now.timeIntervalSince(failure.at) < failure.ttl else {
            failedDownloadTimes[requestKey] = nil
            return false
        }
        return true
    }

    func cacheFileCount() -> Int {
        (try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).count) ?? 0
    }

    func cacheSizeInBytes() -> Int64 {
        let urls = (try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.reduce(into: Int64(0)) { partial, url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            partial += Int64(values?.fileSize ?? 0)
        }
    }

    func clearCache() throws {
        let urls = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
    }

    private func normalizedRemoteURLString(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return raw
    }

    private func localFileURL(forRemoteURLString remoteURLString: String, cacheKeySalt: String?) -> URL {
        let cacheKey = [remoteURLString, cacheKeySalt ?? ""].joined(separator: "|")
        let digest = SHA256.hash(data: Data(cacheKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let safeExtension = safeExtension(remoteURLString: remoteURLString)
        return directoryURL.appendingPathComponent("\(hex).\(safeExtension)")
    }

    private func safeExtension(remoteURLString: String) -> String {
        if let ext = URL(string: remoteURLString)?.pathExtension.lowercased(),
           ["jpg", "jpeg", "png", "webp", "gif", "bmp"].contains(ext) {
            return ext
        }
        return "img"
    }
}
