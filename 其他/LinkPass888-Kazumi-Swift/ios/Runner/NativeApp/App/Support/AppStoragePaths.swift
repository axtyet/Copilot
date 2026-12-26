import Foundation

enum AppStoragePaths {
    static var applicationSupportRoot: URL {
        (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL.temporaryDirectory
    }

    static var storageRoot: URL {
        applicationSupportRoot.appending(path: "Kazumi", directoryHint: .isDirectory)
    }

    static var rulesRoot: URL {
        storageRoot.appending(path: "rules", directoryHint: .isDirectory)
    }

    static var imagesRoot: URL {
        storageRoot.appending(path: "images", directoryHint: .isDirectory)
    }

    static var cacheRoot: URL {
        storageRoot.appending(path: "cache", directoryHint: .isDirectory)
    }

    @discardableResult
    static func prepareDirectories() throws -> URL {
        let manager = FileManager.default
        let root = storageRoot
        for directory in [root, rulesRoot, cacheRoot, imagesRoot] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return root
    }
}