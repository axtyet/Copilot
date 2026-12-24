import Foundation

struct ShelfLayoutEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var configuration: BookshelfRowCustomizationConfiguration

    init(id: UUID = UUID(), name: String, configuration: BookshelfRowCustomizationConfiguration) {
        self.id = id
        self.name = name
        self.configuration = configuration
    }

    enum CodingKeys: String, CodingKey {
        case id, name, configuration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        configuration = (try? container.decode(BookshelfRowCustomizationConfiguration.self, forKey: .configuration))
            ?? BookshelfRowCustomizationConfiguration()
    }
}

/// 当前生效的样式和用户另存的个人样式放在同一份 JSON 里，备份时一起迁移。
struct ShelfLayoutLibrary: Codable, Equatable, Sendable {
    /// v3：阅读进度字重从旧默认「半粗」统一改为「常规」；
    /// v4：书封自定义接入，新增可选字段 align / maxLines / booksPerRow，并为阅读进度增加「读到」前缀能力
    /// （旧记录里阅读进度的 showsPrefix 默认是 true，v4 之前统一迁移为 false，避免列表文案意外变化）。
    static let currentVersion = 4
    static let supportedStructuredVersions = 2...currentVersion
    /// 阅读进度改为常规字重的起始版本，更早的记录在解码时迁移。
    private static let regularProgressWeightVersion = 3
    /// 阅读进度支持「读到」前缀的起始版本；更早的记录关闭该前缀。
    private static let percentagePrefixVersion = 4
    static let maxSavedCount = 20
    static let nameLimit = 30

    var version: Int
    var current: BookshelfRowCustomizationConfiguration
    var saved: [ShelfLayoutEntry]

    init() {
        self.init(mode: .list)
    }

    init(mode: ShelfCustomizationMode) {
        version = Self.currentVersion
        current = BookshelfRowCustomizationConfiguration(mode: mode)
        saved = []
    }

    init(current: BookshelfRowCustomizationConfiguration, saved: [ShelfLayoutEntry] = []) {
        version = Self.currentVersion
        self.current = current
        self.saved = saved
        normalize()
    }

    enum CodingKeys: String, CodingKey {
        case version, current, saved
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 带 current 但缺 version 的旧记录按 v2 结构处理，一并参与迁移。
        let decodedVersion = (try? container.decode(Int.self, forKey: .version))
            ?? Self.supportedStructuredVersions.lowerBound
        version = decodedVersion
        current = (try? container.decode(BookshelfRowCustomizationConfiguration.self, forKey: .current))
            ?? BookshelfRowCustomizationConfiguration()
        let wrapped = (try? container.decode([LossyEntry].self, forKey: .saved)) ?? []
        saved = wrapped.compactMap(\.value)
        if decodedVersion < Self.regularProgressWeightVersion {
            Self.applyRegularProgressWeight(to: &current)
            for index in saved.indices {
                Self.applyRegularProgressWeight(to: &saved[index].configuration)
            }
        }
        if decodedVersion < Self.percentagePrefixVersion {
            Self.applyPercentagePrefixOff(to: &current)
            for index in saved.indices {
                Self.applyPercentagePrefixOff(to: &saved[index].configuration)
            }
        }
        normalize()
    }

    /// 迁移只改阅读进度的字重，保留字号、字体、颜色、斜体和小数位等其余样式。
    static func applyRegularProgressWeight(to configuration: inout BookshelfRowCustomizationConfiguration) {
        var style = configuration.style(for: .percentage)
        guard style.isBold || style.weightDelta != 0 else { return }
        style.isBold = false
        style.weightDelta = 0
        configuration.setStyle(style, for: .percentage)
    }

    /// v4 之前阅读进度没有可见前缀；旧默认 showsPrefix 为 true，迁移时关闭，避免升级后列表出现「读到」。
    static func applyPercentagePrefixOff(to configuration: inout BookshelfRowCustomizationConfiguration) {
        var style = configuration.style(for: .percentage)
        guard style.showsPrefix else { return }
        style.showsPrefix = false
        configuration.setStyle(style, for: .percentage)
    }

