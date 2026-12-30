import Foundation
import XCTest
@testable import mtsk

/// Exercise the real JSCore bridge without loading third-party scripts or making requests.
final class LegadoKernelV2CompatibilityTests: XCTestCase {
    private let analyzer = LegadoRuleAnalyzer(
        htmlXPathParser: HTMLXPathParser(), jsonPathParser: JSONPathParser(),
        javaScriptRuntime: JSRuntime(environment: .current, cryptoBridge: CryptoBridge()),
        urlNormalizer: URLNormalizer()
    )

    private func parameters() throws -> LegadoRuntimeParams {
        let source = try LegadoSourceAdapter.decodeLegadoSource(from: [
            "bookSourceName": "兼容性样例", "bookSourceUrl": "https://kernel.example"
        ])
        return LegadoRuntimeParams(key: "书", page: 2, baseURL: source.bookSourceUrl,
                                   book: [:], chapter: [:], filters: [:], source: source)
    }

    private func js(_ script: String, content: String = "<p>外层</p>") throws -> String {
        let params = try parameters()
        let state = LegadoRuleEvaluationState(content: content, baseURL: params.baseURL)
        let output = try analyzer.evaluateLegadoJS(script: script, result: content, params: params, state: state)
        return try XCTUnwrap(output as? String)
    }

    func testExplicitObjectGettersRespectJSONPathAndNestedJavaScript() throws {
        let value = try js("""
        var obj = {meta:{name:'甲'},authors:['一','二']};
        [java.getString('$.meta.name', obj), java.getString('@json:$.meta.name', obj),
         java.getStringList('$.authors[*]', obj).join('/'),
         java.getStringList('@js:result.authors', obj).join('/'),
         java.getString('@js:result.meta.name + "乙"', obj), java.getString('p@text')].join('|')
        """)
        XCTAssertEqual(value, "甲|甲|一/二|一/二|甲乙|外层")
    }

    func testSetContentUsesCurrentObjectAndKeepsLegacyPropertyAccess() throws {
        let value = try js("""
        java.setContent({'meta.name':'原键', meta:{name:'路径'}, count:0, authors:['甲','乙']});
        [java.getString('meta.name'), java.getString('$.meta.name'), java.getString('count'),
         java.getString('missing'), java.getStringList('authors').join('/'),
         java.getString('@js:result.meta.name')].join('|')
        """)
        XCTAssertEqual(value, "原键|路径|0.0||甲/乙|路径")
    }

    func testJSListItemUsesPathAndScriptWithReplacementAndURLResolution() throws {
        let params = try parameters()
        let item = try XCTUnwrap(analyzer.nodes(
            rule: "@js:[{meta:{title:'前缀书名'}, link:'/book/7', tags:['甲','乙']}]",
            content: "html", baseURL: params.baseURL, params: params).first)
        XCTAssertEqual(item.contentOrigin, .nativeObject)
        let state = LegadoRuleEvaluationState(content: item.value, baseURL: item.baseURL,
                                               contentOrigin: item.contentOrigin)
        XCTAssertEqual(try analyzer.string(rule: "$.meta.title##前缀##", node: item, params: params, state: state), "书名")
        XCTAssertEqual(try analyzer.strings(rule: "@json:$.tags[*]", node: item, params: params, state: state), ["甲", "乙"])
        XCTAssertEqual(try analyzer.string(rule: "@js:result.link", node: item, params: params, isURL: true, state: state),
                       "https://kernel.example/book/7")
    }

    func testScriptDelimitersInsideStringsRegexAndCommentsStayInTheScript() throws {
        let rule = #"<Js>var s = '</js>'; /* </js> */ ({title:s.length + '字'})</jS>$.title"#
        let chain = LegadoSourceRuleParser().parseChain(rule)
        XCTAssertEqual(chain.map(\.mode), [.javaScript, .jsonPath])
        XCTAssertEqual(chain.first?.backendRule, "var s = '</js>'; /* </js> */ ({title:s.length + '字'})")
        let script = #"@js:'A##B'.replace(/##/, '|')##B##C"#
        let params = try parameters()
        let node = LegadoRuleNode(value: "text", baseURL: params.baseURL)
        XCTAssertEqual(try analyzer.string(rule: script, node: node, params: params), "A|C")
    }

