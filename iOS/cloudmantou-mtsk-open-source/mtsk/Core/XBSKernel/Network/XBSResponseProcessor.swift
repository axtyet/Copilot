//
//  XBSResponseProcessor.swift
//  mtsk
//
//  `-[LPNetWork processReceiveData:config:userInfo:error:]`（`0x100089498`，白皮书 §7.1）的前两个阶段：
//  1. `responseDecryptType == "encryptType1"`：内置密钥 XXTEA 解密；
//  2. `responseFormatType`：把字节转成解析器要的对象（默认字符串）。
//
//  在调用方线程上同步执行：产物里的 HTML 文档要交给同一线程上的规则求值与 JavaScriptCore。
//

import Foundation

enum XBSResponseError: Error, Equatable, LocalizedError {
    case decryptFailed
    case undecodable
    case invalidXML
    case fileWriteFailed

    var errorDescription: String? {
        switch self {
        case .decryptFailed: return "响应解密失败"
        case .undecodable: return "响应无法解码为文本"
        case .invalidXML: return "响应不是合法的 XML"
        case .fileWriteFailed: return "响应写入缓存文件失败"
        }
    }
}

enum XBSResponseProcessor {
    /// - Parameter fileRoot: `filePath` 格式写文件的目录，与 `nativeTool` 的文件目录相同，脚本才读得到。
    static func process(
        _ data: Data, request: XBSRequest, fileRoot: URL = XBSNativeTool.defaultFileRoot
    ) throws -> Any {
        var data = data
        if request.responseDecryptType == "encryptType1" {
            guard let plain = XBSResponseDecryptor.decrypt(data) else { throw XBSResponseError.decryptFailed }
            data = plain
        }
        let encoding = request.responseEncode

        switch request.responseFormatType {
        case "html":
            guard let text = XBSTextDecoder.decode(data, encoding: encoding) else { throw XBSResponseError.undecodable }
            guard let document = XBSHTMLDocument(html: text) else { throw XBSResponseError.undecodable }
            return document
        case "xml":
            guard let dict = XBSXMLDictionary.parse(data) else { throw XBSResponseError.invalidXML }
            return dict
        case "json":
            // AFJSONResponseSerializer 在选择 DOM / 命名 JS 解析器之前解码，readingOptions 为 0。
            guard let object = try? JSONSerialization.jsonObject(with: data) else {
                throw XBSActionError.invalidResponse("无内容2")
            }
            return object
        case "data":
            return data
        case "base64str":
            return data.base64EncodedString()
        case "filePath":
            // 白皮书两处写法不一（`lpnetcache/<时间戳>`、`lp fileCache/<UUID>`），文件名脚本读不到，取 UUID。
            let url = fileRoot.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: fileRoot, withIntermediateDirectories: true)
                try data.write(to: url)
            } catch {
                throw XBSResponseError.fileWriteFailed
            }
            return url.path
        default:
            guard let text = XBSTextDecoder.decode(data, encoding: encoding) else { throw XBSResponseError.undecodable }
            return text
        }
    }

}

/// `encryptType1`：`LCViewLayerDraw` 的 `decryptData(data, nil)`（白皮书 §2.1.2）。
/// 与 `.xbs` 容器同一把内置密钥；末尾 4 字节是明文长度。
enum XBSResponseDecryptor {
    /// `"凼褆滿金溡候…"` 的 UTF-8 前 16 字节（同 `XBSDecoder`，那个文件在冻结清单里，不动它）。
    static let defaultKey = Data([0xe5, 0x87, 0xbc, 0xe8, 0xa4, 0x86, 0xe6, 0xbb, 0xbf, 0xe9, 0x87, 0x91, 0xe6, 0xba, 0xa1, 0xe5])

    static func decrypt(_ data: Data, key: Data = defaultKey) -> Data? {
        guard data.count >= 8, data.count % 4 == 0,
              let plain = XXTEA.decrypt(data, key: key), plain.count >= 4 else { return nil }
        let tail = plain.suffix(4)
        let length = tail.reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard length <= plain.count - 4 else { return nil }
        return plain.prefix(length)
    }
}

/// `XMLDictionaryParser` 的缺省行为：属性加 `_` 前缀，文本放 `__text`，根节点名放 `__name`；
/// 只有文本的子节点折叠成字符串，空节点丢掉，同名兄弟节点变数组，文本去首尾空白。
enum XBSXMLDictionary {
    static func parse(_ data: Data) -> [String: Any]? {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else { return nil }
        return root
    }

    private final class Node {
        let name: String
        var dict: [String: Any] = [:]
        var text = ""
        var hasStructure = false

        init(name: String, attributes: [String: String]) {
            self.name = name
            for (key, value) in attributes { dict["_" + key] = value }
            hasStructure = !attributes.isEmpty
        }
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var stack: [Node] = []
        var root: [String: Any]?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            flushText()
            stack.last?.hasStructure = true
            stack.append(Node(name: elementName, attributes: attributeDict))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(data: CDATABlock, encoding: .utf8) ?? ""
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            flushText()
            guard let node = stack.popLast() else { return }
            guard let parent = stack.last else {
                var dict = node.dict
                dict["__name"] = node.name
                root = dict
                return
            }
            let value: Any
            if node.hasStructure {
                value = node.dict
            } else if let text = node.dict["__text"] {
                value = text
            } else {
                return
            }
            switch parent.dict[node.name] {
            case nil: parent.dict[node.name] = value
            case var array as [Any]: array.append(value); parent.dict[node.name] = array
            case let existing?: parent.dict[node.name] = [existing, value]
            }
        }

        /// 子元素前后的文本各算一段，多段时 `__text` 是数组。
        private func flushText() {
            guard let node = stack.last else { return }
            let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
            node.text = ""
            guard !text.isEmpty else { return }
            switch node.dict["__text"] {
            case nil: node.dict["__text"] = text
            case var array as [Any]: array.append(text); node.dict["__text"] = array
            case let existing?: node.dict["__text"] = [existing, text]
            }
        }
    }
}