    private struct LossyEntry: Decodable {
        let value: ShelfLayoutEntry?

        init(from decoder: Decoder) throws {
            value = try? ShelfLayoutEntry(from: decoder)
        }
    }

    mutating func normalize() {
        version = Self.currentVersion
        current.normalize()
        saved = saved.map { entry in
            var next = entry
            next.configuration.normalize()
            next.name = Self.cleanedName(next.name)
            return next
        }
        if saved.count > Self.maxSavedCount { saved = Array(saved.prefix(Self.maxSavedCount)) }
    }

    /// 按是否包含新版的 `current` 分支选择解码或旧版迁移，避免旧 JSON 被当作默认新版吞掉。
    static func decode(from data: Data) -> ShelfLayoutLibrary? {
        guard let header = try? JSONDecoder().decode(FormatHeader.self, from: data) else { return nil }
        if header.hasCurrent, let library = try? JSONDecoder().decode(ShelfLayoutLibrary.self, from: data) {
            return library
        }
        return ShelfLegacyLayoutMigrator.migrate(data)
    }

    private struct FormatHeader: Decodable {
        let hasCurrent: Bool
        let version: Int?

        enum CodingKeys: String, CodingKey {
            case version, current
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try? container.decode(Int.self, forKey: .version)
            hasCurrent = container.contains(.current)
        }
    }

    static func cleanedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "自定义") : String(trimmed.prefix(nameLimit))
    }

    /// 未填写名称时优先使用「自定义」，已有同名样式时自动追加序号，避免无谓的覆盖确认。
    static func unnamedStyleName(existing: [ShelfLayoutEntry]) -> String {
        let base = String(localized: "自定义")
        let names = Set(existing.map(\.name))
        guard names.contains(base) else { return base }
        var suffix = 2
        while names.contains("\(base) \(suffix)") { suffix += 1 }
        return String("\(base) \(suffix)".prefix(nameLimit))
    }
}

/// 兼容旧版「3 列 × 4 行槽位 + 四向吸附」配置：按原行列顺序折叠成行，保留启用字段和字体样式。
enum ShelfLegacyLayoutMigrator {
    private struct Slot: Decodable {
        var column: Int?
        var row: Int?
    }

    private struct Style: Decodable {
        var fontSize: Double?
        var fontName: String?
        var isBold: Bool?
        var weightDelta: Int?
        var isItalic: Bool?
    }

    private struct Field: Decodable {
        var field: String
        var isEnabled: Bool?
        var slot: Slot?
        var style: Style?
        var percentageFractionDigits: Int?
    }

    private struct WrappedField: Decodable {
        let value: Field?

        init(from decoder: Decoder) throws {
            value = try? Field(from: decoder)
        }
    }

    private struct Legacy: Decodable {
        var separator: String?
        var fields: [WrappedField]?

