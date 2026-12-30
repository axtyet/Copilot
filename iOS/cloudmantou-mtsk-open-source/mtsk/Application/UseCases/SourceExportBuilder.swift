//
//  SourceExportBuilder.swift
//  mtsk
//
//  导出书源：每种书源用它自己的格式，不互相转换（两套内核分开就是为了不在格式之间翻译、丢信息）。
//  - 阅读（Legado）书源：原始 JSON 组成数组，阅读与本 App 都能导入；
//  - 香色书源：默认 `.xbs`（按书源名作键的字典，XXTEA 加密，与官方 App 的书源文件逐字节同格式），
//    也可选未加密的 JSON 字典，方便编辑；
//  - 两种都选了：各出一个文件。
//

import Foundation
import UniformTypeIdentifiers

struct SourceExportFile: Equatable {
    let filename: String
    let data: Data
    let contentType: UTType
    /// 这个文件里有几个书源。
    let count: Int
}

enum SourceExportBuilder {
    enum XiangseFormat: Equatable {
        /// 加密的 `.xbs`，官方 App 与本 App 都能直接打开。
        case xbs
        /// 未加密的 JSON 字典（书源名 → 书源），便于查看和编辑。
        case json
    }

    /// 官方 App 声明的类型；与导入时识别的是同一个。
    static let xbsType = UTType(importedAs: "xsreader.config.xbs", conformingTo: .data)

    static func isXiangse(_ source: StoredSource) -> Bool {
        SourceRuntimeEngine.isNativeXiangse(source.normalized.ruleEngine)
    }

    /// 阅读书源在前、香色书源在后；只选了一种就只有一个文件。
    /// `customOrders` 为手动顺序（alias → custom_order 列值）：写回每个书源的
    /// `customOrder` 字段，导出再导入到空库时顺序不丢；未传时保持原始 JSON 原样。
    static func files(for sources: [StoredSource], xiangseFormat: XiangseFormat = .xbs,
                      customOrders: [String: Int] = [:], now: Date = Date()) throws -> [SourceExportFile] {
        let xiangse = sources.filter(isXiangse)
        let legado = sources.filter { !isXiangse($0) }
        let stamp = stampFormatter.string(from: now)
        var files: [SourceExportFile] = []

        if !legado.isEmpty {
            let objects = try legado.map { try exportObject(for: $0, customOrder: customOrders[$0.alias]) }
            let data = try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            files.append(SourceExportFile(filename: filename(for: legado, kind: "阅读书源", stamp: stamp, ext: "json"),
                                          data: data, contentType: .json, count: legado.count))
        }
        if !xiangse.isEmpty {
            let dictionaries = try xiangse.map { source -> [String: Any] in
                guard let object = try exportObject(for: source, customOrder: customOrders[source.alias]) as? [String: Any] else { throw ReaderError.invalidXBS }
                return object
            }
            switch xiangseFormat {
            case .xbs:
                files.append(SourceExportFile(filename: filename(for: xiangse, kind: "香色书源", stamp: stamp, ext: "xbs"),
                                              data: try XBSEncoder.package(dictionaries), contentType: xbsType, count: xiangse.count))
            case .json:
                var container: [String: Any] = [:]
                for dictionary in dictionaries {
                    if let name = dictionary["sourceName"] as? String, !name.isEmpty { container[name] = dictionary }
                }
                let data = try JSONSerialization.data(withJSONObject: container, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                files.append(SourceExportFile(filename: filename(for: xiangse, kind: "香色书源", stamp: stamp, ext: "json"),
                                              data: data, contentType: .json, count: xiangse.count))
            }
        }
        return files
    }

    /// 原始 JSON 原样导出；读不出来才退回编码过的模型（老数据）。
    /// 手动顺序只覆盖 `customOrder` 一个字段，其余原始字段逐字保留；
    /// 原始 JSON 是信封结构（外层按书源名包一层）时写进内层对象，
    /// 与导入侧 `extractCustomOrder` 的读取位置对齐。
    static func exportObject(for source: StoredSource, customOrder: Int? = nil) throws -> Any {
        let object: Any
        if let rawData = source.rawJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: rawData),
           JSONSerialization.isValidJSONObject([parsed]) {
            object = parsed
        } else {
            let encoded = try JSONEncoder().encode(source.source)
            object = try JSONSerialization.jsonObject(with: encoded)
        }
        guard let customOrder, var dictionary = object as? [String: Any] else {
            return object
        }
        if dictionary["sourceName"] == nil, dictionary["bookSourceUrl"] == nil,
           dictionary["customOrder"] == nil,
           let envelopeKey = dictionary.keys.sorted().first(where: { dictionary[$0] is [String: Any] }),
           var nested = dictionary[envelopeKey] as? [String: Any],
           nested["sourceName"] != nil || nested["bookSourceUrl"] != nil || nested["sourceUrl"] != nil {
            nested["customOrder"] = customOrder
            dictionary[envelopeKey] = nested
        } else {
            dictionary["customOrder"] = customOrder
        }
        return dictionary
    }

    /// 只有一个书源时用它的名字，否则用「类别-数量」。
    private static func filename(for sources: [StoredSource], kind: String, stamp: String, ext: String) -> String {
        let base = sources.count == 1 ? safeFilename(sources[0].source.sourceName) : "\(kind)-\(sources.count)"
        return "\(base)-\(stamp).\(ext)"
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    static func safeFilename(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = value
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "book-source" : String(cleaned.prefix(36))
    }
}
