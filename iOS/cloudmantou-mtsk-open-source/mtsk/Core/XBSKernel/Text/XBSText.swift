//
//  XBSText.swift
//  mtsk
//
//  香色的文本处理：去 HTML（`-[LCCommonTool removeHtml:regex:cacheRegex:]`，白皮书 §7.3）
//  与响应解码（`parseDataToString:encoding:`，§7.2）。
//

import Foundation

enum XBSHTMLStripper {
    /// 未配置 `removeHtmlRegex` 时的默认剥离正则。
    static let defaultRegex = "<[^>]*>|&nbsp;|&ensp;|&emsp;"

    private static let lineBreakRegex = try! NSRegularExpression(
        pattern: "<p.*?>|<br.*?>|&lt;br/&gt;|&lt;br&gt;|&#13;", options: [.caseInsensitive]
    )
    private static let defaultStripRegex = try! NSRegularExpression(pattern: defaultRegex, options: [.caseInsensitive])

    /// 四步，顺序不能换：
    /// 1. `&lt;` / `&gt;` 还原成尖括号，让被转义的标签暴露出来；
    /// 2. `<p…>`、`<br…>`、`&#13;` 换成 `\n`（注意 `</p>` 不在其中，第 3 步直接删掉）；
    /// 3. 用 `removeHtmlRegex`（缺省为 `defaultRegex`）把剩下的标签与空白实体删掉；
    /// 4. 中文引号实体还原。
    static func removeHtml(_ text: String, regex custom: String? = nil) -> String {
        var result = text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        result = replace(lineBreakRegex, in: result, with: "\n")
        let strip = custom.flatMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) } ?? defaultStripRegex
        result = replace(strip, in: result, with: "")
        if result.contains("&ldquo;") || result.contains("&amp;ldquo;") {
            result = result
                .replacingOccurrences(of: "&amp;ldquo;", with: "“")
                .replacingOccurrences(of: "&ldquo;", with: "“")
                .replacingOccurrences(of: "&amp;rdquo;", with: "”")
                .replacingOccurrences(of: "&rdquo;", with: "”")
        }
        return result
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: NSRegularExpression.escapedTemplate(for: template)
        )
    }
}

enum XBSTextDecoder {
    /// `2147485234` = 0x80000632，GB18030（书源里写 GBK 用的就是它）。
    static let gb18030 = String.Encoding(rawValue: 0x8000_0632)

    /// 三阶容错（白皮书 §7.2）：
    /// 1. 指定了 `responseEncode` 就按它解；没指定先 UTF-8，失败再 GB18030；
    /// 2. 仍然失败：丢掉不合法的 UTF-8 字节序列（iconv 的 ICONV_SET_DISCARD_ILSEQ）；
    /// 3. 对清洗后的数据再解一次。
    static func decode(_ data: Data, encoding: UInt = 0) -> String? {
        if let text = decodeOnce(data, encoding: encoding) { return text }
        return decodeOnce(discardingInvalidUTF8(data), encoding: encoding)
    }

    private static func decodeOnce(_ data: Data, encoding: UInt) -> String? {
        if encoding != 0 {
            return String(data: data, encoding: stringEncoding(encoding))
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb18030)
    }

    /// 书源里的 `NSStringEncoding` 数值，0 为 UTF-8。
    /// `2147485232`（0x80000630，GB 2312-80）按 GB18030 处理：系统按这个编码解 GBK 网页的字节一律返回 nil，
    /// 语料里 145 处 `responseEncode` 写的却正是它；GB18030 是它的超集，解码结果不变。
    /// 白皮书的百分号编码实现（§11.2 模块二）对这两个值也是同样处理。
    static func stringEncoding(_ raw: UInt) -> String.Encoding {
        switch raw {
        case 0: return .utf8
        case 0x8000_0630: return gb18030
        default: return String.Encoding(rawValue: raw)
        }
    }

    /// 逐个校验 UTF-8 序列（含过长编码、代理区、超出 U+10FFFF），不合法的字节直接丢弃。
    static func discardingInvalidUTF8(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let lead = bytes[index]
            let length: Int
            let minimum: UInt32
            switch lead {
            case 0x00...0x7F: output.append(lead); index += 1; continue
            case 0xC2...0xDF: length = 2; minimum = 0x80
            case 0xE0...0xEF: length = 3; minimum = 0x800
            case 0xF0...0xF4: length = 4; minimum = 0x10000
            default: index += 1; continue
            }
            guard index + length <= bytes.count else { index += 1; continue }
            var scalar = UInt32(lead) & (0xFF >> UInt32(length + 1))
            var valid = true
            for offset in 1..<length {
                let byte = bytes[index + offset]
                guard byte & 0xC0 == 0x80 else { valid = false; break }
                scalar = (scalar << 6) | UInt32(byte & 0x3F)
            }
            if valid, scalar >= minimum, scalar <= 0x10FFFF, !(0xD800...0xDFFF).contains(scalar) {
                output.append(contentsOf: bytes[index..<(index + length)])
                index += length
            } else {
                index += 1
            }
        }
        return Data(output)
    }
}
