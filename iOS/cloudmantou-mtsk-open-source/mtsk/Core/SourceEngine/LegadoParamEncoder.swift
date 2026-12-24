//
//  LegadoParamEncoder.swift
//  mtsk
//
//  Created by Codex on 2026/5/8.
//

import Foundation

/// 参数编码器（100% 对标 Android AnalyzeUrl.encodeParams）
///
/// ## Android 完整逻辑（AnalyzeUrl.kt line 287-329 + line 331-343）
///
/// ```kotlin
/// // charset 分支：
/// //   null/空 → checkEncoded=true (逐值检测是否已编码)
/// //   "escape" → EncoderUtils.escape() (JavaScript 风格 %uXXXX 编码)
/// //   其他    → URLEncoder.encode(value, charset) (标准 URL 编码)
///
/// // isQuery 分支：
/// //   true  → 整体检测 NetworkUtils.encodedQuery() → queryEncoder.encode()
/// //   false → 逐字段拆分 key=value → appendEncoded() 逐值编码
/// ```
///
/// ## 已编码检测（避免双重编码）
///
/// Android 使用两个 BitSet 分别定义 Query 和 Form 的保留字符集：
/// - **Query 保留**: `!$&()*+,-./:;=?@[\\]^_`{|}~` + 字母数字
/// - **Form 保留**: `*-._` + 字母数字
///
/// 检测算法：遍历字符串，遇到非保留字符时检查是否为 `%XX` 格式
enum LegadoParamEncoder {

    /// 对标 Android encodeParams(params, charset, isQuery)
    ///
    /// - Parameters:
    ///   - params: 原始参数字符串，格式为 `key1=val1&key2=val2`
    ///   - charset: 字符集名称（nil/"escape"/"utf-8"/"gbk"等）
    ///   - isQuery: true=URL Query 参数, false=POST Form 参数
    static func encode(
        _ params: String,
        charset: String?,
        isQuery: Bool = false
    ) -> String {
        // ★ Android 对标修正（t6-fix1）：charset=null 时 checkEncoded 应为 true
        //
        // Android: val checkEncoded = TextUtils.isEmpty(charset)
        //   TextUtils.isEmpty(null) → true  （null 被视为空）
        //
        // 原实现 bug：
        //   charset=nil → nil?.trimmingCharacters = nil → nil.isEmpty = false → false==true = false ✗
        //   修正后：
        //   charset=nil → nil != false → true ✓
        let checkEncoded = (charset?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)

        // 解析 charset 三分支：null(escape) / escape / 具体字符集
        let resolvedCharset: String.Encoding? = resolveCharset(charset)

        // ★ Query 快速路径（对标 Android line 295-301）
        if isQuery, let enc = resolvedCharset {
            if Self.isURLEncodedQuery(params) {
                return params
            }
            return encodeQueryString(params, charset: enc)
        }

        // ★ Form / Escape 慢速路径（对标 Android line 303-328）
        return encodeFormFields(params, checkEncoded: checkEncoded, resolvedCharset: resolvedCharset)
    }

    /// 对标 Android appendEncoded(value, checkEncoded, charset)
    ///
    /// 决策流程：
    /// ```
    /// checkEncoded && encodedForm(value)? → 原样保留
    /// charset == nil ("escape")?     → escape(value)
    /// else                          → URLEncode(value, charset)
    /// ```
    static func encodeValue(_ value: String, checkEncoded: Bool, charset: String.Encoding?) -> String {
        if checkEncoded && Self.isURLEncodedForm(value) {
            return value
        }
        guard let enc = charset else {
            return escape(value)
        }
        // ★ Android 对齐（t6-fix3）：Form 编码空格用 + 不用 %20
        // 此方法仅被 encodeFormFields（form 路径）调用，故使用 form 专用编码器
        return formPercentEncode(value, using: enc)
    }

    // MARK: - Charset 解析

