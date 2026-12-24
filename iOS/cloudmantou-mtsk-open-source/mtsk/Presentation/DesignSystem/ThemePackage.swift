import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// `.mtsktheme`：zip 打包的主题目录（Info.plist 里声明为本 App 导出的类型）。
    static let mtskTheme = UTType(exportedAs: "com.mantou.mtsk.theme", conformingTo: .zip)
}

/// 读取用户导入的主题包：`.mtsktheme` / `.zip`（含 `theme.json` 的目录打包），或者直接一个 `theme.json`
/// （AI 生成后存成文件就能导入，不用先打包）。
///
/// 只读不装：返回校验过的候选，确认后再交给 `ThemeLibrary.install`。
enum ThemePackage {
    /// 压缩包本身的大小上限。schemaVersion 1 只有 JSON，留出以后放图片 / 字体的余量。
    static let maximumPackageBytes: Int64 = 20 * 1024 * 1024
    static let maximumEntries = 200
    static let fileExtension = "mtsktheme"

    struct Candidate: Identifiable {
        var id: String { summary.id }
        let summary: ThemeManifest.Summary
        let theme: AppTheme
        /// 校验过的 `theme.json` 原文，安装时原样写入。
        let manifestData: Data
        /// 包里本版本不认识、安装时会丢掉的文件（相对路径）。
        let ignoredFiles: [String]
    }

    enum ReadError: Error, LocalizedError, Equatable {
        case unreadable
        case tooLarge
        case notAPackage
        case tooManyEntries
        case unsafePath(String)
        case missingManifest
        case multipleManifests([String])
        case invalid([ThemeManifest.Issue])

        var errorDescription: String? {
            switch self {
            case .unreadable: return "读不到这个文件。"
            case .tooLarge: return "主题包超过 \(ThemePackage.maximumPackageBytes / 1024 / 1024) MB。"
            case .notAPackage: return "不是主题包：请选择 .mtsktheme / .zip 主题包，或 theme.json 文件。"
            case .tooManyEntries: return "主题包里的文件超过 \(ThemePackage.maximumEntries) 个。"
            case let .unsafePath(path): return "主题包里有不安全的路径：\(path)"
            case .missingManifest: return "主题包里找不到 theme.json（应放在包的根目录，或唯一的顶层文件夹里）。"
            case let .multipleManifests(paths): return "主题包里有多个 theme.json：\(paths.joined(separator: "、"))"
            case let .invalid(issues): return "theme.json 有 \(issues.count) 处问题：\n" + issues.map(\.description).joined(separator: "\n")
            }
        }

        /// 只有校验问题可以「复制给 AI 修改」。
        var issues: [ThemeManifest.Issue] {
            if case let .invalid(issues) = self { return issues }
            return []
        }
    }

    static func read(from url: URL) throws -> Candidate {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) > maximumPackageBytes {
            throw ReadError.tooLarge
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw ReadError.unreadable }
        return try read(data: data, fileName: url.lastPathComponent)
    }

    static func read(data: Data, fileName: String) throws -> Candidate {
        guard Int64(data.count) <= maximumPackageBytes else { throw ReadError.tooLarge }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "json" || (ext != fileExtension && ext != "zip" && looksLikeJSON(data)) {
            // 选错文件（例如书源 JSON）时只说「不是主题」，不要列出几十条「未知字段」。
            guard isThemeLike(data) else { throw ReadError.notAPackage }
            return try validate(manifestData: data, ignoredFiles: [])
        }
        guard let archive = ZIPArchive(data: data) else { throw ReadError.notAPackage }
        return try readArchive(archive)
    }

    // MARK: - zip

    private static func readArchive(_ archive: ZIPArchive) throws -> Candidate {
        guard archive.count <= maximumEntries else { throw ReadError.tooManyEntries }
        var files: [(index: Int, path: String)] = []
        for index in 0..<archive.count {
            guard let entry = archive[index] else { continue }
            let path = entry.filename
            guard isSafe(path) else { throw ReadError.unsafePath(path) }
            if path.hasSuffix("/") || isJunk(path) { continue }
            files.append((index, path))
        }

        // theme.json 在根目录，或者在唯一的顶层文件夹里（直接压缩一个文件夹时常见）。
        let manifests = files.filter { ($0.path as NSString).lastPathComponent == ThemeManifest.fileName }
        let accepted = manifests.filter { $0.path.split(separator: "/").count <= 2 }
        guard !accepted.isEmpty else { throw ReadError.missingManifest }
        guard accepted.count == 1, let manifest = accepted.first else {
            throw ReadError.multipleManifests(accepted.map(\.path))
        }
        let prefix = (manifest.path as NSString).deletingLastPathComponent
        if !prefix.isEmpty, files.contains(where: { !$0.path.hasPrefix(prefix + "/") }) {
            throw ReadError.missingManifest
        }

        guard let manifestData = try archive.extractData(at: manifest.index, maximumBytes: Int64(ThemeManifest.maxBytes) + 1) else {
            throw ReadError.unreadable
        }
        let ignored = files
            .filter { $0.index != manifest.index }
            .map { prefix.isEmpty ? $0.path : String($0.path.dropFirst(prefix.count + 1)) }
            .sorted()
        return try validate(manifestData: manifestData, ignoredFiles: ignored)
    }

    private static func validate(manifestData: Data, ignoredFiles: [String]) throws -> Candidate {
        do {
            let (summary, theme) = try ThemeManifest.parse(manifestData)
            return Candidate(summary: summary, theme: theme, manifestData: manifestData, ignoredFiles: ignoredFiles)
        } catch let error as ThemeManifest.LoadError {
            throw ReadError.invalid(error.issues)
        }
    }

    /// 拒绝绝对路径、`..`、反斜杠和控制字符；即使是要丢弃的文件也不放过。
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    private static func isJunk(_ path: String) -> Bool {
        path.hasPrefix("__MACOSX/") || (path as NSString).lastPathComponent == ".DS_Store"
    }

    /// 是 JSON 对象，且至少带 `schemaVersion` 或 `base` 之一：像是写坏了的主题，值得把校验问题列给用户。
    static func isThemeLike(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // 解析失败也可能是写坏了的主题 JSON：交给校验器报「不是合法的 JSON」。
            return (try? JSONSerialization.jsonObject(with: data)) == nil
        }
        return object["schemaVersion"] != nil || object["base"] != nil
    }

    /// 外部打开的 `.json` 是主题清单还是书源：主题清单是小于 256 KB 的对象，且同时有
    /// `schemaVersion`、`id`、`name`、`base` 四个键；书源是数组，或带 `bookSourceUrl` 等键的对象。
    /// 读不出来、太大、或不像主题的一律当书源，保持原来的导入行为。
    static func looksLikeThemeManifest(at url: URL) -> Bool {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= ThemeManifest.maxBytes,
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return ["schemaVersion", "id", "name", "base"].allSatisfy { object[$0] != nil }
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        data.prefix(64).first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF) } == UInt8(ascii: "{")
    }
}
