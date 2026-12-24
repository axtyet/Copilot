//
//  ContentSaveFence.swift
//  mtsk
//
//  Ported from Android BookHelp.kt (ContentSaveFence / ContentSaveToken / ContentSaveKey)
//  Coordinates chapter content cache invalidation, version tracking, and prevents stale writes.
//

import Foundation

struct ContentSaveKey: Hashable, Sendable {
    let bookUrl: String
    let chapterIndex: Int

    init(bookUrl: String, chapterIndex: Int) {
        self.bookUrl = bookUrl
        self.chapterIndex = chapterIndex
    }
}

struct ContentSaveState: Sendable, Equatable {
    var version: UInt64
    var fileName: String?

    init(version: UInt64 = 0, fileName: String? = nil) {
        self.version = version
        self.fileName = fileName
    }
}

struct ContentSaveToken: Sendable, Equatable {
    let key: ContentSaveKey
    let folderName: String
    let version: UInt64

    init(key: ContentSaveKey, folderName: String = "", version: UInt64 = 0) {
        self.key = key
        self.folderName = folderName
        self.version = version
    }
}

final class ContentSaveFence: @unchecked Sendable {
    static let shared = ContentSaveFence()

    private let lock = NSLock()
    private var states: [ContentSaveKey: ContentSaveState] = [:]

    init() {}

    func state(for key: ContentSaveKey) -> ContentSaveState {
        lock.lock()
        defer { lock.unlock() }
        return states[key] ?? ContentSaveState()
    }

    func token(bookUrl: String, chapterIndex: Int, folderName: String = "") -> ContentSaveToken {
        let key = ContentSaveKey(bookUrl: bookUrl, chapterIndex: chapterIndex)
        let ver = state(for: key).version
        return ContentSaveToken(key: key, folderName: folderName, version: ver)
    }

    func isCurrent(token: ContentSaveToken) -> Bool {
        state(for: token.key).version == token.version
    }

    func invalidate(key: ContentSaveKey) {
        lock.lock()
        defer { lock.unlock() }
        var current = states[key] ?? ContentSaveState()
        current.version += 1
        states[key] = current
    }

    func invalidate(bookUrl: String, chapterIndex: Int) {
        invalidate(key: ContentSaveKey(bookUrl: bookUrl, chapterIndex: chapterIndex))
    }

    func invalidate(bookUrl: String) {
        lock.lock()
        defer { lock.unlock() }
        for (key, var current) in states where key.bookUrl == bookUrl {
            current.version += 1
            states[key] = current
        }
    }

    func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        for (key, var current) in states {
            current.version += 1
            states[key] = current
        }
    }

    func writeIfCurrent(
        key: ContentSaveKey,
        expectedVersion: UInt64,
        fileName: String? = nil,
        write: () throws -> Void
    ) rethrows -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = states[key] ?? ContentSaveState()
        guard current.version == expectedVersion else {
            return false
        }
        try write()
        states[key] = ContentSaveState(
            version: expectedVersion,
            fileName: fileName ?? current.fileName
        )
        return true
    }

    func replace(
        key: ContentSaveKey,
        fileName: String? = nil,
        write: () throws -> Void
    ) rethrows {
        lock.lock()
        defer { lock.unlock() }
        let current = states[key] ?? ContentSaveState()
        let nextVersion = current.version + 1
        try write()
        states[key] = ContentSaveState(
            version: nextVersion,
            fileName: fileName ?? current.fileName
        )
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        states.removeAll()
    }
}
