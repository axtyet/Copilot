import Foundation
import SwiftUI
import UIKit

/// 主题清单（`theme.json`）解析与校验。规则说明见 `docs/离线主题制作指南.md`。
///
/// 校验是严格的：未知键、类型不对、超出范围都报错，并把所有问题一次性列出来，
/// 每条带 JSON 路径。这样用 AI 生成主题时，把报错原样贴回去就能改对。
enum ThemeManifest {
    static let fileName = "theme.json"
    static let supportedSchemaVersion = 2
    /// 清单大小上限：正常主题不到 10 KB。
    static let maxBytes = 256 * 1024

    struct Issue: Equatable, CustomStringConvertible, Sendable {
        let path: String
        let message: String
        var description: String { "\(path)：\(message)" }
    }

    enum LoadError: Error, Equatable, LocalizedError {
        case invalid([Issue])

        var issues: [Issue] {
            switch self {
            case let .invalid(issues): return issues
            }
        }

        var errorDescription: String? {
            issues.map(\.description).joined(separator: "\n")
        }
    }

    /// 校验通过后的主题信息（不含解析出的颜色，列表页用）。
    struct Summary: Equatable, Sendable {
        let id: String
        let name: String
        let author: String?
        let version: String?
        let summary: String?
        let base: AppSkin
    }

    // MARK: - 入口

    static func parse(_ data: Data) throws -> (summary: Summary, theme: AppTheme) {
        var issues: [Issue] = []
        guard data.count <= maxBytes else {
            throw LoadError.invalid([Issue(path: "$", message: "文件超过 \(maxBytes / 1024) KB")])
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw LoadError.invalid([Issue(path: "$", message: "不是合法的 JSON（\(error.localizedDescription)）")])
        }
        guard let root = object as? [String: Any] else {
            throw LoadError.invalid([Issue(path: "$", message: "顶层必须是对象 {…}")])
        }

        let schema: Int
        switch root["schemaVersion"] {
        case let number as NSNumber where !isBool(number) && [1.0, 2.0].contains(number.doubleValue):
            schema = number.intValue
        case let number as NSNumber where !isBool(number) && number.doubleValue > Double(supportedSchemaVersion):
            throw LoadError.invalid([Issue(path: "schemaVersion", message: "请升级 App 后再导入，本机支持 V1 和 V2。")])
        default:
            throw LoadError.invalid([Issue(path: "schemaVersion", message: "必须是数字 1 或 2")])
        }
        var known: Set<String> = ["schemaVersion", "id", "name", "author", "version", "description",
                                  "base", "colors", "layout", "behavior", "tokens"]
        if schema == 2 { known.formUnion(["preset", "presentationDefaults", "components"]) }
        for key in root.keys.sorted() where !known.contains(key) {
            issues.append(Issue(path: key, message: "未知字段（允许的字段：\(known.sorted().joined(separator: ", "))）"))
        }

        let id = requiredString(root, "id", &issues)
        if let id, !isValidID(id) {
            issues.append(Issue(path: "id", message: "只能用小写字母、数字和 . _ -，3–64 个字符，以字母或数字开头，且不能以 builtin. 开头"))
        }
        let name = requiredString(root, "name", &issues)
        if let name, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 40 {
            issues.append(Issue(path: "name", message: "不能为空，最多 40 个字符"))
        }
        let author = optionalString(root, "author", maxLength: 60, &issues)
        let version = optionalString(root, "version", maxLength: 20, &issues)
        let summary = optionalString(root, "description", maxLength: 200, &issues)

        var base = AppSkin.classic
        if let raw = requiredString(root, "base", &issues) {
            if let skin = AppSkin(rawValue: raw) {
                base = skin
            } else {
                issues.append(Issue(path: "base", message: "必须是 \"classic\"（经典香色）或 \"refined\"（新版纸墨）"))
            }
        }

        var preset = AppTheme.builtin(base)
        if schema == 2 {
            if version?.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) == nil {
                issues.append(Issue(path: "version", message: "请填写三段数字版本，如 1.0.0"))
            }
            if let value = root["preset"] {
                guard let id = value as? String,
                      let builtin = AppTheme.builtins.first(where: { $0.id == id && $0.base == base }) else {
                    throw LoadError.invalid(issues + [Issue(path: "preset", message: "请选择与 base 匹配的内置主题 ID")])
                }
                preset = builtin
            }
        }
        let colors = parseColors(root["colors"], &issues)
        var layout = preset.layout
        parseLayout(root["layout"], schema: schema, into: &layout, &issues)
        var behavior = preset.behavior
        parseBehavior(root["behavior"], into: &behavior, &issues)
        var tokens = preset.tokens
        parseTokens(root["tokens"], into: &tokens, &issues)
        var presentation = preset.presentationDefaults
        if schema == 2, let defaults = root["presentationDefaults"] {
            parsePresentation(defaults, into: &presentation, &issues)
        }
        var actionOrder = ThemeDetailAction.templateOrder(for: layout.bookDetail)
        if schema == 2, let components = root["components"] {
            let required = actionOrder.map(\.rawValue)
            if let fields = components as? [String: Any], fields.count == 1,
               let actions = fields["detailActions"] as? [String: Any], actions.count == 1,
               let order = actions["order"] as? [String], order.count == required.count,
               Set(order) == Set(required) {
                actionOrder = order.compactMap(ThemeDetailAction.init(rawValue:))
            } else {
                issues.append(Issue(path: "components.detailActions.order",
                                    message: "仅支持详情操作排序，须各包含一次 " + required.joined(separator: "、")))
            }
        }

