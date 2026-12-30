import Foundation
import Testing
@testable import mtsk
#if canImport(UIKit)
import UIKit
#endif

#if canImport(UIKit)
@MainActor
struct RecentCoverImagesTests {
    private let first = LocalBookFiles.directory(String(repeating: "a", count: 64))
    private let second = LocalBookFiles.directory(String(repeating: "b", count: 64))
    private let filename = UUID().uuidString + ".jpg"

    private func retains(_ old: String?, _ new: String?, url: String? = nil) -> Bool {
        let key = RecentCoverImages.key(sourceID: "test", coverURL: url, localPath: old, width: 90, height: 120)
        return RecentCoverImages.keepsShownImage(previousKey: key, sourceID: "test", coverURL: url,
                                                 localPath: new, width: 90, height: 120)
    }

    @Test func recognizesOnlyGeneratedCustomCoverPaths() {
        let name = "custom-cover-" + filename
        #expect(RecentCoverImages.isCustomCover(BookCustomCoverFiles.root.appendingPathComponent(filename).path))
        #expect(RecentCoverImages.isCustomCover(first.appendingPathComponent(name).path))
        #expect(!RecentCoverImages.isCustomCover(first.appendingPathComponent("contents/" + name).path))
        #expect(!RecentCoverImages.isCustomCover(first.appendingPathComponent("custom-cover-invalid.jpg").path))
        #expect(!RecentCoverImages.isCustomCover("/cache/" + name))
    }

    @Test func retainsOnlyWithinSameLocalBook() {
        let original = first.appendingPathComponent("contents/cover.jpg").path
        let custom = first.appendingPathComponent("custom-cover-" + filename).path
        #expect(retains(original, custom))
        #expect(retains(custom, original))
        #expect(!retains(custom, second.appendingPathComponent("contents/cover.jpg").path))
        #expect(!retains(custom, nil))
    }

    @Test func sharedRemoteURLDoesNotRetainRemovedCustomCover() {
        let url = "https://example.org/shared.jpg"
        let custom = BookCustomCoverFiles.root.appendingPathComponent(filename).path
        #expect(!retains(custom, nil, url: url))
        #expect(!retains(custom, "/cache/shared.jpg", url: url))
        #expect(retains(nil, "/cache/shared.jpg", url: url))
    }

    private static func image(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
    }

    @Test func reuseKeyIgnoresDisplaySizeAndCachedLocalPathForRemoteCover() {
        let url = "https://example.org/cover.jpg"
        let small = RecentCoverImages.key(sourceID: "src", coverURL: url, localPath: nil, width: 73, height: 98)
        let large = RecentCoverImages.key(sourceID: "src", coverURL: url, localPath: nil, width: 124, height: 172)
        #expect(small != large)

        let reuse = RecentCoverImages.reuseKey(sourceID: "src", coverURL: url, localPath: nil)
        #expect(!reuse.isEmpty)
        // 网络缓存文件只是这张远程图的落地副本，与 nil 路径是同封面。
        #expect(reuse == RecentCoverImages.reuseKey(sourceID: "src", coverURL: url, localPath: "/cache/abc.img"))
        #expect(reuse == RecentCoverImages.reuseKey(sourceID: "src", coverURL: " \(url) ", localPath: ""))
        #expect(reuse != RecentCoverImages.reuseKey(sourceID: "other", coverURL: url, localPath: nil))

        let custom = BookCustomCoverFiles.root.appendingPathComponent(filename).path
        #expect(reuse != RecentCoverImages.reuseKey(sourceID: "src", coverURL: url, localPath: custom))
        #expect(RecentCoverImages.reuseKey(sourceID: "src", coverURL: nil, localPath: nil).isEmpty)
    }

    @Test func customCoverReuseKeyKeepsLocalPathsSeparate() {
        let url = "https://example.org/shared.jpg"
        let customA = BookCustomCoverFiles.root.appendingPathComponent(UUID().uuidString + ".jpg").path
        let customB = BookCustomCoverFiles.root.appendingPathComponent(UUID().uuidString + ".jpg").path
        let keyA = RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: customA)
        let remote = RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: nil)
        #expect(keyA != remote)
        #expect(keyA != RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: customB))
        #expect(keyA == RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: customA))
    }

    @Test func crossSizeRecentImageIsReusedUntilExactSizeExists() {
        let url = "https://example.org/cross-size.jpg"
        let smallKey = RecentCoverImages.key(sourceID: "test", coverURL: url, localPath: nil, width: 73, height: 98)
        let largeKey = RecentCoverImages.key(sourceID: "test", coverURL: url, localPath: nil, width: 124, height: 172)
        let reuse = RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: nil)
        let small = Self.image(.red)
        let large = Self.image(.blue)
        defer { RecentCoverImages.removeAll() }

        RecentCoverImages.store(small, forKey: smallKey, reuseKey: reuse)
        // 详情页封面位尺寸不同，首帧复用列表里已解码的图，不再回落占位。
        #expect(RecentCoverImages.recentImage(forKey: largeKey, reuseKey: reuse) === small)
        // 新尺寸解码完成后优先返回原尺寸的图，列表尺寸仍拿到自己那张。
        RecentCoverImages.store(large, forKey: largeKey, reuseKey: reuse)
        #expect(RecentCoverImages.recentImage(forKey: largeKey, reuseKey: reuse) === large)
        #expect(RecentCoverImages.recentImage(forKey: smallKey, reuseKey: reuse) === small)
    }

    @Test func removeAllClearsCrossSizeReuse() {
        let url = "https://example.org/clear.jpg"
        let key = RecentCoverImages.key(sourceID: "test", coverURL: url, localPath: nil, width: 73, height: 98)
        let reuse = RecentCoverImages.reuseKey(sourceID: "test", coverURL: url, localPath: nil)
        RecentCoverImages.store(Self.image(.green), forKey: key, reuseKey: reuse)
        RecentCoverImages.removeAll()
        #expect(RecentCoverImages.recentImage(forKey: key, reuseKey: reuse) == nil)
    }

    @Test func localBookCoverCacheKeyIsolatesBooksSharingRelativeEPUBCoverPath() {
        let sharedRelativePath = "contents/OEBPS/Images/cover.jpg"
        let firstKey = LocalBookCover.cacheKey(
            bookID: String(repeating: "a", count: 64),
            path: sharedRelativePath,
            width: 90,
            height: 120
        )
        let secondKey = LocalBookCover.cacheKey(
            bookID: String(repeating: "b", count: 64),
            path: sharedRelativePath,
            width: 90,
            height: 120
        )
        #expect(firstKey != secondKey)

        let firstCover = Self.image(.red)
        let secondCover = Self.image(.blue)
        defer { RecentCoverImages.removeAll() }

        RecentCoverImages.store(firstCover, forKey: firstKey)
        #expect(RecentCoverImages.cache.object(forKey: secondKey as NSString) == nil)
        RecentCoverImages.store(secondCover, forKey: secondKey)
        #expect(RecentCoverImages.cache.object(forKey: firstKey as NSString) === firstCover)
        #expect(RecentCoverImages.cache.object(forKey: secondKey as NSString) === secondCover)
    }
}
#endif