        enum CodingKeys: String, CodingKey {
            case separator, fields
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.fields) || container.contains(.separator) else {
                throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                        debugDescription: "Not a legacy shelf layout"))
            }
            separator = try? container.decode(String.self, forKey: .separator)
            fields = try? container.decode([WrappedField].self, forKey: .fields)
        }
    }

    static func migrate(_ data: Data) -> ShelfLayoutLibrary? {
        guard let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { return nil }
        var configuration = BookshelfRowCustomizationConfiguration()
        configuration.lines = []
        var grouped: [Int: [(column: Int, field: ShelfCustomField)]] = [:]
        if let separator = legacy.separator.flatMap(ShelfFieldSeparator.init(rawValue:)) {
            configuration.separator = separator
        }
        for wrapped in legacy.fields ?? [] {
            guard let field = wrapped.value, let kind = ShelfCustomField(rawValue: field.field),
                  field.isEnabled ?? true else { continue }
            let row = min(max(field.slot?.row ?? 0, 0), 3)
            let column = min(max(field.slot?.column ?? 0, 0), 2)
            grouped[row, default: []].append((column, kind))
            var style = configuration.style(for: kind)
            if let old = field.style {
                if let size = old.fontSize, size.isFinite {
                    style.fontSize = Int(min(max(size, Double(ShelfFieldStyle.fontSizeRange.lowerBound)),
                                             Double(ShelfFieldStyle.fontSizeRange.upperBound)).rounded())
                }
                if let name = old.fontName { style.fontName = name }
                if let bold = old.isBold { style.isBold = bold }
                if let weight = old.weightDelta { style.weightDelta = weight }
                if let italic = old.isItalic { style.isItalic = italic }
            }
            if kind == .percentage, let digits = field.percentageFractionDigits {
                style.percentageFractionDigits = min(max(digits, 0), 2)
            }
            configuration.setStyle(style, for: kind)
        }
        for row in grouped.keys.sorted() {
            let entries = grouped[row, default: []].sorted { $0.column < $1.column }.map(\.field)
            guard !entries.isEmpty else { continue }
            let trailing: ShelfCustomField? = entries.count > 1 ? entries.last : nil
            configuration.lines.append(ShelfLine(entries, trailing: trailing))
        }
        ShelfLayoutLibrary.applyRegularProgressWeight(to: &configuration)
        ShelfLayoutLibrary.applyPercentagePrefixOff(to: &configuration)
        configuration.normalize()
        return ShelfLayoutLibrary(current: configuration)
    }
}

/// 配置导入专用严格校验，与本地容错读取 `ShelfLayoutLibrary.decode` 分开。
/// 本地读取允许旧数据或缺字段回退默认值；配置导入必须先在这里拒绝损坏记录，避免默认值把损坏字段掩盖后覆盖原样式。
enum ShelfLayoutImportValidator {
    private struct Header: Decodable {
        let hasCurrent: Bool
        let hasLegacyFields: Bool

        enum CodingKeys: String, CodingKey {
            case current, fields
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hasCurrent = container.contains(.current)
            hasLegacyFields = container.contains(.fields)
        }
    }

    private struct StrictV2Library: Decodable {
        let version: Int
        let current: StrictConfiguration
        let saved: [StrictEntry]
    }

    private struct StrictEntry: Decodable {
        let id: UUID
        let name: String
        let configuration: StrictConfiguration
    }

    private struct StrictConfiguration: Decodable {
        let lines: [StrictLine]
        let separator: String
        let lineSpacing: Int
        let styles: [StrictStyle]
        let booksPerRow: Int?
    }

    private struct StrictLine: Decodable {
        let fields: [String]
        let trailing: String?
    }

    private struct StrictStyle: Decodable {
        let fontSize: Int
        let fontName: String
        let isBold: Bool
        let weightDelta: Int
        let isItalic: Bool
        let color: String
        let customColorHex: String
        let showsPrefix: Bool
        let percentageFractionDigits: Int
        let align: String?
        let maxLines: Int?
    }

    private struct StrictLegacy: Decodable {
        let version: Int
        let separator: String
        let fields: [StrictLegacyField]
    }

    private struct StrictLegacyField: Decodable {
        let field: String
        let isEnabled: Bool?
        let slot: StrictLegacySlot?
        let anchor: String?
        let offsetX: Int?
        let offsetY: Int?
        let style: StrictLegacyStyle?
        let percentageFractionDigits: Int?
    }

    private struct StrictLegacySlot: Decodable {
        let column: Int
        let row: Int
    }

    private struct StrictLegacyStyle: Decodable {
        let fontSize: Double?
        let fontName: String?
        let isBold: Bool?
        let weightDelta: Int?
        let isItalic: Bool?
    }

    static func validate(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let header = try? JSONDecoder().decode(Header.self, from: data) else { return false }
        if header.hasCurrent {
            guard let library = try? JSONDecoder().decode(StrictV2Library.self, from: data),
                  validate(library) else { return false }
            return ShelfLayoutLibrary.decode(from: data) != nil
        }
        if header.hasLegacyFields {
            guard let legacy = try? JSONDecoder().decode(StrictLegacy.self, from: data),
                  validate(legacy) else { return false }
            return ShelfLegacyLayoutMigrator.migrate(data) != nil
        }
        return false
    }

