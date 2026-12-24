//
//  XBSHTML+JSExport.swift
//  mtsk
//
//  脚本里的 DOM 接口。`params.nativeTool.XPathParserWithSource(html)` 返回文档，`@js:` 规则可能拿到文档或元素。
//
//  接口以 StandarReader 2.56.1 二进制里的 `TFHppleExports` / `TFHppleElementExports` 为准：两者都只导出
//  5 个**方法**——`raw()`、`content()`、`tagName()`、`attributes()`、`queryWithXPath(xpath)`，没有属性。
//  白皮书 §11.3 第 18 条写的 `searchWithXPathQuery` / `peekAtSearchWithXPathQuery` / `.content` 属性并没有导出给脚本；
//  1084 源里 74 个源写的都是 `queryWithXPath(...)[0].content()`，`searchWithXPathQuery` 一次也没出现（见计划文档第 9 节）。
//

import Foundation
import JavaScriptCore

@objc protocol XBSHTMLNodeExports: JSExport {
    @objc(raw) func jsRaw() -> String
    @objc(content) func jsContent() -> String
    @objc(tagName) func jsTagName() -> String
    @objc(attributes) func jsAttributes() -> [String: String]
    @objc(queryWithXPath:) func queryWithXPath(_ xpath: String) -> [XBSHTMLElement]
}

/// 对根文档取 `raw()` / `content()` / `tagName()` 时官方返回的提示（`0x100105678`）。
let xbsUseOnChildMessage = "请在Child中使用"

extension XBSHTMLDocument: XBSHTMLNodeExports {
    func jsRaw() -> String { xbsUseOnChildMessage }
    func jsContent() -> String { xbsUseOnChildMessage }
    func jsTagName() -> String { xbsUseOnChildMessage }
    func jsAttributes() -> [String: String] { ["title": xbsUseOnChildMessage] }
    func queryWithXPath(_ xpath: String) -> [XBSHTMLElement] { search(xpath) }
}

extension XBSHTMLElement: XBSHTMLNodeExports {
    func jsRaw() -> String { raw }
    func jsContent() -> String { content }
    func jsTagName() -> String { tagName }
    func jsAttributes() -> [String: String] { attributes }
    func queryWithXPath(_ xpath: String) -> [XBSHTMLElement] { search(xpath) }
}