    func testInlineExpressionsIgnoreBracesInCommentsRegexAndStrings() throws {
        let params = try parameters()
        let node = LegadoRuleNode(value: "text", baseURL: params.baseURL)
        for (script, expected) in [
            (#"{{ '}}'.replace(/}}/g, 'ok') }}"#, "ok"),
            ("{{ /* }} */ (18 / 3).toString() }}", "6"),
            ("{{ 1 + // }}\n 2 }}", "3"),
            (#"{{ JSON.parse('{"data":{"id":"七"}}').data.id }}"#, "七")
        ] {
            let rule = "@js:'" + script + "'"
            XCTAssertEqual(LegadoSourceRuleParser().parseChain(rule).first?.inlineExpressions.first?.raw, script)
            XCTAssertEqual(try analyzer.string(rule: rule, node: node, params: params), expected, script)
        }
    }

    func testURLTemplatesPreserveNestedObjectsMarkersAndPage() throws {
        let params = try parameters()
        let runtime = LegadoAnalyzeURLRuntime(urlNormalizer: URLNormalizer(),
            scriptEvaluator: LegadoScriptEvaluator { [analyzer] script, value, params in
                try analyzer.evaluateLegadoJS(script: script, result: value, params: params)
            })
        for (rule, expected) in [
            ("https://kernel.example/{{ ({outer:{id:'x'}}).outer.id }}/{{page}}", "x/2"),
            ("https://kernel.example/{{ '@js:'.length }}/{{ '}}'.length }}", "4/2"),
            ("<js>'https://kernel.example/'</js><js>result + 'book'</js>", "book"),
            ("https://kernel.example/{{ // }} ignored\n 'chapter' }}", "chapter"),
            ("https://kernel.example/(path<js>'https://kernel.example/ok'</js>", "ok"),
            ("https://kernel.example/?q=(foo@js:'https://kernel.example/found'", "found"),
            ("https://kernel.example/O'Reilly<js>'https://kernel.example/kept'</js>", "kept"),
            ("https://kernel.example/<js>result + '</js>'.length</js>", "5")
        ] {
            let request = try runtime.build(ruleURL: rule, source: params.source, baseURL: params.baseURL,
                                            params: params, resultURL: nil)
            XCTAssertEqual(request.url, "https://kernel.example/" + expected)
        }
    }

    func testXPathTemplatesAndSelectorMarkersArePreserved() {
        let parser = LegadoSourceRuleParser()
        let selector = #"@css:a[data-rule="@js:literal"]@text"#
        XCTAssertEqual(parser.parseChain(selector).count, 1)
        let xpath = "{{//div[@class='name']/text()}}"
        XCTAssertEqual(parser.parseChain(xpath).first?.inlineExpressions.first?.raw, xpath)
        XCTAssertEqual(parser.parseChain("<js>unclosed").first?.backendRule, "<js>unclosed")
        XCTAssertEqual(parser.parseChain("@js:1 // end").first?.backendRule, "1 // end")
    }

    func testNestedGetterPreservesOwnReplacementAndPutText() throws {
        let params = try parameters()
        let node = LegadoRuleNode(value: "text", baseURL: params.baseURL)
        let rule = #"@js:java.getString('$.name##前缀##', {name:'前缀名称'}) + '@put:{hidden:1}'"#
        let state = LegadoRuleEvaluationState(content: node.value, baseURL: params.baseURL)
        XCTAssertEqual(try analyzer.string(rule: rule, node: node, params: params, state: state), "名称@put:{hidden:1}")
        XCTAssertTrue(try XCTUnwrap(LegadoSourceRuleParser().parseChain(rule).first).putAnnotations.isEmpty)
    }

    func testReplacementAndAnnotationContracts() throws {
        let parser = LegadoSourceRuleParser()
        let parsed = try XCTUnwrap(parser.parseChain(#"@put:{"k":"值"}@js:'a##a'##a##b###"#).first)
        XCTAssertEqual(parsed.putAnnotations.map(\.key), ["k"])
        XCTAssertEqual(parsed.backendRule, "'a##a'")
        XCTAssertEqual(parsed.replacement, LegadoReplacement(pattern: "a", replacement: "b", replaceFirst: true))
        XCTAssertEqual(parser.parseChain("title##a##").first?.replacement?.replacement, "")
        XCTAssertNil(parser.parseChain("{{'title##a'}}##b").first?.replacement)
    }

    func testNestedTemplateStringsEscapedRegexAndIncompleteInput() {
        let samples = [
            #"{{ `outer ${`inner }} ${4 / 2}`}` }}"#,
            #"{{ (function(){return /[}/]}}/.test('x')})() }}"#,
            #"{{ 'a\'}}b' + "c" }}"#,
            #"{{ /\/}}/.source }}"#
        ]
        for sample in samples {
            let text = "前😀" + sample + "后{{page}}"
            let spans = LegadoScriptScanner.templates(in: text)
            XCTAssertEqual(spans.map { String(text[$0.range]) }, [sample, "{{page}}"], sample)
        }
        for text in ["{{ {", "{{ '}}", "{{ /* }}", "{{ `未闭合"] {
            XCTAssertTrue(LegadoScriptScanner.templates(in: text).isEmpty)
        }
    }

    func testLineCommentDoesNotSwallowAdjacentScriptOrSelector() {
        let parser = LegadoSourceRuleParser()
        for separator in ["", "\n", "\r\n"] {
            let block = "<js>result // note</js>" + separator
            XCTAssertEqual(parser.parseChain(block + "$.title").map(\.mode), [.javaScript, .jsonPath])
            let scripts = parser.parseChain(block + "<js>result + 2</js>")
            XCTAssertEqual(scripts.map(\.backendRule), ["result // note", "result + 2"])
        }
        let comment = "<js>result // </js> ignored\n + 1</js>$.value"
        XCTAssertEqual(parser.parseChain(comment).first?.backendRule, "result // </js> ignored\n + 1")
    }

    func testRegexAfterConditionalAndDivisionAfterCall() throws {
        let parser = LegadoSourceRuleParser()
        for body in [
            "if (ok(result)) /##/.test(result); 'book'",
            "if (true) {} /##/.test('x'); 'book'",
            "if (ok) { if (ready) {} } else {} /##/.test(result); 'book'",
            "try { work() } catch (e) {} finally {} /##/.test(result); 'book'",
            "const value = {nested:{}} / 2", "({count: 4}) / 2",
            "if (result) /@put:{flag:1}/.test(result); 'book'",
            "getCount(result) / 2", "obj.if(flag) / 2", "obj.return / 2"
        ] {
            let parsed = try XCTUnwrap(parser.parseChain("@js:" + body + "##old##new").first)
            XCTAssertEqual(parsed.backendRule, body)
            XCTAssertEqual(parsed.replacement?.pattern, "old")
            XCTAssertTrue(parsed.putAnnotations.isEmpty)
        }
    }

    func testScriptAfterLiteralURLParenthesisStillRespectsOptionsAndSelectors() throws {
        let url = "https://kernel.example/search?q=(foo<js>result + '&page=' + page</js>"
        let span = try XCTUnwrap(LegadoScriptScanner.nextScript(in: url, from: url.startIndex, inRequestURL: true))
        XCTAssertEqual(String(url[span.body]), "result + '&page=' + page")
        let options = #"https://kernel.example/(p,{"headers":{"X-Note":"<js>literal</js>"},"body":"@js:literal"}"#
        XCTAssertNil(LegadoScriptScanner.nextScript(in: options, from: options.startIndex, inRequestURL: true))
        let selector = "@css:div:contains(<js>literal</js>)@text"
        XCTAssertNil(LegadoScriptScanner.nextScript(in: selector, from: selector.startIndex))
    }

    func testRegexAfterStatementBlockInScriptAndTemplate() throws {
        let code = "if (true) {} /a?/.test('a'); 'ok'"
        let rule = "<js>" + code + "</js>"
        let parsed = try XCTUnwrap(LegadoSourceRuleParser().parseChain(rule).first)
        XCTAssertEqual(parsed.mode, .javaScript)
        XCTAssertEqual(parsed.backendRule, code)
        let inline = "{{" + code + "}}"
        XCTAssertEqual(LegadoScriptScanner.templates(in: inline).count, 1)
        let params = try parameters()
        let node = LegadoRuleNode(value: "text", baseURL: params.baseURL)
        XCTAssertEqual(try analyzer.string(rule: rule, node: node, params: params), "ok")
        XCTAssertEqual(try analyzer.string(rule: "@js:'" + inline + "'", node: node, params: params), "ok")
    }

    func testInlineTemplateCannotWriteOuterRuleAnnotations() throws {
        let body = #"{{ JSON.stringify({key:"@put:{inner:1}"}) + (1 /* @put:{note:2} */) }}"#
        let rule = try XCTUnwrap(LegadoSourceRuleParser().parseChain(body + "@put:{outer:3}").first)
        XCTAssertEqual(rule.putAnnotations.map(\.key), ["outer"])
        XCTAssertEqual(rule.backendRule, body)
        XCTAssertEqual(rule.inlineExpressions.first?.raw, body)
    }

    func testNestedQuotesDoNotEndTheOuterScriptOrCreateAnnotations() throws {
        let params = try parameters()
        let node = LegadoRuleNode(value: "text", baseURL: params.baseURL)
        for literal in ["</js>", "@put:{inner:1}", "a##b"] {
            let rule = "<js>'{{ '\(literal)' }}'</js>"
            let chain = LegadoSourceRuleParser().parseChain(rule)
            XCTAssertEqual(chain.count, 1)
            XCTAssertTrue(try XCTUnwrap(chain.first).putAnnotations.isEmpty)
            XCTAssertEqual(try analyzer.string(rule: rule, node: node, params: params), literal)
        }
    }

    func testNativeItemWithAndWithoutExplicitStateUsesSameFieldSemantics() throws {
        let params = try parameters()
        let item = try XCTUnwrap(analyzer.nodes(
            rule: "@js:[{'meta.name':'原键',meta:{name:'路径'}}]",
            content: "html", baseURL: params.baseURL, params: params).first)
        let state = LegadoRuleEvaluationState(content: item.value, baseURL: item.baseURL,
                                              contentOrigin: item.contentOrigin)
        for (rule, expected) in [("meta.name", "原键"), ("$.meta.name", "路径"), ("@js:result.meta.name", "路径")] {
            XCTAssertEqual(try analyzer.string(rule: rule, node: item, params: params, state: state), expected)
            XCTAssertEqual(try analyzer.string(rule: rule, node: item, params: params), expected)
        }
    }
}
