import Foundation
@testable import mtsk

/// PR-00：TTS 重构的固定样例。
///
/// 只放数据与构造辅助，不放测试断言，也不触碰生产代码。
/// 所有样例的标识、正文、配置都固定，保证改前改后的对照输入一致。
enum TTSRefactorFixtures {

    // MARK: - 书籍

    /// 书 A：三章。第一章 10 个段落（按默认分段各成一段音频），第二章两段短章，第三章为末章。
    /// 正文包含引号、书名号、表情字符和中英文标点，用于核对 UTF-16 偏移与分段。
    enum BookA {
        static let bookID = "fixture-book-a"
        static let sourceID = "fixture-source-a"
        static let title = "书 A：灯下笔记"
        static let author = "测试作者"

        static let chapter1Paragraphs: [String] = [
            TTSRefactorFixtures.makeLongParagraph(seed: "灯下笔记，第一页"),
            TTSRefactorFixtures.makeLongParagraph(seed: "她抬头看了看窗外，轻声说：“今晚的风，比昨天暖一些。”"),
            TTSRefactorFixtures.makeLongParagraph(seed: "桌上的茶已经凉了。🍵"),
            TTSRefactorFixtures.makeLongParagraph(seed: "「真的要继续读下去吗？」少年问，指尖停在书脊上"),
            TTSRefactorFixtures.makeLongParagraph(seed: "没有人回答，远处像谁把夜色拉长了一寸"),
            TTSRefactorFixtures.makeLongParagraph(seed: "她把书签夹在第七页，那里画着一只很小的纸鹤"),
            TTSRefactorFixtures.makeLongParagraph(seed: "“别急，”她终于开口，“故事还没到最要紧的地方。”"),
            TTSRefactorFixtures.makeLongParagraph(seed: "时钟敲了十一下，灯光在墙上晃了晃"),
            TTSRefactorFixtures.makeLongParagraph(seed: "窗外开始下雨，雨点落在铁皮雨棚上，噼噼啪啪"),
            TTSRefactorFixtures.makeLongParagraph(seed: "他合上眼，又睁开，书页上的字比刚才亮了一点")
        ]

        /// 第一段长、第二段短，按默认分段规则得到两段。
        static let chapter2Paragraphs: [String] = [
            TTSRefactorFixtures.makeLongParagraph(seed: "第二章开始得很突然：门开了，又关上了"),
            "“谁？”她问。回答她的是一阵脚步声。"
        ]

        static let chapter3Paragraphs: [String] = [
            "最后一章只剩一句话：故事在这里停住，听的人自己往下想。"
        ]

        static let context = ReadAloudBookContext(
            bookID: bookID,
            bookTitle: title,
            author: author,
            coverURL: ""
        )

        static let chapters: [ReadAloudChapter] = [
            TTSRefactorFixtures.makeChapter(chapter1Paragraphs, index: 0, title: "第一章 起点", sourceID: sourceID, bookID: bookID),
            TTSRefactorFixtures.makeChapter(chapter2Paragraphs, index: 1, title: "第二章 门", sourceID: sourceID, bookID: bookID),
            TTSRefactorFixtures.makeChapter(chapter3Paragraphs, index: 2, title: "第三章 停住", sourceID: sourceID, bookID: bookID)
        ]
    }

    /// 书 B：不同书籍标识与来源，复用书 A 第一章第二段作为其中一段。
    /// 用于“先请求 A、切到 B、再回到 A”的交错测试。
    enum BookB {
        static let bookID = "fixture-book-b"
        static let sourceID = "fixture-source-b"
        static let title = "书 B：另一盏灯"
        static let author = "测试作者"

        static let reusedParagraph = TTSRefactorFixtures.BookA.chapter1Paragraphs[1]

        static let chapter1Paragraphs: [String] = [
            reusedParagraph,
            "这是书 B 自己的段落，用来和书 A 交错。"
        ]

        static let context = ReadAloudBookContext(
            bookID: bookID,
            bookTitle: title,
            author: author,
            coverURL: ""
        )

        static let chapters: [ReadAloudChapter] = [
            TTSRefactorFixtures.makeChapter(chapter1Paragraphs, index: 0, title: "第一章 重读", sourceID: sourceID, bookID: bookID)
        ]
    }

    /// 默认分段以 120 个字素为目标合并短段。把正文补到 120～240 字素之间，
    /// 每个段落各成一段且不触发句级拆分，便于构造“第一章至少十个可播段”的固定样例。
    static func makeLongParagraph(seed: String) -> String {
        let filler = "灯下的纸页翻过一半，屋里只剩钟摆的声音，远处偶尔传来列车鸣笛。"
        return seed + "：" + String(repeating: filler, count: 4)
    }

    /// 空章与加载失败章的样例取值（正文为空字符串时由章节源直接用 `ReadAloudChapter` 承载）。
    static let emptyChapter = makeChapter(
        [],
        index: 3,
        title: "空章",
        sourceID: BookA.sourceID,
        bookID: BookA.bookID
    )

    static func makeChapter(
        _ paragraphs: [String],
        index: Int,
        title: String,
        sourceID: String,
        bookID: String
    ) -> ReadAloudChapter {
        ReadAloudChapter(
            index: index,
            title: title,
            text: paragraphs.joined(separator: "\n\n"),
            sourceID: sourceID,
            chapterID: "\(bookID)-ch\(index)",
            chapterURL: "fixture://\(sourceID)/chapter/\(index)"
        )
    }

    // MARK: - 偏移与分段

