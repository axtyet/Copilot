import Foundation
import CoreFoundation
import ImageIO
import UniformTypeIdentifiers

/// A portable subset of SnowBoard 2.0.6's IconOptions.plist.
public struct IconOptions: Codable, Equatable, Sendable {
    public var radius: Double?
    public var scale: Double?
    public var hideLabels: Bool
    private var extra: Data?

    public init(radius: Double? = nil, scale: Double? = nil, hideLabels: Bool = false) {
        self.radius = radius
        self.scale = scale
        self.hideLabels = hideLabels
    }

    public init(plist data: Data) throws {
        guard data.count <= 262144,
              let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              ["CustomCornerRadiusEnabled", "CustomIconSizeEnabled", "HideLabels"].contains(where: { dict[$0] != nil })
        else { throw LoaderError("Expected SnowBoard icon preferences.") }

        func flag(_ key: String) throws -> Bool {
            guard let value = dict[key] else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw LoaderError("Expected a switch for \(key).")
            }
            return number.boolValue
        }
        func number(_ key: String, _ range: ClosedRange<Double>, _ fallback: Double) throws -> Double? {
            guard try flag(key + "Enabled") else { return nil }
            guard let value = dict[key] else { return fallback }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  range.contains(n.doubleValue) else { throw LoaderError("Invalid \(key).") }
            return n.doubleValue
        }
        radius = try number("CustomCornerRadius", 0...30, 13.5)
        scale = try number("CustomIconSize", 0.3...1.5, 1)
        hideLabels = try flag("HideLabels")
        var rest = dict
        for key in ["CustomCornerRadiusEnabled", "CustomIconSizeEnabled", "CustomCornerRadius", "CustomIconSize", "HideLabels"] {
            rest.removeValue(forKey: key)
        }
        if !rest.isEmpty {
            extra = try PropertyListSerialization.data(fromPropertyList: rest, format: .binary, options: 0)
        }
    }

    public func applying(_ output: [Setting: String]) -> Self {
        var copy = self
        if let value = output[.radius] { copy.radius = Double(value) }
        if let value = output[.scale] { copy.scale = Double(value) }
        if let value = output[.hideLabels] { copy.hideLabels = value == "true" }
        return copy
    }

    public func plist() throws -> Data {
        if let radius { try Setting.radius.validate(String(radius)) }
        if let scale { try Setting.scale.validate(String(scale)) }
        var dict: [String: Any] = [
            "CustomCornerRadiusEnabled": radius != nil, "CustomCornerRadius": radius ?? 13.5,
            "CustomIconSizeEnabled": scale != nil, "CustomIconSize": scale ?? 1,
            "HideLabels": hideLabels
        ]
        if let extra, let unknown = try PropertyListSerialization.propertyList(from: extra, format: nil) as? [String: Any] {
            dict.merge(unknown) { known, _ in known }
        }
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        guard data.count <= 262144 else { throw LoaderError("IconOptions exceeds 256 KB.") }
        return data
    }
}

/// Copy only the selected PNGs. Keep the original bytes for lossless theme export.
public struct IconTheme: Sendable {
    public let name: String
    public let images: [String: Data]
    public let skipped: Int

    public static func classic() throws -> Self {
        let images = try PropertyListDecoder().decode([String: Data].self, from: resource("Classic", "plist"))
        return Self(name: "Cyanide Classic", images: images, skipped: 0)
    }

    private static func candidate(_ url: URL) -> (id: String, rank: Int)? {
        guard url.pathExtension.lowercased() == "png" else { return nil }
        var id = url.deletingPathExtension().lastPathComponent
        for device in ["~iphone", "~ipad"] where id.hasSuffix(device) { id.removeLast(device.count) }
        let suffixes = ["-large", "@3x", "@2x", "@1x", ""]
        let rank = suffixes.firstIndex { id.hasSuffix($0) } ?? 4
        id.removeLast(suffixes[rank].count)
        guard id.utf8.count <= 160, id.range(of: "^[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)*$", options: .regularExpression) != nil,
              !id.contains(where: \.isNewline) else { return nil }
        return (id, rank)
    }

    private static func icon(_ url: URL) -> Data? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, size <= 2_097_152,
              let data = try? Data(contentsOf: url), data.count == size,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int,
              let h = meta[kCGImagePropertyPixelHeight] as? Int, w == h, (1...2048).contains(w),
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) != nil else { return nil }
        return data
    }

    public static func load(_ folder: URL) throws -> Self {
        func checkDirectory(_ url: URL) throws {
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else {
                throw LoaderError("Select a regular theme or icon folder.")
            }
        }
        try checkDirectory(folder)
        let nested = folder.appendingPathComponent("IconBundles")
        let root = FileManager.default.fileExists(atPath: nested.path) ? nested : folder
        try checkDirectory(root)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let candidates = files.compactMap { url in candidate(url).map { ($0.id, $0.rank, url) } }
        let groups = Dictionary(grouping: candidates, by: { $0.0 })
        guard groups.count <= 2048 else { throw LoaderError("Choose a theme with up to 2,048 icons.") }
        var images = [String: Data]()
        var total = 0
        for (id, variants) in groups {
            let ordered = variants.sorted { ($0.1, $0.2.lastPathComponent) < ($1.1, $1.2.lastPathComponent) }
            for (_, _, url) in ordered {
                guard let data = autoreleasepool(invoking: { icon(url) }) else { continue }
                total += data.count
                guard total <= 48 * 1024 * 1024 else { throw LoaderError("Theme exceeds 48 MB.") }
                images[id] = data
                break
            }
        }
        guard !images.isEmpty else { throw LoaderError("No valid square PNGs. Use bundle IDs as filenames, up to 2048 px and 2 MB each.") }
        let parent = root.lastPathComponent == "IconBundles" ? root.deletingLastPathComponent() : root
        let title = parent.pathExtension.lowercased() == "theme" ? parent.deletingPathExtension() : parent
        return Self(name: title.lastPathComponent, images: images, skipped: groups.count - images.count)
    }

    /// Destination must be a new directory, typically Name.theme or IconBundles.
    public func write(to folder: URL, flat: Bool = false, options: IconOptions? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let root = flat ? folder : folder.appendingPathComponent("IconBundles")
            if !flat { try fm.createDirectory(at: root, withIntermediateDirectories: false) }
            for (id, data) in images {
                try data.write(to: root.appendingPathComponent(id + "-large.png"), options: .withoutOverwriting)
            }
            if let options {
                try options.plist().write(to: folder.appendingPathComponent("IconOptions.plist"))
            }
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}

public enum ImportItem: Sendable {
    case recipe(Recipe), options(IconOptions), theme(IconTheme, IconOptions?)

    public static func read(_ url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        func readFile(_ file: URL, limit: Int) throws -> Data {
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false else { throw LoaderError("Choose a regular file.") }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try handle.read(upToCount: limit + 1) ?? Data()
        }
        func options(_ url: URL) throws -> IconOptions {
            try IconOptions(plist: readFile(url, limit: 262144))
        }
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let icons = try IconTheme.load(url)
            let plist = url.appendingPathComponent("IconOptions.plist")
            return try .theme(icons, FileManager.default.fileExists(atPath: plist.path) ? options(plist) : nil)
        }
        if url.pathExtension.lowercased() == "plist" { return try .options(options(url)) }
        return try .recipe(Recipe(data: readFile(url, limit: 32768)))
    }
}
