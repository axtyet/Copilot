import Foundation

enum KazumiAppInfo {
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Kazumi"
    }

    static var bundleName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "kazumi"
    }

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.linkpass.kazumi"
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static var fullVersion: String {
        "\(version)+\(buildNumber)"
    }

    static let ruleAPILevel = 10

    static let projectURL = URL(string: "https://kazumi.app/")!
    static let sourceURL = URL(string: "https://github.com/LinkPass888/Kazumi-Swift")!
    static let issuesURL = URL(string: "https://github.com/LinkPass888/Kazumi-Swift/issues")!
    static let releasesURL = URL(string: "https://github.com/LinkPass888/Kazumi-Swift/releases")!
    static let telegramURL = URL(string: "https://t.me/linkpass666")!
    static let iconAuthorURL = URL(string: "https://www.pixiv.net/users/66219277")!
    static let dandanIndexURL = URL(string: "https://www.dandanplay.com/")!
    static let traceMoeURL = URL(string: "https://trace.moe")!
    static let bangumiIndexURL = URL(string: "https://bangumi.tv/")!
    static let bangumiDataIndexURL = URL(string: "https://github.com/bangumi-data/bangumi-data")!
    static let bangumiMALIndexURL = URL(string: "https://github.com/LinkPass888/bangumi-mal")!
    static let bangumiExtLinkerURL = URL(string: "https://github.com/Rhilip/BangumiExtLinker")!
    static let aniSkipIndexURL = URL(string: "https://github.com/aniskip")!
    static let aniListIndexURL = URL(string: "https://anilist.co")!
    static let mpvKitURL = URL(string: "https://github.com/mpvkit/MPVKit")!
    static let mpvURL = URL(string: "https://mpv.io")!
    static let fuziURL = URL(string: "https://github.com/cezheng/Fuzi")!
    static let anime4KURL = URL(string: "https://github.com/bloc97/Anime4K")!
    static let licenseURL = URL(string: "https://github.com/LinkPass888/Kazumi-Swift/blob/main/LICENSE")!
    static let contributingURL = URL(string: "https://github.com/LinkPass888/Kazumi-Swift/blob/main/static/doc/CONTRIBUTING.md")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/LinkPass888/Kazumi-Swift/releases/latest")!
}
