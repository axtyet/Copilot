//
//  ConfigTransferCatalogTests.swift
//  mtskTests
//
//  白名单完整性核对：扫描工程源码里的 @AppStorage 用法，
//  确保"界面上能开关的功能"要么已登记进 ConfigTransferCatalog，要么显式排除。
//
//  这是防止漏项的唯一可靠手段——靠人工记忆必然会有开关忘记登记，
//  而这种漏项表现出来是"换了设备后某个开关莫名其妙变回默认"，极难排查。
//

import XCTest
@testable import mtsk

final class ConfigTransferCatalogTests: XCTestCase {

    /// 被测 App 的源码目录，从 `#filePath` 推导，不写死任何绝对路径，
    /// 这样本地、CI、任何人的 clone 位置都能跑。
    ///
    /// 布局假定 `mtskTests/` 与 `mtsk/` 同级。
    private static var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)     // .../mtskTests/ConfigTransferCatalogTests.swift
            .deletingLastPathComponent()     // .../mtskTests
            .deletingLastPathComponent()     // .../<工程根>
            .appendingPathComponent("mtsk", isDirectory: true)
    }

    func testSourceRootIsResolvable() {
        // 这条先失败比后面几千次文件遍历失败更容易看懂原因。
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: Self.sourceRoot.path,
            isDirectory: &isDirectory
        )
        XCTAssertTrue(
            exists && isDirectory.boolValue,
            "找不到被测源码目录：\(Self.sourceRoot.path)。请确认 mtskTests 与 mtsk 目录同级。"
        )
    }

    func testEveryAppStorageKeyIsRegisteredOrExplicitlyExcluded() throws {
        let keys = try scanAppStorageKeys()
        XCTAssertFalse(keys.isEmpty, "没有扫描到任何 @AppStorage 用法，说明源码路径配置有误：\(Self.sourceRoot.path)")

        let registered = Set(ConfigTransferCatalog.switches.map(\.key))
        let excluded = ConfigTransferCatalog.excludedKeys
        let unknown = keys.subtracting(registered).subtracting(excluded).sorted()

        XCTAssertTrue(
            unknown.isEmpty,
            """
            发现 \(unknown.count) 个未登记的开关键。它们不会随「配置管理」迁移。
            请把它们加入 ConfigTransferCatalog.switches（应当迁移），
            或加入 ConfigTransferCatalog.excludedKeys（凭据/一次性状态/内容数据）：
            \(unknown.joined(separator: "\n"))
            """
        )
    }

    func testRegisteredKeysAreNeverStale() throws {
        // 登记了但源码里根本不存在的键，通常是笔误（打错字母），
        // 会让该开关永远导不出去。
        //
        // 注意：并非所有登记键都能被扫描到——通过 `UserDefaults` 直接读写、
        // 由 `@Published var` + didSet 落盘、或经由符号常量拼装的键都不会出现在
        // @AppStorage 里。因此这里只报"与某个已扫描键仅差大小写"这类明显笔误，
        // 不把"扫描不到"本身当成错误。
        let keys = try scanAppStorageKeys()
        XCTAssertFalse(keys.isEmpty)
        let registered = ConfigTransferCatalog.switches.map(\.key)
        let lookup = Set(keys.map { $0.lowercased() })
        let suspicious = registered.filter { lookup.contains($0.lowercased()) && !keys.contains($0) }
        XCTAssertTrue(
            suspicious.isEmpty,
            "这些登记键与源码中的键大小写不一致，疑似拼写错误：\(suspicious)"
        )
    }

    // MARK: 源码扫描

    /// 收集所有 `@AppStorage("literal")` 与 `@AppStorage(Symbolic.key)` 解析后的键名。
    private func scanAppStorageKeys() throws -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: Self.sourceRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var literalKeys = Set<String>()
        var symbolicKeys = Set<String>()
        var symbols = [String: String]()   // 常量名 -> 字面值

        // 单遍扫描：先收集字面量与常量表，最后统一解析符号。
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            literalKeys.formUnion(Self.literalAppStorageKeys(in: text))
            symbolicKeys.formUnion(Self.symbolicAppStorageKeys(in: text))
            for (name, value) in Self.stringConstants(in: text) {
                symbols[name] = value
            }
        }

        var keys = literalKeys
        for symbol in symbolicKeys {
            let lastName = symbol.split(separator: ".").last.map(String.init) ?? symbol
            if let value = symbols[symbol] ?? symbols[lastName] {
                keys.insert(value)
            }
        }
        return keys
    }

    /// `@AppStorage("literal")` 中的直接字面量。
    private static func literalAppStorageKeys(in text: String) -> Set<String> {
        Set(matches(#"@AppStorage\(\s*"([^"]+)"\s*[,)]"#, in: text).compactMap { $0 })
    }

    /// `@AppStorage(Symbol.name)` 中的符号表达式。
    private static func symbolicAppStorageKeys(in text: String) -> Set<String> {
        Set(matches(
            #"@AppStorage\(\s*([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+)\s*[,)]"#,
            in: text
        ).compactMap { $0 })
    }

    /// `static let XXX = "literal"` 形式的常量，用于符号解析。
    private static func stringConstants(in text: String) -> [(String, String)] {
        let pattern = #"static let ([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*String\s*)?=\s*"([^"]+)""#
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges == 3,
                  let name = Range(match.range(at: 1), in: text),
                  let value = Range(match.range(at: 2), in: text) else { return nil }
            return (String(text[name]), String(text[value]))
        }
    }

    private static func matches(_ pattern: String, in text: String) -> [String?] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            guard match.numberOfRanges > 1,
                  let value = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[value])
        }
    }
}
