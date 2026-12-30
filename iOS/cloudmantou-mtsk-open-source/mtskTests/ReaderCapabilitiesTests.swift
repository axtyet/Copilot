import Foundation
import Testing
@testable import mtsk

@Suite("Reader capabilities")
struct ReaderCapabilitiesTests {
    @Test func onlineShowsNetworkEntries() {
        let capabilities = ReaderCapabilities.online

        #expect(capabilities.showsBookmarks)
        #expect(capabilities.showsAnnotations)
        #expect(capabilities.showsCatalogRefresh)
        #expect(capabilities.showsSourceSwitch)
        #expect(capabilities.showsChapterCache)
        #expect(capabilities.showsReadAloud)
        #expect(!capabilities.showsOriginalLayout)
    }

    @Test func comicShowsCatalogPageTurnCacheSettingsAndSourceSwitch() {
        let capabilities = ReaderCapabilities.comic

        #expect(capabilities.showsSourceSwitch)
        #expect(capabilities.showsPageTurnMenu)
        #expect(capabilities.showsChapterCache)
        #expect(!capabilities.showsBookmarks)
        #expect(!capabilities.showsAnnotations)
        #expect(!capabilities.showsCatalogRefresh)
        #expect(!capabilities.showsReadAloud)
        #expect(!capabilities.showsOriginalLayout)

        let items = ReaderBottomBar.makeItems(
            capabilities: capabilities,
            accessibilityIDPrefix: "comic.tab",
            isSelected: { _ in false },
            action: { _ in }
        )
        #expect(items.map(\.id) == ["catalog", "pageTurn", "cache", "settings", "sourceSwitch"])
        #expect(items.map { $0.accessibilityID ?? "" } == [
            "comic.tab.catalog", "comic.tab.pageTurn", "comic.tab.cache", "comic.tab.settings", "comic.tab.sourceSwitch"
        ])
        // 纸墨底栏图标统一由资源名经 InkReader.symbol(forAsset:) 解析；设置按钮保留文字 “A”。
        #expect(items.map(\.inkSymbol) == ["list.bullet", "book.pages", "arrow.down.circle", nil, "arrow.triangle.2.circlepath"])
    }

    @Test func localTextBooksHideNetworkEntries() {
        let txt = ReaderCapabilities.local(format: .txt, usesOriginalEPUB: false)
        let epub = ReaderCapabilities.local(format: .epub, usesOriginalEPUB: false)

        for capabilities in [txt, epub] {
            #expect(capabilities.showsBookmarks)
            #expect(capabilities.showsAnnotations)
            #expect(capabilities.showsReadAloud)
            #expect(!capabilities.showsCatalogRefresh)
            #expect(!capabilities.showsSourceSwitch)
            #expect(!capabilities.showsChapterCache)
        }
        #expect(!txt.showsOriginalLayout)
        #expect(epub.showsOriginalLayout)
    }

    @Test func pdfAndOriginalLayoutHideBookmarks() {
        let pdf = ReaderCapabilities.local(format: .pdf, usesOriginalEPUB: false)
        let original = ReaderCapabilities.local(format: .epub, usesOriginalEPUB: true)

        #expect(!pdf.showsBookmarks)
        #expect(!pdf.showsAnnotations)
        #expect(!original.showsBookmarks)
        #expect(!original.showsAnnotations)
        #expect(original.showsOriginalLayout)
        // PDF 可朗读文字层，原始 EPUB 排版不提供听书入口。
        #expect(pdf.showsReadAloud)
        #expect(!original.showsReadAloud)
    }

    @Test func localCustomSwipeActionsMatchBookmarkCapabilityAndKeepReadAloudDecisionSeparate() {
        let cases: [(LocalBook.Format, Bool)] = [
            (.txt, false),
            (.epub, false),
            (.pdf, false),
            (.epub, true)
        ]
        for (format, usesOriginalEPUB) in cases {
            let capabilities = ReaderCapabilities.local(format: format, usesOriginalEPUB: usesOriginalEPUB)
            let actions = ReaderSwipeGestureConfiguration.localSupportedActions(
                supportsBookmarks: capabilities.showsBookmarks
            )
            #expect(actions.contains(.toggleBookmark) == capabilities.showsBookmarks)
            #expect(!actions.contains(.openSourceSwitch))
            #expect(actions.contains(.exitReader))
            #expect(actions.contains(.openCatalog))
            #expect(actions.contains(.toggleNightMode))
            #expect(actions.contains(.toggleMenu))
            // 本地手势白名单显式保留 .toggleReadAloud，不直接等同于 showsReadAloud。
            #expect(actions.contains(.toggleReadAloud))
        }
    }

    @Test func repeatedFailurePolicySuppressesNormalJumpButAllowsExplicitRetry() {
        let failedChapter = ChapterItem(
            sourceID: "src-1",
            title: "第十章",
            url: "https://example.org/c10",
            bookUrl: "https://example.org/book",
            index: 9
        )

        #expect(ReaderRepeatedFailurePolicy.shouldSuppress(
            activeFailedChapterID: failedChapter.id,
            activeFailedChapterURL: failedChapter.url,
            targetChapter: failedChapter,
            context: .jumpChapter,
            retry: false
        ))
        #expect(!ReaderRepeatedFailurePolicy.shouldSuppress(
            activeFailedChapterID: failedChapter.id,
            activeFailedChapterURL: failedChapter.url,
            targetChapter: failedChapter,
            context: .jumpChapter,
            retry: true
        ))
    }

    @Test func catalogJumpRecoveryPolicyPreservesLoginPaymentAndSourceMissingActions() {
        let blockedIssue = ReaderIssue(
            title: "书源需要登录或购买",
            message: "请先登录或解锁章节",
            recoverySuggestion: "完成登录或购买后重试",
            presentation: .banner,
            actions: [.retryFailedLoad, .openLogin, .openPayment, .skipFailedChapter, .reloadCatalog, .openCatalog, .copyDiagnostics],
            context: .jumpChapter,
            chapterTitle: "VIP 第十章",
            failedChapterID: "ch-10",
            failedChapterURL: "https://example.org/c10",
            errorCategory: "blocked",
            underlyingMessage: "loginUrl=https://example.org/login payUrl=https://example.org/pay"
        )
        let blockedActions = ReaderCatalogJumpRecoveryPolicy.actions(for: blockedIssue, canSwitchSource: true)
        #expect(blockedActions.contains(.openLogin))
        #expect(blockedActions.contains(.openPayment))
        #expect(blockedActions.contains(.retryFailedLoad))
        #expect(blockedActions.contains(.switchSource))
        #expect(blockedActions.contains(.openCatalog))
        #expect(blockedActions.contains(.skipFailedChapter))
        #expect(!blockedActions.contains(.reloadCatalog))
        #expect(blockedActions.contains(.copyDiagnostics))
        #expect(ReaderRecoveryAction.dismiss.rawValue == "返回原章")
        #expect(ReaderCatalogJumpRecoveryPolicy.displayTitle(for: .retryFailedLoad) == "重试正文")
        #expect(ReaderCatalogJumpRecoveryPolicy.displayTitle(for: .openCatalog) == "打开目录")

        let missingSourceIssue = ReaderIssue(
            title: "书源已不存在",
            message: "书源已被删除",
            recoverySuggestion: "请换源",
            presentation: .blocking,
            actions: [.switchSource, .openCatalog, .copyDiagnostics, .closeReader],
            context: .jumpChapter,
            chapterTitle: "第一章",
            failedChapterID: "ch-1",
            failedChapterURL: "https://example.org/c1",
            errorCategory: "sourceMissing",
            underlyingMessage: "source not found"
        )
        let missingActions = ReaderCatalogJumpRecoveryPolicy.actions(for: missingSourceIssue, canSwitchSource: true)
        #expect(!missingActions.contains(.retryFailedLoad))
        #expect(missingActions.contains(.switchSource))
        #expect(missingActions.contains(.openCatalog))

        let fallbackNoSource = ReaderCatalogJumpRecoveryPolicy.actions(for: nil, canSwitchSource: false)
        #expect(fallbackNoSource == [.retryFailedLoad, .openCatalog])
    }
}
