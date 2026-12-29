import Foundation
import XCTest
@testable import mtsk

final class LegadoBookHelpFormatterTests: XCTestCase {

    /// Some sources return the intro as a styled HTML card. The CSS inside
    /// `<style>` must not survive as visible intro text; the card's body
    /// text stays.
    func testIntroStripsStyleBlockContentsButKeepsCardText() {
        let raw = """
        <style>*{box-sizing:border-box}.hero{color:#fff}</style>\
        <div class="hero">贰一陆</div><p>本书档案</p><p>简介正文。</p>
        """
        let intro = LegadoBookHelpFormatter.intro(raw)
        XCTAssertFalse(intro.contains("box-sizing"), intro)
        XCTAssertFalse(intro.contains(".hero"), intro)
        XCTAssertTrue(intro.contains("贰一陆"), intro)
        XCTAssertTrue(intro.contains("本书档案"), intro)
        XCTAssertTrue(intro.contains("简介正文。"), intro)
    }

    func testIntroStripsScriptAndHeadBlocks() {
        let raw = "<head><title>页面标题</title><style>.a{color:red}</style></head>"
            + "<script>var token = 1;</script>正文简介"
        let intro = LegadoBookHelpFormatter.intro(raw)
        XCTAssertFalse(intro.contains("页面标题"), intro)
        XCTAssertFalse(intro.contains("color:red"), intro)
        XCTAssertFalse(intro.contains("var token"), intro)
        XCTAssertTrue(intro.contains("正文简介"), intro)
    }

    func testIntroStripsUppercaseStyleWithAttributes() {
        let intro = LegadoBookHelpFormatter.intro(
            "<STYLE type=\"text/css\">.a{color:red}</STYLE>简介"
        )
        XCTAssertFalse(intro.contains("color:red"), intro)
        XCTAssertTrue(intro.contains("简介"), intro)
    }

    func testIntroStripsMultipleInterleavedBlocks() {
        let intro = LegadoBookHelpFormatter.intro(
            "甲<style>.a{}</style>乙<script>evil()</script>丙"
        )
        XCTAssertEqual(intro, "甲乙丙")
    }

    func testIntroStripsNoscriptAndTemplateBlocks() {
        let intro = LegadoBookHelpFormatter.intro(
            "<noscript>请启用脚本</noscript><template><p>模板内容</p></template>正文"
        )
        XCTAssertFalse(intro.contains("请启用脚本"), intro)
        XCTAssertFalse(intro.contains("模板内容"), intro)
        XCTAssertTrue(intro.contains("正文"), intro)
    }

    /// An unclosed block runs to the end of the string, matching how a
    /// browser would treat the remainder; text before it is kept.
    func testIntroStripsUnclosedStyleBlockToEnd() {
        let intro = LegadoBookHelpFormatter.intro("简介前文<style>.a{color:red}")
        XCTAssertTrue(intro.contains("简介前文"), intro)
        XCTAssertFalse(intro.contains("color:red"), intro)

        XCTAssertEqual(
            LegadoBookHelpFormatter.intro("<style>.a{color:red}被样式吞掉的文字"),
            ""
        )
    }

    func testIntroKeepsPlainTextAndBracesWithoutTags() {
        XCTAssertEqual(LegadoBookHelpFormatter.intro("这是一个简介。"), "这是一个简介。")
        XCTAssertEqual(
            LegadoBookHelpFormatter.intro("公式 {a:b} 不是 CSS"),
            "公式 {a:b} 不是 CSS"
        )
        XCTAssertEqual(LegadoBookHelpFormatter.intro(nil), "")
        XCTAssertEqual(LegadoBookHelpFormatter.intro(""), "")
    }

    func testAuthorStripsStyleAndScriptBlocks() {
        XCTAssertEqual(
            LegadoBookHelpFormatter.author("<style>.a{color:red}</style><b>nick</b>"),
            "nick"
        )
        XCTAssertEqual(
            LegadoBookHelpFormatter.author("<script>evil()</script>作者：张三"),
            "张三"
        )
    }

    /// Custom elements whose names merely start with a non-content tag
    /// name (`<style-card>` etc.) are ordinary markup: only the tags are
    /// stripped, the visible text inside stays.
    func testHyphenatedCustomElementsKeepVisibleText() {
        XCTAssertEqual(
            LegadoBookHelpFormatter.author("<style-card>作者：张三</style-card>"),
            "张三"
        )
        XCTAssertEqual(
            LegadoBookHelpFormatter.intro(
                "<style>.card{color:red}</style><style-card>简介正文。</style-card>"
            ),
            "简介正文。"
        )
        for tag in ["script-card", "head-card", "title-card", "noscript-card", "template-card"] {
            XCTAssertEqual(
                LegadoBookHelpFormatter.intro("<\(tag)>简介正文。</\(tag)>"),
                "简介正文。",
                tag
            )
        }
    }

    /// Omitting `</head>` before `<body>` is valid HTML; the head block
    /// ends there instead of swallowing the whole intro.
    func testIntroHeadWithOmittedCloseTagKeepsBodyText() {
        let raw = "<html><head><title>页面标题</title>"
            + "<style>.card{color:red}</style>"
            + "<body class=\"card\">简介正文。</body></html>"
        let intro = LegadoBookHelpFormatter.intro(raw)
        XCTAssertFalse(intro.contains("页面标题"), intro)
        XCTAssertFalse(intro.contains("color:red"), intro)
        XCTAssertTrue(intro.contains("简介正文。"), intro)
    }

    /// An unclosed `head` with no `body` after it must not swallow the
    /// visible text; its `title`/`style` contents are still removed.
    func testIntroUnclosedHeadWithoutBodyKeepsVisibleText() {
        let raw = "<head><title>页面标题</title>"
            + "<style>.a{color:red}</style>简介正文。"
        let intro = LegadoBookHelpFormatter.intro(raw)
        XCTAssertFalse(intro.contains("页面标题"), intro)
        XCTAssertFalse(intro.contains("color:red"), intro)
        XCTAssertTrue(intro.contains("简介正文。"), intro)
    }
}
