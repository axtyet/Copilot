import CryptoKit
import Foundation

struct HLSByteRange: Hashable, Sendable {
    var offset: Int64
    var length: Int64

    var end: Int64 { offset + length - 1 }

    var headerValue: String { "bytes=\(offset)-\(end)" }
}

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

    struct MasterVariant: Equatable, Sendable {
        var bandwidth: Int
        var url: URL
        var audioGroup: String?
    }

    struct MasterPlaylist: Sendable {
        var variants: [MasterVariant]
        var audioURLs: [String: URL]

        var bestVariant: MasterVariant? {
            var best: MasterVariant?
            for variant in variants {
                if best == nil || variant.bandwidth > (best?.bandwidth ?? 0) {
                    best = variant
                }
            }
            return best
        }

        func audioURL(forGroup group: String?) -> URL? {
            guard let group else { return nil }
            return audioURLs[group]
        }
    }

    static func parseMasterPlaylist(from text: String, baseURL: URL) -> MasterPlaylist {
        var variants: [MasterVariant] = []
        var audioURLs: [String: URL] = [:]
        var selectedAudioGroups = Set<String>()
        var pendingVariant: (bandwidth: Int, audioGroup: String?)?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.hasPrefix("#EXT-X-STREAM-INF") {
                let attributes = tagAttributes(line, tag: "#EXT-X-STREAM-INF")
                pendingVariant = (
                    bandwidth: Int(attributes["BANDWIDTH"] ?? "") ?? 0,
                    audioGroup: attributes["AUDIO"]
                )
                continue
            }

            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attributes = tagAttributes(line, tag: "#EXT-X-MEDIA")
                guard attributes["TYPE"]?.uppercased() == "AUDIO",
                      let group = attributes["GROUP-ID"], !group.isEmpty else { continue }
                let isDefault = attributes["DEFAULT"]?.uppercased() == "YES"
                guard isDefault || !selectedAudioGroups.contains(group) else { continue }
                selectedAudioGroups.insert(group)
                if let uri = attributes["URI"], let url = resolve(uri, against: baseURL) {
                    audioURLs[group] = url
                } else {
                    audioURLs.removeValue(forKey: group)
                }
                continue
            }

            guard !line.hasPrefix("#"), !line.isEmpty else { continue }
            guard let pending = pendingVariant else { continue }
            pendingVariant = nil
            if let url = resolve(line, against: baseURL) {
                variants.append(MasterVariant(
                    bandwidth: pending.bandwidth,
                    url: url,
                    audioGroup: pending.audioGroup
                ))
            }
        }

        return MasterPlaylist(variants: variants, audioURLs: audioURLs)
    }

    static func bestVariant(from text: String, baseURL: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        var pendingBandwidth = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                let attributes = tagAttributes(line, tag: "#EXT-X-STREAM-INF")
                pendingBandwidth = Int(attributes["BANDWIDTH"] ?? "") ?? 0
                continue
            }
            guard !line.hasPrefix("#"), !line.isEmpty else { continue }
            guard let url = resolve(line, against: baseURL) else { continue }
            if best == nil || pendingBandwidth > (best?.bandwidth ?? 0) {
                best = (pendingBandwidth, url)
            }
            pendingBandwidth = 0
        }
        return best?.url
    }

    struct InitSegment: Equatable, Sendable {
        var url: URL
        var byteRange: HLSByteRange?
        var fileName: String
    }

    struct LocalPlan: Sendable {
        var segmentURLs: [URL]
        var segmentFileNames: [String]
        var segmentByteRanges: [HLSByteRange?]
        var initSegments: [InitSegment]
        private let lines: [String]

        fileprivate init(
            segmentURLs: [URL],
            segmentFileNames: [String],
            segmentByteRanges: [HLSByteRange?],
            initSegments: [InitSegment],
            lines: [String]
        ) {
            self.segmentURLs = segmentURLs
            self.segmentFileNames = segmentFileNames
            self.segmentByteRanges = segmentByteRanges
            self.initSegments = initSegments
            self.lines = lines
        }

        func render() -> String {
            let needsVersionSeven = !initSegments.isEmpty
            var output: [String] = []
            var replacedVersion = false
            for line in lines {
                if let index = Self.initPlaceholderIndex(line), initSegments.indices.contains(index) {
                    output.append("#EXT-X-MAP:URI=\"\(initSegments[index].fileName)\"")
                } else if needsVersionSeven, line.hasPrefix("#EXT-X-VERSION:") {
                    output.append("#EXT-X-VERSION:7")
                    replacedVersion = true
                } else {
                    output.append(line)
                }
            }
            if needsVersionSeven, !replacedVersion {
                if let headerIndex = output.firstIndex(of: "#EXTM3U") {
                    output.insert("#EXT-X-VERSION:7", at: headerIndex + 1)
                } else {
                    output.insert("#EXT-X-VERSION:7", at: 0)
                }
            }
            return output.joined(separator: "\n") + "\n"
        }

        fileprivate static func placeholder(forInit index: Int) -> String {
            "__KAZUMI_INIT_\(index)__"
        }

        private static func initPlaceholderIndex(_ line: String) -> Int? {
            let prefix = "__KAZUMI_INIT_"
            let suffix = "__"
            guard line.hasPrefix(prefix), line.hasSuffix(suffix),
                  line.count > prefix.count + suffix.count else { return nil }
            let start = line.index(line.startIndex, offsetBy: prefix.count)
            let end = line.index(line.endIndex, offsetBy: -suffix.count)
            return Int(line[start..<end])
        }
    }

    private struct InitKey: Hashable {
        var url: URL
        var byteRange: HLSByteRange?
    }

    static func localPlan(from text: String, baseURL: URL, prefix: String = "seg") throws -> LocalPlan {
        var segmentURLs: [URL] = []
        var segmentFileNames: [String] = []
        var segmentByteRanges: [HLSByteRange?] = []
        var initKeys: [InitKey] = []
        var initIndexByKey: [InitKey: Int] = [:]
        var lines: [String] = []

        var currentMapIndex: Int?
        var pendingByteRange: String?
        var previousSegment: (url: URL, byteRange: HLSByteRange?)?
        var previousMap: (url: URL, byteRange: HLSByteRange?)?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if line.hasPrefix("#EXT-X-KEY:") {
                let attributes = tagAttributes(line, tag: "#EXT-X-KEY")
                let method = (attributes["METHOD"] ?? "").uppercased()
                if !method.isEmpty, method != "NONE" {
                    throw DownloadEngineError.encrypted
                }
                lines.append(line)
                continue
            }

            if line.hasPrefix("#EXT-X-MAP:") {
                let attributes = tagAttributes(line, tag: "#EXT-X-MAP")
                guard let rawURI = attributes["URI"], let mapURL = resolve(rawURI, against: baseURL) else {
                    continue
                }
                let previousRange: HLSByteRange? = previousMap.flatMap { $0.url == mapURL ? $0.byteRange : nil }
                let byteRange = parseByteRange(attributes["BYTERANGE"], previous: previousRange)
                previousMap = (mapURL, byteRange)
                let key = InitKey(url: mapURL, byteRange: byteRange)
                let index: Int
                if let existing = initIndexByKey[key] {
                    index = existing
                } else {
                    index = initKeys.count
                    initKeys.append(key)
                    initIndexByKey[key] = index
                }
                currentMapIndex = index
                lines.append(LocalPlan.placeholder(forInit: index))
                continue
            }

            if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingByteRange = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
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
            let previousRange: HLSByteRange? = previousSegment.flatMap { $0.url == url ? $0.byteRange : nil }
            let byteRange = parseByteRange(pendingByteRange, previous: previousRange)
            pendingByteRange = nil
            previousSegment = (url, byteRange)

            let index = segmentURLs.count
            let fileExtension = currentMapIndex != nil ? "m4s" : "ts"
            let name = "\(prefix)-seg-\(String(format: "%05d", index)).\(fileExtension)"
            segmentURLs.append(url)
            segmentFileNames.append(name)
            segmentByteRanges.append(byteRange)
            lines.append(name)
        }

        let initSegments = initKeys.enumerated().map { index, key in
            InitSegment(
                url: key.url,
                byteRange: key.byteRange,
                fileName: initKeys.count == 1
                    ? "\(prefix)-init.mp4"
                    : "\(prefix)-init-\(index).mp4"
            )
        }

        return LocalPlan(
            segmentURLs: segmentURLs,
            segmentFileNames: segmentFileNames,
            segmentByteRanges: segmentByteRanges,
            initSegments: initSegments,
            lines: lines
        )
    }

    static func buildLocalMasterPlaylist(
        bandwidth: Int,
        videoURI: String,
        audioURI: String
    ) -> String {
        [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioURI)\"",
            "#EXT-X-STREAM-INF:BANDWIDTH=\(bandwidth),AUDIO=\"audio\"",
            videoURI
        ].joined(separator: "\n") + "\n"
    }

    // MARK: - 小工具

    private static func parseByteRange(_ raw: String?, previous: HLSByteRange?) -> HLSByteRange? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lengthText = trimmed.prefix { $0.isNumber }
        guard !lengthText.isEmpty, let length = Int64(lengthText), length > 0 else { return nil }
        let remainder = trimmed.dropFirst(lengthText.count)
        let offset: Int64
        if remainder.hasPrefix("@") {
            let offsetText = remainder.dropFirst().prefix { $0.isNumber }
            guard !offsetText.isEmpty, let explicit = Int64(offsetText) else { return nil }
            offset = explicit
        } else {
            offset = previous.map { $0.offset + $0.length } ?? 0
        }
        guard offset <= Int64.max - length else { return nil }
        return HLSByteRange(offset: offset, length: length)
    }

    private static func tagAttributes(_ line: String, tag: String) -> [String: String] {
        guard line.hasPrefix(tag), let colon = line.firstIndex(of: ":") else { return [:] }
        return parseAttributes(String(line[line.index(after: colon)...]))
    }

    private static func parseAttributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var current = ""
        var inQuotes = false

        func flush() {
            defer { current = "" }
            let token = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let equals = token.firstIndex(of: "=") else { return }
            let name = token[..<equals].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !name.isEmpty else { return }
            var value = token[token.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\"") {
                value.removeFirst()
                if let closing = value.firstIndex(of: "\"") {
                    value = String(value[..<closing])
                }
            }
            result[name] = value
        }

        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                current.append(character)
            } else if character == ",", !inQuotes {
                flush()
            } else {
                current.append(character)
            }
        }
        flush()
        return result
    }

    private static func resolve(_ raw: String, against base: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil { return absolute }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
}
