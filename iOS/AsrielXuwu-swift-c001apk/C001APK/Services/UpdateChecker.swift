import Foundation

public struct AppReleaseInfo: Sendable, Equatable {
    public let tagName: String
    public let name: String
    public let body: String
    public let htmlURL: URL
    public let downloadURL: URL?
}

public enum UpdateChecker: Sendable {
    public static let releasesAPIString = "https://api.github.com/repos/AsrielXuwu/swift-c001apk/releases/latest"
    public static let ghProxyPrefix = "https://gh-proxy.org/"

    public static func fetchLatestRelease() async throws -> AppReleaseInfo? {
        let directURL = URL(string: releasesAPIString)!
        do {
            if let direct = try await fetchRelease(from: directURL) {
                return direct
            }
        } catch {
            // Fall back to gh-proxy.org when direct GitHub API fails
        }

        let proxyURL = URL(string: ghProxyPrefix + releasesAPIString)!
        return try await fetchRelease(from: proxyURL)
    }

    private static func fetchRelease(from url: URL) async throws -> AppReleaseInfo? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let urlString = object["html_url"] as? String,
              let htmlURL = URL(string: urlString) else {
            return nil
        }

        var directDownloadURL: URL?
        if let assets = object["assets"] as? [[String: Any]] {
            for asset in assets {
                if let dlStr = asset["browser_download_url"] as? String,
                   let dlURL = URL(string: dlStr) {
                    directDownloadURL = dlURL
                    if dlStr.lowercased().hasSuffix(".ipa") {
                        break
                    }
                }
            }
        }

        return AppReleaseInfo(
            tagName: tag,
            name: (object["name"] as? String) ?? tag,
            body: (object["body"] as? String) ?? "",
            htmlURL: htmlURL,
            downloadURL: directDownloadURL
        )
    }

    public static func isNewerThanCurrent(_ remoteTag: String) -> Bool {
        let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
        let parse: (String) -> [Int] = { raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            return cleaned.split(separator: ".").map { part in
                let digits = part.prefix { $0.isNumber }
                return Int(digits) ?? 0
            }
        }
        let r = parse(remoteTag)
        let l = parse(current)
        let count = max(r.count, l.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