    /// 解析 charset 名称为 Encoding（对标 Android line 290-292）
    ///
    /// - Returns: nil 表示 "escape" 模式
    private static func resolveCharset(_ raw: String?) -> String.Encoding? {
        // ★ P0-3 修正：name 可能为 nil（raw 为 nil 时），需先解包
        let name = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let name, !name.isEmpty else { return .utf8 }  // 未指定或空 → UTF-8
        if name == "escape" { return nil }          // 特殊值 → nil（走 escape 路径）

        switch name {
        case "utf-8", "utf8": return .utf8
        case "gbk", "gb2312", "gb_2312-80", "gb-2312", "gb18030", "gb-18030", "gb18030-2000":
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            ))
        case "big5": return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue)))
        default:
            // 尝试 IANA 名称映射（name → CFStringEncoding → NSStringEncoding）
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    // MARK: - 已编码检测（对标 Android NetworkUtils.encodedQuery / encodedForm）

    /// 检测字符串是否已经是 URL Query 格式的编码（对标 Android encodedQuery）
    ///
    /// Query 保留字符集（较宽松）：`!$&()*+,-./:;=?@[\]^_\`{|}~` + alnum
    static func isURLEncodedQuery(_ str: String) -> Bool {
        return !needsEncoding(str, allowedChars: queryAllowedChars)
    }

    /// 检测字符串是否已经是 URL Form 格式的编码（对标 Android encodedForm）
    ///
    /// Form 保留字符集（严格）：`*-._` + alnum
    static func isURLEncodedForm(_ str: String) -> Bool {
        return !needsEncoding(str, allowedChars: formAllowedChars)
    }

    /// 核心检测算法（对标 Android line 98-148）
    private static func needsEncoding(_ str: String, allowedChars: Set<Character>) -> Bool {
        var i = str.startIndex
        while i < str.endIndex {
            let c = str[i]
            if allowedChars.contains(c) {
                i = str.index(after: i)
                continue
            }
            // 检查是否是 %XX 序列（已编码的字符）
            if c == "%",
               let next1 = str.index(i, offsetBy: 1, limitedBy: str.endIndex),
               let next2 = str.index(i, offsetBy: 2, limitedBy: str.endIndex),
               next2 < str.endIndex,
               isHexDigit(str[next1]),
               isHexDigit(str[next2]) {
                i = str.index(i, offsetBy: 3)
                continue
            }
            // 遇到需要编码的字符 → 判定为未编码
            return true
        }
        return false
    }

    private static func isHexDigit(_ c: Character) -> Bool {
        switch c {
        case "0"..."9", "a"..."f", "A"..."F": return true
        default: return false
        }
    }

    /// Query 不需编码的字符集（对标 Android notNeedEncodingQuery BitSet）
    private static let queryAllowedChars: Set<Character> = {
        var set = Set<Character>()
        for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            set.insert(c)
        }
        for c in "!$&()*+,-./:;=?@[\\]^_`{|}~" {
            set.insert(c)
        }
        return set
    }()

    /// Form 不需编码的字符集（对标 Android notNeedEncodingForm BitSet）
    private static let formAllowedChars: Set<Character> = {
        var set = Set<Character>()
        for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            set.insert(c)
        }
        for c in "*-._" {
            set.insert(c)
        }
        return set
    }()

    // MARK: - 编码方法

    /// JavaScript 风格 escape 编码（对标 Android EncoderUtils.escape）
    ///
    /// 特点：
    /// - 空格编码为 %20（非 +）
    /// - 非 ASCII 字符按 Unicode 码点编码为 %uXXXX
    /// - ASCII 特殊字符编码为 %XX
    ///
    /// 示例：
    /// - `"hello"` → `"hello"`
    /// - `"hello world"` → `"hello%20world"`
    /// - `"中文"` → `"%u4e2d%u6587"`
    static func escape(_ src: String) -> String {
        var result = ""
        for char in src {
            let code = Int(char.unicodeScalars.first!.value)
            // 保留 [0-9][a-z][A-Z]
            if (48...57).contains(code) || (65...90).contains(code) || (97...122).contains(code) {
                result.append(char)
                continue
            }
            // 按 Unicode 码点编码
            if code < 16 {
                result.append("%0\(String(format: "%x", code))")
            } else if code < 256 {
                result.append("%\(String(format: "%x", code))")
            } else {
                result.append("%u\(String(format: "\(code < 0x1000 ? "0" : "")%x", code))")
            }
        }
        return result
    }

    /// 标准 Percent 编码（通用，用于 Query 等非 Form 场景）
    ///
    /// 将字符串按指定字符集编码为字节序列，然后对每个字节做 %XX 编码。
    /// 保留字符：`ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~`
    /// 空格编码为 %20（非 +）
    static func percentEncode(_ value: String, using encoding: String.Encoding) -> String {
        guard let data = value.data(using: encoding, allowLossyConversion: false) else {
            return value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
        }
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return data.map { byte -> String in
            let scalar = UnicodeScalar(Int(byte))
            guard let s = scalar else { return String(format: "%%%02X", byte) }
            if unreserved.contains(Character(s)) {
                return String(s)
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    /// Form 专用 Percent 编码（对标 Android URLEncoder.encode）
    ///
    /// 与 percentEncode 的区别：
    /// - 空格编码为 **+** 而非 **%20**（application/x-www-form-urlencoded 规范）
    /// - 使用 **formAllowedChars** 作为保留字符集（仅保留 `*-._` + alnum）
    /// - 所有其他字符（含中文等）按 charset 编码后 %XX 处理
    static func formPercentEncode(_ value: String, using encoding: String.Encoding) -> String {
        guard let data = value.data(using: encoding, allowLossyConversion: false) else {
            // fallback：无法编码时使用标准 percent encode + 替换空格
            return (value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value)
                .replacingOccurrences(of: "%20", with: "+")
        }
        return data.map { byte -> String in
            // ★ Android 对齐：空格(0x20) → "+" （URLEncoder.encode 规范行为）
            if byte == 0x20 { return "+" }
            let scalar = UnicodeScalar(Int(byte))
            guard let s = scalar else { return String(format: "%%%02X", byte) }
            if formAllowedChars.contains(Character(s)) {
                return String(s)
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    /// Query 字符串整体编码（对标 Android queryEncoder.encode）
    ///
    /// ★ 与普通 percentEncode 的区别：
    /// 使用 queryAllowedChars 保留字符集，保留 `=&?/:@+,$` 等 URL query 结构字符
    /// 避免将 `key=val1&key2=val2` 编码成无法解析的形式
    static func encodeQueryString(_ query: String, charset: String.Encoding) -> String {
        guard let data = query.data(using: charset, allowLossyConversion: false) else {
            return percentEncode(query, using: charset)
        }
        return data.map { byte -> String in
            let scalar = UnicodeScalar(Int(byte))
            guard let s = scalar else { return String(format: "%%%02X", byte) }
            let c = Character(s)
            if queryAllowedChars.contains(c) {
                return String(s)
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    // MARK: - Form 逐字段编码

    /// POST Form 逐字段编码（对标 Android encodeParams 的 form 路径）
    private static func encodeFormFields(
        _ fieldsText: String,
        checkEncoded: Bool,
        resolvedCharset: String.Encoding?
    ) -> String {
        var result = [String]()
        var pos = fieldsText.startIndex

        while pos < fieldsText.endIndex {
            // 找到下一个 & 分隔符
            let ampRange = fieldsText[pos..<fieldsText.endIndex].range(of: "&") ?? (fieldsText.endIndex..<fieldsText.endIndex)
            let ampOffset = ampRange.lowerBound

            // 在当前段内查找 =
            let eqRange = fieldsText[pos..<ampOffset].range(of: "=")

            let key: Substring
            let value: Substring?

            if eqRange == nil || (eqRange != nil && eqRange!.lowerBound >= ampOffset) {
                key = fieldsText[pos..<ampOffset]
                value = nil
            } else {
                key = fieldsText[pos..<eqRange!.lowerBound]
                let valStart = fieldsText.index(eqRange!.lowerBound, offsetBy: 1)
                value = fieldsText[valStart..<ampOffset]
            }

            // ★ appendEncoded(key) (对标 Android line 339)
            let encodedKey = encodeValue(String(key), checkEncoded: checkEncoded, charset: resolvedCharset)

            if let v = value {
                // ★ appendEncoded("=" + value) (对标 Android line 341-342)
                let encodedVal = encodeValue(String(v), checkEncoded: checkEncoded, charset: resolvedCharset)
                result.append("\(encodedKey)=\(encodedVal)")
            } else {
                result.append(encodedKey)
            }

            pos = ampOffset < fieldsText.endIndex ? fieldsText.index(after: ampOffset) : fieldsText.endIndex
        }

        return result.joined(separator: "&")
    }
}
