import Foundation
import XCTest
@testable import mtsk

final class JSChallengeDetectorTests: XCTestCase {
    func testCnJSChallengeOn200IsDetected() {
        XCTAssertTrue(JSChallengeDetector.isJSChallenge(
            statusCode: 200,
            headers: ["Content-Type": "text/html; charset=utf-8", "x-challenge": "cn-js"]
        ))
    }

    func testHeaderNameAndValueAreCaseInsensitive() {
        XCTAssertTrue(JSChallengeDetector.isJSChallenge(
            statusCode: 200,
            headers: ["X-Challenge": "CN-JS"]
        ))
        XCTAssertTrue(JSChallengeDetector.isJSChallenge(
            statusCode: 200,
            headers: ["x-challenge": "javascript"]
        ))
    }

    func testNormal200IsNotChallenge() {
        XCTAssertFalse(JSChallengeDetector.isJSChallenge(
            statusCode: 200,
            headers: ["Content-Type": "text/html; charset=utf-8"]
        ))
    }

    func testInteractiveChallengeIsNotJSChallenge() {
        // captcha 需要真人交互，后台 WebView 过不了，不应触发回退。
        XCTAssertFalse(JSChallengeDetector.isJSChallenge(
            statusCode: 200,
            headers: ["x-challenge": "captcha"]
        ))
    }

    func testNonSuccessStatusIsNotJSChallenge() {
        XCTAssertFalse(JSChallengeDetector.isJSChallenge(
            statusCode: 403,
            headers: ["x-challenge": "cn-js"]
        ))
        XCTAssertFalse(JSChallengeDetector.isJSChallenge(
            statusCode: nil,
            headers: ["x-challenge": "cn-js"]
        ))
    }

    func testChallengeDocumentMarkers() {
        let challenge = """
        <html><script>
        document.cookie = "__cn_v=" + token + "; path=/";
        location.reload();
        </script></html>
        """
        XCTAssertTrue(JSChallengeDetector.isChallengeDocument(challenge))
        XCTAssertFalse(JSChallengeDetector.isChallengeDocument("<html><body>第一章 正文</body></html>"))
        XCTAssertFalse(JSChallengeDetector.isChallengeDocument(nil))
        XCTAssertFalse(JSChallengeDetector.isChallengeDocument(""))
    }
}
