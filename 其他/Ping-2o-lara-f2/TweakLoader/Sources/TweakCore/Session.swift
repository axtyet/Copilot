import Foundation
import Combine

/// Hosts replace their whole configuration atomically. A throw leaves the prior snapshot intact.
@MainActor public protocol TweakHost: AnyObject {
    var name: String { get }
    var isAvailable: Bool { get }
    func apply(_ snapshot: HostSnapshot) async throws
    func reapply(_ snapshot: HostSnapshot) async throws
    /// Hosts sharing editable state can capture more than the previous snapshot.
    func makeRollback(for snapshot: HostSnapshot) -> @MainActor () async throws -> Void
}

public extension TweakHost {
    var isAvailable: Bool { true }
    func reapply(_ snapshot: HostSnapshot) async throws { try await apply(snapshot) }
    func makeRollback(for snapshot: HostSnapshot) -> @MainActor () async throws -> Void {
        { try await self.apply(snapshot) }
    }
}

public struct HostSnapshot: Sendable {
    public let activeIDs: [String]
    public let settings: [Setting: String]
    public let options: IconOptions
    public let icons: IconTheme
    /// Explicitly linked host theme. Importing preview images never selects it.
    public let deviceThemeID: String?

    public func number(_ key: Setting, default fallback: Double = 0) -> Double {
        settings[key].flatMap(Double.init) ?? fallback
    }
}

@MainActor public final class MockHost: ObservableObject, TweakHost {
    public let name = "Mock host"
    public var isAvailable: Bool { connected }
    @Published public var connected = true
    @Published public var failNext = false
    @Published public private(set) var current: HostSnapshot?
    @Published public private(set) var applyCount = 0

    public init() {}
    public func apply(_ snapshot: HostSnapshot) throws {
        guard connected else { throw LoaderError("Mock host is offline. Reconnect in Host Controls and try again.") }
        if failNext {
            failNext = false
            throw LoaderError("The mock host rejected this change. Your previous settings are intact.")
        }
        current = snapshot
        applyCount += 1
    }
}

public struct Configuration: Equatable, Sendable {
    public var library: Library
    public var base: IconOptions
    public private(set) var icons: IconTheme
    fileprivate var themeID: UUID?
    public var deviceThemeID: String?
    public var customTheme: Bool { themeID != nil }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.library == rhs.library && lhs.base == rhs.base &&
            lhs.themeID == rhs.themeID && lhs.deviceThemeID == rhs.deviceThemeID
    }

    public var snapshot: HostSnapshot {
        let output = library.output
        return HostSnapshot(activeIDs: library.entries.filter(\.enabled).map(\.id),
                            settings: output, options: base.applying(output), icons: icons, deviceThemeID: deviceThemeID)
    }

    public mutating func install(_ item: ImportItem) throws {
        switch item {
        case .recipe(let recipe): try library.install(recipe)
        case .options(let options): base = options
        case .theme(let theme, let options):
            icons = theme
            themeID = UUID()
            if let options { base = options }
        }
    }

    public mutating func restoreClassic() throws {
        icons = try .classic()
        themeID = nil
    }
}

/// The small manifest changes on every edit. A theme gets its own immutable directory,
/// so a radius slider never serializes a large PNG collection.
@MainActor public final class LoaderSession: ObservableObject {
    private struct Manifest: Codable {
        let library: Data
        let options: Data
        let themeID: UUID?
        let deviceThemeID: String?
    }

    @Published public private(set) var configuration: Configuration
    @Published public private(set) var saved: Configuration
    @Published public private(set) var applied: HostSnapshot?
    public let host: any TweakHost
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("Library.plist") }

    public var hasUnappliedChanges: Bool { configuration != saved }
    public var isApplied: Bool { applied != nil && !hasUnappliedChanges }

    public init(host: any TweakHost, directory: URL) throws {
        self.host = host
        self.directory = directory
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Library.plist")
        let decoded = fm.fileExists(atPath: file.path)
            ? try PropertyListDecoder().decode(Manifest.self, from: Data(contentsOf: file)) : nil
        let icons: IconTheme
        if let id = decoded?.themeID {
            let root = directory.appendingPathComponent(id.uuidString)
            let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            guard let theme = children.first(where: { $0.pathExtension == "theme" }) else {
                throw LoaderError("The saved theme is missing.")
            }
            icons = try .load(theme)
        } else { icons = try .classic() }
        let loaded = try Configuration(
            library: Library(bundled: Recipe.bundled(), saved: decoded?.library),
            base: decoded.map { try IconOptions(plist: $0.options) } ?? IconOptions(),
            icons: icons, themeID: decoded?.themeID, deviceThemeID: decoded?.deviceThemeID)
        configuration = loaded
        saved = loaded
    }

    @Published public private(set) var applying = false

    private func begin() throws {
        guard !applying else { throw LoaderError("A host change is already in progress.") }
        applying = true
    }

    public func edit(_ change: (inout Configuration) throws -> Void) throws {
        guard !applying else { throw LoaderError("A host change is already in progress.") }
        var next = configuration
        try change(&next)
        configuration = next
    }

    public func revert() {
        guard !applying else { return }
        configuration = saved
    }

    public func apply() async throws {
        try await commit(configuration)
    }

    public func reapply() async throws {
        try begin()
        defer { applying = false }
        let snapshot = saved.snapshot
        try await host.reapply(snapshot)
        applied = snapshot
    }

    public func update(_ edit: (inout Configuration) throws -> Void) async throws {
        let hadDraft = configuration != saved
        var nextSaved = saved
        try edit(&nextSaved)
        try await commit(nextSaved)
        if hadDraft {
            var nextDraft = configuration
            try? edit(&nextDraft)
            configuration = nextDraft
        } else {
            configuration = nextSaved
        }
    }

    private func commit(_ next: Configuration) async throws {
        try begin()
        defer { applying = false }
        let manifest = try Manifest(library: next.library.saved(), options: next.base.plist(), themeID: next.themeID, deviceThemeID: next.deviceThemeID)
        let data = try PropertyListEncoder().encode(manifest)
        let fm = FileManager.default
        let changed = next.themeID != saved.themeID
        var staged: URL?
        defer { if let staged { try? fm.removeItem(at: staged) } }
        if changed, let id = next.themeID {
            let folder = directory.appendingPathComponent(id.uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            staged = folder
            try next.icons.write(to: folder.appendingPathComponent(next.icons.name + ".theme"))
        }
        let snapshot = next.snapshot
        let rollback = host.makeRollback(for: applied ?? saved.snapshot)
        try await host.apply(snapshot)
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            let failure = error
            do { try await rollback() }
            catch {
                applied = nil
                throw LoaderError("Save failed (\(failure.localizedDescription)). Rollback failed (\(error.localizedDescription)). Check the device and reapply.")
            }
            throw failure
        }
        staged = nil
        let old = saved.themeID
        saved = next
        applied = snapshot
        if changed, let old { try? fm.removeItem(at: directory.appendingPathComponent(old.uuidString)) }
    }
}