    private static func validate(_ library: StrictV2Library) -> Bool {
        guard ShelfLayoutLibrary.supportedStructuredVersions.contains(library.version),
              validate(library.current),
              library.saved.count <= ShelfLayoutLibrary.maxSavedCount else { return false }
        var ids = Set<UUID>()
        for entry in library.saved {
            let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ids.insert(entry.id).inserted,
                  !trimmedName.isEmpty,
                  trimmedName.count <= ShelfLayoutLibrary.nameLimit,
                  validate(entry.configuration) else { return false }
        }
        return true
    }

    private static func validate(_ configuration: StrictConfiguration) -> Bool {
        let booksPerRowOK = configuration.booksPerRow.map {
            BookshelfRowCustomizationConfiguration.booksPerRowRange.contains($0)
        } ?? true
        guard ShelfFieldSeparator(rawValue: configuration.separator) != nil,
              BookshelfRowCustomizationConfiguration.spacingRange.contains(configuration.lineSpacing),
              configuration.styles.count == ShelfCustomField.allCases.count,
              booksPerRowOK,
              !configuration.lines.isEmpty,
              configuration.lines.count <= ShelfCustomField.allCases.count else { return false }
        var seenFields = Set<ShelfCustomField>()
        for line in configuration.lines {
            guard !line.fields.isEmpty, line.fields.count <= ShelfCustomField.allCases.count else { return false }
            var lineNames = Set<String>()
            for name in line.fields {
                guard lineNames.insert(name).inserted,
                      let field = ShelfCustomField(rawValue: name),
                      seenFields.insert(field).inserted else { return false }
            }
            if let trailing = line.trailing {
                guard ShelfCustomField(rawValue: trailing) != nil,
                      line.fields.last == trailing else { return false }
            }
        }
        return configuration.styles.allSatisfy(validate)
    }

    private static func validate(_ style: StrictStyle) -> Bool {
        ShelfFieldStyle.fontSizeRange.contains(style.fontSize)
            && ShelfFieldStyle.weightDeltaRange.contains(style.weightDelta)
            && (0...2).contains(style.percentageFractionDigits)
            && ShelfFieldColor(rawValue: style.color) != nil
            && ShelfHexColor.normalized(style.customColorHex) != nil
            && (style.align.map { ShelfFieldAlignment(rawValue: $0) != nil } ?? true)
            && (style.maxLines.map { ShelfFieldStyle.maxLinesRange.contains($0) } ?? true)
    }

    private static func validate(_ legacy: StrictLegacy) -> Bool {
        guard legacy.version == 1,
              ShelfFieldSeparator(rawValue: legacy.separator) != nil,
              !legacy.fields.isEmpty,
              legacy.fields.count <= ShelfCustomField.allCases.count else { return false }
        let anchors: Set<String> = ["top", "bottom", "leading", "trailing"]
        var seenFields = Set<ShelfCustomField>()
        var hasEnabledField = false
        for entry in legacy.fields {
            guard let field = ShelfCustomField(rawValue: entry.field),
                  seenFields.insert(field).inserted else { return false }
            if entry.isEnabled != false { hasEnabledField = true }
            if let slot = entry.slot,
               !(0...2).contains(slot.column) || !(0...3).contains(slot.row) {
                return false
            }
            if let anchor = entry.anchor, !anchors.contains(anchor) { return false }
            if let offsetX = entry.offsetX, !(-20...20).contains(offsetX) { return false }
            if let offsetY = entry.offsetY, !(-20...20).contains(offsetY) { return false }
            if let digits = entry.percentageFractionDigits, !(1...2).contains(digits) { return false }
            if let style = entry.style {
                if let size = style.fontSize, !size.isFinite || !(10...36).contains(size) { return false }
                if let weight = style.weightDelta, !(-3...3).contains(weight) { return false }
            }
        }
        return hasEnabledField
    }
}