        guard issues.isEmpty, let id, let name else { throw LoadError.invalid(issues) }

        let theme = AppTheme(
            id: id, title: name, base: base,
            palette: AppSkinPalette(base: preset.palette,
                                    overrides: AppSkinPalette.expandingInkLinks(colors, base: base)),
            layout: layout, behavior: behavior, tokens: tokens,
            presentationDefaults: presentation,
            requiredFeature: preset.requiredFeature ?? (AppSkinLayout.keyPaths.values.contains {
                !layout[keyPath: $0].isPublic
            } ? .premiumThemes : nil),
            presetID: preset.id, detailActionOrder: actionOrder
        )
        return (Summary(id: id, name: name, author: author, version: version, summary: summary, base: base), theme)
    }

    static func isValidID(_ id: String) -> Bool {
        guard (3...64).contains(id.count), !id.hasPrefix("builtin.") else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard id.allSatisfy(allowed.contains), let first = id.first else { return false }
        return first.isLetter || first.isNumber
    }

    // MARK: - 各段

    private static func parseColors(_ value: Any?, _ issues: inout [Issue]) -> [AppSkinColorRole: AppSkinColorRef] {
        guard let value else { return [:] }
        guard let dict = value as? [String: Any] else {
            issues.append(Issue(path: "colors", message: "必须是对象 {\"角色名\": 颜色}"))
            return [:]
        }
        var result: [AppSkinColorRole: AppSkinColorRef] = [:]
        for key in dict.keys.sorted() {
            let path = "colors.\(key)"
            guard let role = AppSkinColorRole.byName[key] else {
                issues.append(Issue(path: path, message: "未知颜色角色\(suggestion(for: key, in: AppSkinColorRole.byName.keys))"))
                continue
            }
            if let ref = parseColorValue(dict[key], path: path, allowsNone: role == .appTint, &issues) {
                result[role] = ref
            }
        }
        return result
    }

    /// 颜色写法：`"#RRGGBB"` / `"#RRGGBBAA"` / `"#RGB"`，或 `{"light": …, "dark": …}` 分深浅色；
    /// `appTint` 还可以写 `"none"`（不覆盖系统强调色）。
    private static func parseColorValue(_ value: Any?, path: String, allowsNone: Bool,
                                        _ issues: inout [Issue]) -> AppSkinColorRef? {
        if let string = value as? String {
            if allowsNone, string == "none" { return AppSkinColorRef.none }
            guard let rgba = parseHex(string) else {
                issues.append(Issue(path: path, message: "颜色格式错误：\"\(string)\"，应写 #RRGGBB 或 #RRGGBBAA"))
                return nil
            }
            return .ui(rgba.uiColor)
        }
        if let pair = value as? [String: Any] {
            for key in pair.keys.sorted() where key != "light" && key != "dark" {
                issues.append(Issue(path: "\(path).\(key)", message: "未知字段（只允许 light、dark）"))
            }
            guard let lightString = pair["light"] as? String, let darkString = pair["dark"] as? String else {
                issues.append(Issue(path: path, message: "深浅色写法必须同时给出 light 和 dark 两个十六进制颜色"))
                return nil
            }
            let light = parseHex(lightString)
            let dark = parseHex(darkString)
            if light == nil { issues.append(Issue(path: "\(path).light", message: "颜色格式错误：\"\(lightString)\"")) }
            if dark == nil { issues.append(Issue(path: "\(path).dark", message: "颜色格式错误：\"\(darkString)\"")) }
            guard let light, let dark else { return nil }
            let lightColor = light.uiColor
            let darkColor = dark.uiColor
            return .ui(UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor })
        }
        issues.append(Issue(path: path, message: "颜色必须是 \"#RRGGBB\" 字符串或 {\"light\", \"dark\"} 对象"))
        return nil
    }

    struct RGBA: Equatable {
        let red: Double, green: Double, blue: Double, alpha: Double
        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
    }

    /// CSS 顺序：alpha 在最后（注意 Legado 的 `#AARRGGBB` 是 alpha 在前）。
    static func parseHex(_ string: String) -> RGBA? {
        guard string.hasPrefix("#") else { return nil }
        var hex = String(string.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        // 只认十六进制数字：`UInt64(_:radix:)` 会接受开头的 "+"，和 skill 校验脚本不一致。
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit),
              let value = UInt64(hex, radix: 16) else { return nil }
        let hasAlpha = hex.count == 8
        let rgb = hasAlpha ? value >> 8 : value
        return RGBA(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            alpha: hasAlpha ? Double(value & 0xFF) / 255 : 1
        )
    }

    static func variants(for key: String, schema: Int) -> [AppSkinVariant] {
        guard schema == 2 else { return [.classic, .ink] }
        switch key {
        case "bookDetail", "discoverTabs", "shelfCover": return [.classic, .ink, .dengxia, .yelan]
        case "catalog": return [.classic, .ink, .dengxia]
        default: return [.classic, .ink]
        }
    }

    private static func parsePresentation(_ value: Any, into defaults: inout ThemePresentationDefaults,
                                          _ issues: inout [Issue]) {
        guard let dict = value as? [String: Any] else {
            issues.append(Issue(path: "presentationDefaults", message: "必须是对象"))
            return
        }
        for (key, raw) in dict {
            let path = "presentationDefaults.\(key)"
            switch key {
            case "discoverDisplayMode":
                if let mode = DiscoverDisplayMode(rawValue: raw as? String ?? "") {
                    defaults.discoverDisplayMode = mode
                } else { issues.append(Issue(path: path, message: "请选择 list 或 curated")) }
            case "showsBookshelfResumeCard":
                if let flag = raw as? NSNumber, isBool(flag) {
                    defaults.showsBookshelfResumeCard = flag.boolValue
                } else { issues.append(Issue(path: path, message: "必须是 true 或 false")) }
            case "bookshelfSortPlacement":
                if let placement = BookshelfHeaderSortPlacement(rawValue: raw as? String ?? "") {
                    defaults.bookshelfSortPlacement = placement
                } else { issues.append(Issue(path: path, message: "请选择 settingsOnly 或 header")) }
            default: issues.append(Issue(path: path, message: "未知的展示偏好"))
            }
        }
    }

    private static func parseLayout(_ value: Any?, schema: Int, into layout: inout AppSkinLayout, _ issues: inout [Issue]) {
        guard let value else { return }
        guard let dict = value as? [String: Any] else {
            issues.append(Issue(path: "layout", message: "必须是按组件族指定布局的对象，例如 {\"catalog\": \"classic\"}"))
            return
        }
        for key in dict.keys.sorted() {
            let path = "layout.\(key)"
            guard let keyPath = AppSkinLayout.keyPaths[key] else {
                issues.append(Issue(path: path, message: "未知组件族\(suggestion(for: key, in: AppSkinLayout.keyPaths.keys))"))
                continue
            }
            let allowed = variants(for: key, schema: schema)
            guard let raw = dict[key] as? String, let variant = AppSkinVariant(rawValue: raw), allowed.contains(variant) else {
                issues.append(Issue(path: path, message: "可选值为 " + allowed.map(\.rawValue).joined(separator: " / ")))
                continue
            }
            layout[keyPath: keyPath] = variant
        }
    }

    private static func parseBehavior(_ value: Any?, into behavior: inout AppSkinBehavior, _ issues: inout [Issue]) {
        guard let value else { return }
        guard let dict = value as? [String: Any] else {
            issues.append(Issue(path: "behavior", message: "必须是对象 {\"开关名\": true | false}"))
            return
        }
        for key in dict.keys.sorted() {
            let path = "behavior.\(key)"
            guard let keyPath = AppSkinBehavior.keyPaths[key] else {
                issues.append(Issue(path: path, message: "未知行为开关\(suggestion(for: key, in: AppSkinBehavior.keyPaths.keys))"))
                continue
            }
            guard let number = dict[key] as? NSNumber, isBool(number) else {
                issues.append(Issue(path: path, message: "必须是 true 或 false"))
                continue
            }
            behavior[keyPath: keyPath] = number.boolValue
        }
    }

    /// 可覆盖的 token：键 → (取值范围, 写入)。动画曲线不开放。
    private enum TokenSpec {
        case number(ClosedRange<Double>, (inout AppSkinTokens, Double) -> Void)
        case color((inout AppSkinTokens, AppSkinColor) -> Void)
        case fontWeight((inout AppSkinTokens, Font.Weight) -> Void)
        case fontDesign((inout AppSkinTokens, Font.Design) -> Void)
    }

    static var tokenKeys: [String] { tokenSpecs.keys.sorted() }

    /// 给外部工具（主题 skill 的校验脚本）和测试用的 token 描述：类型与取值范围。
    struct TokenDescriptor: Equatable {
        let kind: String
        let minimum: Double?
        let maximum: Double?
    }

    static var tokenDescriptors: [String: TokenDescriptor] {
        tokenSpecs.mapValues { spec in
            switch spec {
            case let .number(range, _): return TokenDescriptor(kind: "number", minimum: range.lowerBound, maximum: range.upperBound)
            case .color: return TokenDescriptor(kind: "color", minimum: nil, maximum: nil)
            case .fontWeight: return TokenDescriptor(kind: "fontWeight", minimum: nil, maximum: nil)
            case .fontDesign: return TokenDescriptor(kind: "fontDesign", minimum: nil, maximum: nil)
            }
        }
    }

    static var fontWeightNames: [String] { fontWeights.keys.sorted() }
    static var fontDesignNames: [String] { fontDesigns.keys.sorted() }

    private static let tokenSpecs: [String: TokenSpec] = [
        "accent": .color { $0.accent = $1 },
        "readerAccent": .color { $0.readerAccent = $1 },
        "buttonOrange": .color { $0.buttonOrange = $1 },
        "drawerBackground": .color { $0.drawerBackground = $1 },
        "drawerRow": .color { $0.drawerRow = $1 },
        "hudBackground": .color { $0.hudBackground = $1 },
        "scrim": .color { $0.scrim = $1 },
        "buttonRadius": .number(0...40) { $0.buttonRadius = CGFloat($1) },
        "hudRadius": .number(0...40) { $0.hudRadius = CGFloat($1) },
        "smallRadius": .number(0...40) { $0.smallRadius = CGFloat($1) },
        "mediumRadius": .number(0...40) { $0.mediumRadius = CGFloat($1) },
        "largeRadius": .number(0...40) { $0.largeRadius = CGFloat($1) },
        "floatingShadowOpacity": .number(0...1) { $0.floatingShadowOpacity = $1 },
        "floatingShadowRadius": .number(0...40) { $0.floatingShadowRadius = CGFloat($1) },
        "floatingShadowX": .number(-40...40) { $0.floatingShadowX = CGFloat($1) },
        "floatingShadowY": .number(-40...40) { $0.floatingShadowY = CGFloat($1) },
        "pressedOpacity": .number(0.2...1) { $0.pressedOpacity = $1 },
        "pressedScale": .number(0.85...1) { $0.pressedScale = CGFloat($1) },
        "topBarTitleSize": .number(14...26) { $0.topBarTitle.size = CGFloat($1) },
        "topBarTitleWeight": .fontWeight { $0.topBarTitle.weight = $1 },
        "topBarTitleDesign": .fontDesign { $0.topBarTitle.design = $1 }
    ]

    private static let fontWeights: [String: Font.Weight] = [
        "regular": .regular, "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy
    ]
    private static let fontDesigns: [String: Font.Design] = [
        "default": .default, "rounded": .rounded, "serif": .serif, "monospaced": .monospaced
    ]

    private static func parseTokens(_ value: Any?, into tokens: inout AppSkinTokens, _ issues: inout [Issue]) {
        guard let value else { return }
        guard let dict = value as? [String: Any] else {
            issues.append(Issue(path: "tokens", message: "必须是对象"))
            return
        }
        for key in dict.keys.sorted() {
            let path = "tokens.\(key)"
            guard let spec = tokenSpecs[key] else {
                issues.append(Issue(path: path, message: "未知 token\(suggestion(for: key, in: tokenSpecs.keys))"))
                continue
            }
            let raw = dict[key]
            switch spec {
            case let .number(range, apply):
                guard let number = raw as? NSNumber, !isBool(number) else {
                    issues.append(Issue(path: path, message: "必须是数字"))
                    continue
                }
                let double = number.doubleValue
                guard range.contains(double) else {
                    issues.append(Issue(path: path, message: "超出范围 \(format(range.lowerBound))…\(format(range.upperBound))"))
                    continue
                }
                apply(&tokens, double)
            case let .color(apply):
                guard let string = raw as? String, let rgba = parseHex(string) else {
                    issues.append(Issue(path: path, message: "必须是 \"#RRGGBB\" 或 \"#RRGGBBAA\"（token 颜色不分深浅色）"))
                    continue
                }
                apply(&tokens, .rgba(rgba.red, rgba.green, rgba.blue, rgba.alpha))
            case let .fontWeight(apply):
                guard let string = raw as? String, let weight = fontWeights[string] else {
                    issues.append(Issue(path: path, message: "必须是 \(fontWeights.keys.sorted().joined(separator: " / "))"))
                    continue
                }
                apply(&tokens, weight)
            case let .fontDesign(apply):
                guard let string = raw as? String, let design = fontDesigns[string] else {
                    issues.append(Issue(path: path, message: "必须是 \(fontDesigns.keys.sorted().joined(separator: " / "))"))
                    continue
                }
                apply(&tokens, design)
            }
        }
    }

    // MARK: - 小工具

    private static func requiredString(_ root: [String: Any], _ key: String, _ issues: inout [Issue]) -> String? {
        guard let value = root[key] else {
            issues.append(Issue(path: key, message: "缺少"))
            return nil
        }
        guard let string = value as? String else {
            issues.append(Issue(path: key, message: "必须是字符串"))
            return nil
        }
        return string
    }

    private static func optionalString(_ root: [String: Any], _ key: String, maxLength: Int,
                                       _ issues: inout [Issue]) -> String? {
        guard let value = root[key] else { return nil }
        guard let string = value as? String else {
            issues.append(Issue(path: key, message: "必须是字符串"))
            return nil
        }
        guard string.count <= maxLength else {
            issues.append(Issue(path: key, message: "最多 \(maxLength) 个字符"))
            return nil
        }
        return string
    }

    /// JSONSerialization 把 true/false 也解析成 NSNumber，要区分开。
    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// 拼写接近的候选，给 AI 改错用。
    private static func suggestion<S: Sequence>(for key: String, in candidates: S) -> String where S.Element == String {
        let lowered = key.lowercased()
        let limit = Swift.max(2, key.count / 3)
        var bestName: String?
        var bestDistance = Int.max
        for candidate in candidates {
            let distance = editDistance(lowered, candidate.lowercased())
            guard distance <= limit else { continue }
            if distance < bestDistance || (distance == bestDistance && candidate < (bestName ?? candidate)) {
                bestName = candidate
                bestDistance = distance
            }
        }
        return bestName.map { "（是不是 \($0)？）" } ?? ""
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let substitution: Int = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                let insertion: Int = current[j - 1] + 1
                let deletion: Int = previous[j] + 1
                current[j] = Swift.min(deletion, insertion, substitution)
            }
            previous = current
        }
        return previous[b.count]
    }
}

// MARK: - 按基础皮肤取内置表

extension AppSkinPalette {
    static func builtin(_ skin: AppSkin) -> AppSkinPalette { skin == .classic ? classic : refined }
}

extension AppSkinLayout {
    static func builtin(_ skin: AppSkin) -> AppSkinLayout { skin == .classic ? .classic : .refined }
}

extension AppSkinBehavior {
    static func builtin(_ skin: AppSkin) -> AppSkinBehavior { skin == .classic ? .classic : .refined }
}

extension AppSkinTokens {
    static func builtin(_ skin: AppSkin) -> AppSkinTokens { skin == .classic ? .classic : .refined }
}
