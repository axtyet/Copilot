import CryptoKit
import Foundation

enum HLSPlaylist {
    private static let uriAttributePattern = try! NSRegularExpression(pattern: #"URI="([^"]*)""#)
    private static let sniffedFilePrefix = "kazumi_"

    static func writeSniffedFile(_ content: String, baseURL: URL) throws -> URL {
        let playlist = absolutizeURIs(content, baseURL: baseURL)
        let digest = Insecure.MD5.hash(data: Data(playlist.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(sniffedFilePrefix)\(hash).m3u8")
        try playlist.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    static func isSniffedFile(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension == "m3u8" && url.lastPathComponent.hasPrefix(sniffedFilePrefix)
            && url.deletingLastPathComponent().standardizedFileURL.path
                == FileManager.default.temporaryDirectory.standardizedFileURL.path
    }

    static func absolutizeURIs(_ content: String, baseURL: URL) -> String {
        func absoluteURI(_ uri: String) -> String {
            guard let reference = URL(string: uri), reference.scheme == nil else { return uri }
            return URL(string: uri, relativeTo: baseURL)?.absoluteURL.absoluteString ?? uri
        }

        var result = ""
        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let matches = uriAttributePattern.matches(in: line, range: NSRange(line.startIndex..., in: line))
                for match in matches.reversed() {
                    guard let range = Range(match.range(at: 1), in: line) else { continue }
                    let uri = absoluteURI(String(line[range]))
                    line.replaceSubrange(range, with: uri)
                }
            } else if !trimmed.isEmpty, let range = line.range(of: trimmed) {
                line.replaceSubrange(range, with: absoluteURI(trimmed))
            }
            result += line
            if rawLine.endIndex != content.endIndex {
                result.append(content[rawLine.endIndex])
            }
        }
        return result
    }

    static func prefetch(
        url: URL,
        referer: String?,
        userAgent: String?,
        cookie: String?
    ) async throws -> URL {
        var current = url
        for _ in 0..<3 {
            let text = try await fetchText(current, referer: referer, userAgent: userAgent, cookie: cookie)
            guard text.contains("#EXTM3U") else { throw URLError(.cannotParseResponse) }
            if let variant = bestVariant(from: text, baseURL: current) {
                current = variant
                continue
            }
            return try writeSniffedFile(text, baseURL: current)
        }
        throw URLError(.cannotParseResponse)
    }

    private static func fetchText(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookie: String?
    ) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 10)
        if let referer, !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if let cookie, !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }
        return text
    }

    static func bestVariant(from text: String, baseURL: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        var pendingBandwidth = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pendingBandwidth = bandwidth(from: line)
                continue
            }
            guard !line.hasPrefix("#"), !line.isEmpty else { continue }
            guard let url = resolve(line, against: baseURL) else { continue }
            if best == nil || pendingBandwidth > best!.bandwidth {
                best = (pendingBandwidth, url)
            }
            pendingBandwidth = 0
        }
        return best?.url
    }

    struct LocalPlan {
        var segmentURLs: [URL]
        var segmentFileNames: [String]
        var initURL: URL?
        var initFileName: String?
        private var lines: [String]

        init(
            segmentURLs: [URL],
            segmentFileNames: [String],
            initURL: URL?,
            initFileName: String?,
            lines: [String]
        ) {
            self.segmentURLs = segmentURLs
            self.segmentFileNames = segmentFileNames
            self.initURL = initURL
            self.initFileName = initFileName
            self.lines = lines
        }

        func render(initName: String?) -> String {
            var output: [String] = []
            for line in lines {
                if line == Self.initPlaceholder, let initName {
                    output.append("#EXT-X-MAP:URI=\"\(initName)\"")
                } else if line == Self.initPlaceholder {
                    continue
                } else {
                    output.append(line)
                }
            }
            return output.joined(separator: "\n") + "\n"
        }

        fileprivate static let initPlaceholder = "__KAZUMI_INIT__"
    }

    static func localPlan(from text: String, baseURL: URL, prefix: String = "seg") throws -> LocalPlan {
        var segmentURLs: [URL] = []
        var segmentFileNames: [String] = []
        var initURL: URL?
        var initFileName: String?
        var lines: [String] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.hasPrefix("#EXT-X-KEY") {
                let method = attribute("METHOD", in: line) ?? ""
                if !method.isEmpty, method != "NONE" {
                    throw DownloadEngineError.encrypted
                }
                lines.append(line)
                continue
            }

            if line.hasPrefix("#EXT-X-MAP") {
                if let uri = attribute("URI", in: line), let url = resolve(uri, against: baseURL) {
                    if let existing = initURL, existing != url {
                        throw DownloadEngineError.multipleInitSegments
                    }
                    initURL = url
                    let name = "\(prefix)-init.mp4"
                    initFileName = name
                    lines.append(LocalPlan.initPlaceholder)
                }
                continue
            }

            guard !line.hasPrefix("#"), !line.isEmpty else {
                lines.append(line)
                continue
            }

            guard let url = resolve(line, against: baseURL) else {
                lines.append(line)
                continue
            }
            let name = "\(prefix)-seg-\(String(format: "%05d", segmentURLs.count)).ts"
            segmentURLs.append(url)
            segmentFileNames.append(name)
            lines.append(name)
        }

        return LocalPlan(
            segmentURLs: segmentURLs,
            segmentFileNames: segmentFileNames,
            initURL: initURL,
            initFileName: initFileName,
            lines: lines
        )
    }

    // MARK: - 小工具

    private static func bandwidth(from line: String) -> Int {
        guard let value = attribute("BANDWIDTH", in: line) else { return 0 }
        return Int(value) ?? 0
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: "\(name)=") else { return nil }
        var value = String(line[range.upperBound...])
        if value.hasPrefix("\"") {
            value.removeFirst()
            if let closing = value.firstIndex(of: "\"") {
                return String(value[..<closing])
            }
            return value
        }
        if let comma = value.firstIndex(of: ",") {
            value = String(value[..<comma])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolve(_ raw: String, against base: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil { return absolute }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
}
