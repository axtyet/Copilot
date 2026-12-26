import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class DownloadDirectoryStore {
    private static let pathKey = "downloadDirectory"
    private static let bookmarkKey = "downloadDirectoryBookmark"

    private let defaults: UserDefaults
    private(set) var savedPath: String
    private(set) var hasAccess = false

    private var scopedURL: URL?
    private var isAccessing = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.savedPath = defaults.string(forKey: Self.pathKey) ?? ""
        restoreAccess()
    }

    @MainActor
    deinit {
        scopedURL?.stopAccessingSecurityScopedResource()
    }

    // MARK: - 当前位置

    var directoryURL: URL {
        if let scopedURL { return scopedURL }
        return Self.defaultDirectory
    }

    var displayName: String {
        guard !savedPath.isEmpty else { return Self.fileAppPath(for: Self.defaultDirectory) }
        return Self.fileAppPath(for: URL(fileURLWithPath: savedPath))
    }

    static func fileAppPath(for url: URL) -> String {
        let path = url.path(percentEncoded: false)
        let components = path.split(separator: "/").map(String.init)

        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            var rest = path.dropFirst(home.count).split(separator: "/").map(String.init)
            if rest.first == "Documents" { rest.removeFirst() }
            return rest.isEmpty ? appFolderName : ([localRootName, appFolderName] + rest).joined(separator: " › ")
        }

        let iCloudMarker = "com~apple~CloudDocs"
        if let markerIndex = components.firstIndex(of: iCloudMarker) {
            let rest = components[(markerIndex + 1)...]
            let tail = rest.count > 2 ? ["…"] + rest.suffix(2) : Array(rest)
            return ([String(localized: "iCloud 云盘")] + tail).joined(separator: " › ")
        }

        let fileProviderMarker = "File Provider Storage"
        if let markerIndex = components.firstIndex(of: fileProviderMarker) {
            let rest = Array(components[(markerIndex + 1)...])
            return rest.isEmpty ? localRootName : ([localRootName] + rest).joined(separator: " › ")
        }

        let visible = components.filter { !looksLikeUUID($0) }
        if visible.count <= 2 { return visible.joined(separator: " › ") }
        return "… › " + visible.suffix(2).joined(separator: " › ")
    }

    private static func looksLikeUUID(_ component: String) -> Bool {
        component.count == 36
            && component.filter { $0 == "-" }.count == 4
            && component.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    static var appFolderName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Kazumi"
    }

    private static let localRootName = String(localized: "我的 iPhone")

    var hasCustomSelection: Bool { !savedPath.isEmpty }

    var customUnavailable: Bool { !savedPath.isEmpty && !hasAccess }

    static var defaultDirectory: URL { AppEnvironment.downloadRoot }

    // MARK: - 选目录

    func choose(completion: ((Result<Void, Error>) -> Void)? = nil) {
        let start = (try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ))
        DocumentPickerBridge.open(types: [.folder], asCopy: false, startingDirectory: start) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let urls):
                guard let url = urls.first else {
                    completion?(.failure(DocumentPickerBridge.PickerError.cancelled))
                    return
                }
                completion?(self.adopt(url))
            case .failure(let error):
                completion?(.failure(error))
            }
        }
    }

    func reset() {
        stopAccessing()
        savedPath = ""
        hasAccess = false
        defaults.removeObject(forKey: Self.pathKey)
        defaults.removeObject(forKey: Self.bookmarkKey)
    }

    func restoreAccess() {
        guard let raw = defaults.string(forKey: Self.bookmarkKey), !raw.isEmpty,
              let data = Data(base64Encoded: raw) else {
            if !savedPath.isEmpty { reset() }
            return
        }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            log(String(localized: "下载目录：书签换不回地址，退回默认位置"))
            reset()
            return
        }
        guard url.startAccessingSecurityScopedResource() else {
            log(String(localized: "下载目录：书签解析到了但拿不到访问权，退回默认位置"))
            reset()
            return
        }
        stopAccessing()
        scopedURL = url
        isAccessing = true
        hasAccess = true
        savedPath = url.path(percentEncoded: false)
        defaults.set(savedPath, forKey: Self.pathKey)
        log(String(localized: "下载目录：书签已接回访问权 \(String(describing: savedPath))"))
        if stale { persistBookmark(for: url) }
    }

    // MARK: - 内部

    private func adopt(_ url: URL) -> Result<Void, Error> {
        let alreadyOpen = isAccessing && scopedURL == url
        let opened = alreadyOpen || url.startAccessingSecurityScopedResource()
        KazumiLogBuffer.storage("下载目录：拿到临时授权=\(opened)，路径 \(url.path(percentEncoded: false))")
        guard opened else {
            return .failure(DirectoryError.noAccess)
        }
        func bail(_ error: DirectoryError) -> Result<Void, Error> {
            if !alreadyOpen { url.stopAccessingSecurityScopedResource() }
            return .failure(error)
        }

        let writable = FileManager.default.isWritableFile(atPath: url.path(percentEncoded: false))
        KazumiLogBuffer.storage("下载目录：可写=\(writable ? "是" : "否")")
        guard writable else {
            return bail(.notWritable)
        }

        let bookmarked = persistBookmark(for: url)
        KazumiLogBuffer.storage("下载目录：书签=\(bookmarked ? "成" : "败")")
        guard bookmarked else {
            return bail(.bookmarkFailed)
        }

        if !alreadyOpen {
            stopAccessing()
        }
        scopedURL = url
        isAccessing = true
        hasAccess = true
        savedPath = url.path(percentEncoded: false)
        defaults.set(savedPath, forKey: Self.pathKey)
        persistBookmark(for: url)
        KazumiLogBuffer.storage("下载目录：已接管访问权 \(savedPath)")
        return .success(())
    }

    @discardableResult
    private func persistBookmark(for url: URL) -> Bool {
        guard let data = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return false }
        defaults.set(data.base64EncodedString(), forKey: Self.bookmarkKey)
        return true
    }

    private func log(_ message: String) {
        KazumiLog.storage.warning("\(message, privacy: .public)")
        KazumiLogBuffer.storage(message)
    }

    private func stopAccessing() {
        guard isAccessing, let scopedURL else { return }
        scopedURL.stopAccessingSecurityScopedResource()
        isAccessing = false
        self.scopedURL = nil
    }

    enum DirectoryError: LocalizedError {
        case noAccess
        case bookmarkFailed
        case notWritable

        var errorDescription: String? {
            switch self {
            case .noAccess: return String(localized: "打不开这个文件夹")
            case .bookmarkFailed: return String(localized: "记不住这个文件夹，换一个试试")
            case .notWritable: return String(localized: "这个文件夹不能写，换一个试试")
            }
        }
    }
}
