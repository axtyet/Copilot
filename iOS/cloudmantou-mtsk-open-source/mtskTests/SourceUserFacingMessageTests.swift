import XCTest
@testable import mtsk

final class SourceUserFacingMessageTests: XCTestCase {
    func testFiltersTechnicalDiagnosticsAndPreservesActionableMessages() {
        XCTAssertTrue(SourceUserFacingMessage.isTechnicalDiagnostic("legado.bookWorld page=1 items=0 nodes=0"))
        XCTAssertTrue(SourceUserFacingMessage.isTechnicalDiagnostic("blockedBySourceStructuralFuse=true"))
        XCTAssertTrue(SourceUserFacingMessage.isTechnicalDiagnostic("runtimeEngine=local weakFallbackOnly=true"))
        XCTAssertFalse(SourceUserFacingMessage.isTechnicalDiagnostic("请先完成站点登录后再重试。"))
        XCTAssertFalse(SourceUserFacingMessage.isTechnicalDiagnostic("HTTP 403 访问被拒绝"))

        XCTAssertEqual(
            SourceUserFacingMessage.sanitize("page=1 items=0 parseFailureKind=emptyNodes", fallback: "加载失败，请稍后重试。"),
            "加载失败，请稍后重试。"
        )
        XCTAssertEqual(
            SourceUserFacingMessage.sanitize("  请先登录书源站点  ", fallback: "加载失败，请稍后重试。"),
            "请先登录书源站点"
        )
        XCTAssertEqual(
            SourceUserFacingMessage.sanitize("   ", fallback: "加载失败，请稍后重试。"),
            "加载失败，请稍后重试。"
        )
    }
}