    /// 原文子串在整章文本中的 UTF-16 起始偏移；用于“切换音色后按原文位置找回当前句”。
    static func utf16Offset(of substring: String, in text: String) -> Int? {
        let range = (text as NSString).range(of: substring)
        guard range.location != NSNotFound else { return nil }
        return range.location
    }

    static func segmentTexts(of chapter: ReadAloudChapter) -> [String] {
        SpeechTextSegmenter.segment(text: chapter.text, chapterID: chapter.chapterID).map(\.text)
    }

    // MARK: - 音频

    /// 生成一段合法的 16 kHz 单声道 16-bit PCM 静音 WAV。
    /// 测试里需要“能解码、时长已知、非空”的音频时使用，不依赖真实语音服务。
    static func silentWAVData(durationSeconds: Double = 0.2, sampleRate: Int = 16_000) -> Data {
        let sampleCount = max(Int((durationSeconds * Double(sampleRate)).rounded()), 1)
        let dataByteCount = sampleCount * 2
        let byteRate = sampleRate * 2
        let blockAlign = 2
        var data = Data()

        func appendASCII(_ string: String) {
            data.append(contentsOf: Array(string.utf8))
        }
        func appendUInt32(_ value: UInt32) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataByteCount))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(1)
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(byteRate))
        appendUInt16(UInt16(blockAlign))
        appendUInt16(16)
        appendASCII("data")
        appendUInt32(UInt32(dataByteCount))
        data.append(Data(count: dataByteCount))
        return data
    }

    // MARK: - 配置与凭据

    /// 测试用内存凭据存储。替代各测试文件里重复定义的同名类。
    final class InMemoryCredentialStore: SecureCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]

        func data(for account: String) -> Data? {
            lock.withLock { storage[account] }
        }

        @discardableResult
        func save(
            _ data: Data,
            for account: String,
            accessibility: SecureCredentialAccessibility
        ) -> Bool {
            lock.withLock { storage[account] = data }
            return true
        }

        @discardableResult
        func remove(account: String) -> Bool {
            lock.withLock { storage.removeValue(forKey: account) }
            return true
        }
    }

    /// 为配置补齐必填凭据，保持“已配置且启用”的第三方配置状态。
    @discardableResult
    static func fillRequiredCredentials(
        for profile: TTSProviderProfile,
        value: String = "fixture-test-key",
        in secureStore: any SecureCredentialStoring
    ) -> Bool {
        var saved = true
        for descriptor in profile.kind.defaultCredentialSchema where descriptor.required {
            saved = profile.saveCredential(value, for: descriptor.id, to: secureStore) && saved
        }
        return saved
    }

    // MARK: - 隔热环境

    /// 每次测试独立的 UserDefaults 域，避免污染 standard。
    final class TemporaryUserDefaults {
        let suiteName: String
        let defaults: UserDefaults

        init?(prefix: String = "tts-refactor") {
            let name = "\(prefix)-\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: name) else { return nil }
            self.suiteName = name
            self.defaults = defaults
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    /// 每次测试独立的音频缓存目录。
    struct TemporaryAudioCache {
        let directory: URL
        let cache: TTSAudioCache

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func makeTemporaryAudioCache() -> TemporaryAudioCache {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tts-refactor-cache-\(UUID().uuidString)", isDirectory: true)
        return TemporaryAudioCache(
            directory: directory,
            cache: TTSAudioCache(customDirectoryURL: directory)
        )
    }

    // MARK: - 会员门

    /// 空权益商店客户端：配合 `.storeKit` 策略得到“非 Pro”，配合 `.selfSigned` 得到“全部解锁”。
    private actor PremiumFixtureClient: PremiumStoreClient {
        func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }
        func currentEntitlements() async -> [PremiumTransactionSnapshot] { [] }
        func sync() async throws {}
        func purchase(productID: String) async throws -> PremiumPurchaseOutcome { .cancelled }
        nonisolated func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> {
            AsyncStream { $0.finish() }
        }
    }

    /// 构造确定性的会员门：`unlocked == true` 为 Pro 全权益，`false` 为免费用户。
    /// 必须在测试中显式注入 `premiumGateProvider`，不要依赖 `PremiumGate.current`（它可能为 nil，
    /// 而 `SpeechAccessPolicy` 在 gate 为 nil 时默认放行）。
    @MainActor
    static func makePremiumGate(unlocked: Bool, defaults: UserDefaults) -> PremiumGate {
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        let store = EntitlementStore(
            client: PremiumFixtureClient(),
            buildPolicy: unlocked ? .selfSigned : .storeKit
        )
        return PremiumGate(entitlements: store, defaults: defaults)
    }

    /// 固定时钟的官方额度存储，默认日上限 1800 秒。
    @MainActor
    static func makeQuotaStore(
        defaults: UserDefaults,
        secureStore: any SecureCredentialStoring,
        dailyLimitSeconds: TimeInterval = OfficialListeningQuotaStore.defaultDailyLimitSeconds,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
    ) -> OfficialListeningQuotaStore {
        OfficialListeningQuotaStore(
            dailyLimitSeconds: dailyLimitSeconds,
            defaults: defaults,
            secureStore: secureStore,
            keychainAccount: "tts-refactor-quota-\(UUID().uuidString)",
            now: now
        )
    }

    /// 录音播放页的系统语音快捷入口等依赖的播放速率键（`ReadAloudSessionStore` 内部同名私有键）。
    static let playbackRateDefaultsKey = "com.mtsk.readaloud.playback_rate"
}
