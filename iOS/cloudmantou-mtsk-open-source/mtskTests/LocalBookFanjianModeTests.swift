import Foundation
import Testing
@testable import mtsk

@Suite("Local book fanjianMode")
struct LocalBookFanjianModeTests {
    private func makeBook(mode: Int?) -> LocalBook {
        LocalBook(
            id: "fanjian-test",
            title: "本地书",
            author: "",
            format: .txt,
            chapters: [.init(path: "chapter-0.txt", title: "第一章")],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 0),
            fanjianMode: mode
        )
    }

    @Test func modeRoundTrips() throws {
        let data = try JSONEncoder().encode(makeBook(mode: 2))
        let decoded = try JSONDecoder().decode(LocalBook.self, from: data)
        #expect(decoded.fanjianMode == 2)
    }

    @Test func missingModeDecodesAsFollowGlobal() throws {
        // 旧存档没有这个字段时应解码为 nil（跟随全局），不能丢书。
        let data = try JSONEncoder().encode(makeBook(mode: nil))
        let decoded = try JSONDecoder().decode(LocalBook.self, from: data)
        #expect(decoded.fanjianMode == nil)
        #expect(decoded.id == "fanjian-test")
    }
}
