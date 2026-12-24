//
//  ReaderLocator.swift
//  mtsk
//
//  Created by Codex on 2026/5/3.
//

import Foundation

enum ReaderReadingMode: String, Codable, Hashable, Sendable {
    case paged
    case verticalScroll
}

struct ReaderScreenSize: Codable, Hashable, Sendable {
    let width: Double
    let height: Double

    static let zero = ReaderScreenSize(width: 0, height: 0)

    var isUsable: Bool {
        width > 0 && height > 0
    }
}
struct ReaderLocator: Codable, Hashable, Identifiable, Sendable {
    var id: String { "\(bookID)::\(chapterID)::\(updatedAt.timeIntervalSince1970)" }

    let bookID: String
    let sourceID: String
    let chapterID: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    let paragraphIndex: Int
    let textOffset: Int
    let scrollOffset: Double
    let pageIndex: Int
    let totalPages: Int
    let progressPercent: Double
    let fontSize: Double
    let lineHeight: Double
    let screenSize: ReaderScreenSize
    let readingMode: ReaderReadingMode
    let updatedAt: Date

    static func legacy(
        bookID: String,
        sourceID: String,
        chapterID: String,
        chapterURL: String,
        chapterTitle: String,
        chapterIndex: Int,
        offset: Double,
        updatedAt: Date
    ) -> ReaderLocator {
        let pageIndex = max(Int(offset.rounded()), 0)
        return ReaderLocator(
            bookID: bookID,
            sourceID: sourceID,
            chapterID: chapterID,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: max(chapterIndex, 0),
            paragraphIndex: 0,
            textOffset: 0,
            scrollOffset: offset,
            pageIndex: pageIndex,
            totalPages: 1,
            progressPercent: 0,
            fontSize: 0,
            lineHeight: 0,
            screenSize: .zero,
            readingMode: .paged,
            updatedAt: updatedAt
        )
    }
}

struct ReaderPageLocation: Hashable, Sendable {
    let pageIndex: Int
    let totalPages: Int
    let paragraphIndex: Int
    let textOffset: Int
    let progressPercent: Double
    let screenSize: ReaderScreenSize
    let pageText: String

    static let initial = ReaderPageLocation(
        pageIndex: 0,
        totalPages: 1,
        paragraphIndex: 0,
        textOffset: 0,
        progressPercent: 0,
        screenSize: .zero,
        pageText: ""
    )
}

struct ReaderProgressUpdate: Hashable, Sendable {
    let pageIndex: Int
    let totalPages: Int
    let paragraphIndex: Int
    let textOffset: Int
    let scrollOffset: Double
    let progressPercent: Double
    let fontSize: Double
    let lineHeight: Double
    let screenSize: ReaderScreenSize
    let readingMode: ReaderReadingMode

    static func progressPercent(pageIndex: Int, totalPages: Int) -> Double {
        guard totalPages > 1 else { return 0 }
        return min(max(Double(pageIndex) / Double(totalPages - 1), 0), 1)
    }
}
