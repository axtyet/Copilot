import Foundation
import XCTest
@testable import mtsk

/// 封面缓存放行规则：Content-Type 不是 image/* 时按文件头判断是否真的是图片。
final class CoverStoreImageSniffTests: XCTestCase {
    func testRecognizesCommonImageSignatures() {
        XCTAssertTrue(CoverStore.looksLikeImageData(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]))) // JPEG
        XCTAssertTrue(CoverStore.looksLikeImageData(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]))) // PNG
        XCTAssertTrue(CoverStore.looksLikeImageData(Data(Array("GIF89a".utf8)))) // GIF
        XCTAssertTrue(CoverStore.looksLikeImageData(Data([0x42, 0x4D, 0x36, 0x00]))) // BMP
        var webp = Data(Array("RIFF".utf8))
        webp.append(contentsOf: [0x24, 0x00, 0x00, 0x00])
        webp.append(contentsOf: Array("WEBPVP8 ".utf8))
        XCTAssertTrue(CoverStore.looksLikeImageData(webp))
        var heic = Data([0x00, 0x00, 0x00, 0x18])
        heic.append(contentsOf: Array("ftypheic".utf8))
        XCTAssertTrue(CoverStore.looksLikeImageData(heic))
    }

    func testRejectsNonImageBodies() {
        XCTAssertFalse(CoverStore.looksLikeImageData(Data()))
        XCTAssertFalse(CoverStore.looksLikeImageData(Data([0xFF, 0xD8])))
        XCTAssertFalse(CoverStore.looksLikeImageData(Data("<html><body>403</body></html>".utf8)))
        XCTAssertFalse(CoverStore.looksLikeImageData(Data("{\"error\":\"forbidden\"}".utf8)))
        // RIFF 但不是 WEBP（例如 WAV）不放行
        var wav = Data(Array("RIFF".utf8))
        wav.append(contentsOf: [0x24, 0x00, 0x00, 0x00])
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        XCTAssertFalse(CoverStore.looksLikeImageData(wav))
    }

    // MARK: - 磁盘上限 / TTL / 体积 / 负缓存簿记（纯逻辑）

    private func entry(
        _ path: String, size: Int64, ageDays: Double, now: Date
    ) -> CoverCachePolicy.Entry {
        let date = now.addingTimeInterval(-ageDays * 86_400)
        return .init(path: path, size: size, modifiedAt: date, accessedAt: date)
    }

    func testEvictionExpiresOldAndLRUToNinetyPercent() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let entries = [
            entry("expired", size: 10, ageDays: 100, now: now),
            entry("old", size: 60, ageDays: 10, now: now),
            entry("mid", size: 60, ageDays: 5, now: now),
            entry("new", size: 60, ageDays: 1, now: now)
        ]
        // 过期先走；剩余 180 > 上限 100，LRU 淘汰到 90 以内：old、mid 走，new 留。
        let evict = CoverCachePolicy.evictionPaths(
            entries: entries, now: now, maxBytes: 100, ttl: 90 * 86_400)
        XCTAssertEqual(Set(evict), ["expired", "old", "mid"])
        // 未超上限且未过期不淘汰；protected 本轮保留。
        XCTAssertEqual(CoverCachePolicy.evictionPaths(
            entries: [entry("a", size: 50, ageDays: 1, now: now)],
            now: now, maxBytes: 100, ttl: 90 * 86_400), [])
        let protected = CoverCachePolicy.evictionPaths(
            entries: entries, now: now, maxBytes: 100, ttl: 90 * 86_400,
            protectedPaths: ["old", "expired"])
        XCTAssertFalse(protected.contains("old"))
        XCTAssertFalse(protected.contains("expired"))
    }

    func testOversizedAndFailureBookkeeping() {
        XCTAssertFalse(CoverCachePolicy.isOversized(byteCount: -1), "未知长度不误杀")
        XCTAssertFalse(CoverCachePolicy.isOversized(
            byteCount: Int64(CoverCachePolicy.maxDownloadBytes)))
        XCTAssertTrue(CoverCachePolicy.isOversized(
            byteCount: Int64(CoverCachePolicy.maxDownloadBytes) + 1))

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(CoverCachePolicy.isFailureActive(
            failedAt: now.addingTimeInterval(-100), ttl: 600, now: now))
        XCTAssertFalse(CoverCachePolicy.isFailureActive(
            failedAt: now.addingTimeInterval(-601), ttl: 600, now: now))
        XCTAssertFalse(CoverCachePolicy.isFailureActive(
            failedAt: now.addingTimeInterval(3600), ttl: 600, now: now),
            "未来失败时间不无限推迟重试")

        // 簿记修剪：过期清掉，超容清最旧，字典不无界增长。
        var entries: [(key: String, at: Date, ttl: TimeInterval)] = [
            (key: "expired", at: now.addingTimeInterval(-1000), ttl: 600)
        ]
        for index in 0..<10 {
            entries.append((key: "k\(index)",
                            at: now.addingTimeInterval(-Double(100 - index)), ttl: 600))
        }
        let prune = CoverCachePolicy.prunedFailureKeys(
            entries: entries, now: now, capacity: 5)
        XCTAssertTrue(prune.contains("expired"))
        XCTAssertEqual(prune.count, 1 + 5)
        XCTAssertFalse(prune.contains("k9"), "最新失败保留")
    }
}
