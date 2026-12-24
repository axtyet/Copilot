//
//  LegadoLenientJSON.swift
//  mtsk
//
//  Gson 宽松模式能读、但标准 JSON 读不了的写法：单引号字符串、未加引号的键、
//  多余的尾逗号、字符串里的真实换行。书源作者常手写这类 loginUi / 菜单。
//  按字符扫描，只在「字符串外」改写，所以 "settype('更新')" 这种双引号里带撇号的值不会被误伤。
//

import Foundation

enum LegadoLenientJSON {
    /// 把宽松写法规整成标准 JSON 文本；已是合法 JSON 时原样返回。
    static func normalized(_ text: String) -> String {
        if let data = text.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return text
        }
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(chars.count)
        var i = 0
        var lastSignificant: Character = "\0"

        func nextNonSpace(after index: Int) -> (Character, Int)? {
            var j = index
            while j < chars.count {
                if !chars[j].isWhitespace { return (chars[j], j) }
                j += 1
            }
            return nil
        }

        while i < chars.count {
            let c = chars[i]
            if c == "\"" || c == "'" {
                // 字符串：统一输出成双引号字符串
                let quote = c
                out.append("\"")
                i += 1
                while i < chars.count {
                    let s = chars[i]
                    if s == "\\", i + 1 < chars.count {
                        let n = chars[i + 1]
                        if n == "'" { out.append("'") }          // JSON 没有 \'
                        else { out.append(s); out.append(n) }
                        i += 2
                        continue
                    }
                    if s == quote { break }
                    if s == "\"" { out.append("\\\"") }           // 单引号串里的裸双引号
                    else if s == "\n" { out.append("\\n") }
                    else if s == "\r" { out.append("\\r") }
                    else if s == "\t" { out.append("\\t") }
                    else { out.append(s) }
                    i += 1
                }
                out.append("\"")
                i += 1
                lastSignificant = "\""
                continue
            }
            if c == "," {
                // 尾逗号
                if let (next, _) = nextNonSpace(after: i + 1), next == "}" || next == "]" {
                    i += 1
                    continue
                }
                out.append(c); lastSignificant = c; i += 1
                continue
            }
            if (c.isLetter || c == "_"), lastSignificant == "{" || lastSignificant == "," {
                // 未加引号的键：标识符后面紧跟冒号
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
                if let (next, _) = nextNonSpace(after: j), next == ":" {
                    out.append("\"" + String(chars[i..<j]) + "\"")
                    lastSignificant = "\""
                    i = j
                    continue
                }
            }
            out.append(c)
            if !c.isWhitespace { lastSignificant = c }
            i += 1
        }
        return out
    }
}
