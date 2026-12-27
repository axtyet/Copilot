import Foundation

// Where a line is, as web/src/region.ts works it out: from the country (and
// city) Linker measured through the line's real exit IP, else guessed from
// the line's name (flags, ISO codes, English or Chinese place names).

/// The app's language for place names: "zh" (Simplified), "zh-TW"
/// (Traditional), "ru" or "en", as the app shows its texts.
enum PlaceLanguage {
    /// Set by Words.useLanguage (screenshot tests).
    static var override: String?

    static var current: String {
        if let override { return override }
        return of(Bundle.main.preferredLocalizations.first ?? "en")
    }

    /// The one of these that a localization (an .lproj name) is.
    static func of(_ localization: String) -> String {
        if localization.hasPrefix("zh-Hant") || localization == "zh-TW" || localization == "zh-HK" { return "zh-TW" }
        if localization.hasPrefix("zh") { return "zh" }
        if localization.hasPrefix("ru") { return "ru" }
        return "en"
    }
}

struct Place {
    /// ISO country code, "" when unknown.
    var code: String
    /// "日本", "Japan", "Japan · Tokyo".
    var place: String
    /// The line's name without flag emoji.
    var label: String
    /// From the line's real exit IP, not guessed from its name.
    var measured: Bool

    /// The country's flag, or a globe when unknown.
    var flag: String { code.isEmpty ? "🌐" : flagEmoji(code) }
}

private struct KnownRegion {
    var code: String
    var zh: String
    var tw: String
    var en: String
    var ru: String
    var keys: String
}

private let known: [KnownRegion] = [
    .init(code: "HK", zh: "香港", tw: "香港", en: "Hong Kong", ru: "Гонконг", keys: #"🇭🇰|\bhk\b|\bhkg\b|hong ?kong|香港|港"#),
    .init(code: "TW", zh: "台湾", tw: "台灣", en: "Taiwan", ru: "Тайвань", keys: #"🇹🇼|\btw\b|\btpe\b|taiwan|hinet|台湾|台灣|台北"#),
    .init(code: "JP", zh: "日本", tw: "日本", en: "Japan", ru: "Япония", keys: #"🇯🇵|\bjp\b|\bnrt\b|\bhnd\b|\bkix\b|japan|tokyo|osaka|日本|东京|東京|大阪"#),
    .init(code: "SG", zh: "新加坡", tw: "新加坡", en: "Singapore", ru: "Сингапур", keys: #"🇸🇬|\bsg\b|singapore|新加坡|狮城"#),
    .init(code: "KR", zh: "韩国", tw: "韓國", en: "Korea", ru: "Южная Корея", keys: #"🇰🇷|\bkr\b|korea|seoul|韩国|首尔"#),
    .init(code: "US", zh: "美国", tw: "美國", en: "United States", ru: "США", keys: #"🇺🇸|\bus\b|\busa\b|united states|america|los angeles|\bla\b|\blax\b|\bsjc\b|\bsea\b|\bnyc\b|san jose|seattle|new york|dallas|chicago|美国|洛杉矶|硅谷|西雅图|圣何塞"#),
    .init(code: "GB", zh: "英国", tw: "英國", en: "United Kingdom", ru: "Великобритания", keys: #"🇬🇧|\buk\b|united kingdom|britain|london|英国|伦敦"#),
    .init(code: "DE", zh: "德国", tw: "德國", en: "Germany", ru: "Германия", keys: #"🇩🇪|\bde\b|germany|frankfurt|berlin|德国|法兰克福"#),
    .init(code: "FR", zh: "法国", tw: "法國", en: "France", ru: "Франция", keys: #"🇫🇷|\bfr\b|france|paris|法国|巴黎"#),
    .init(code: "NL", zh: "荷兰", tw: "荷蘭", en: "Netherlands", ru: "Нидерланды", keys: #"🇳🇱|\bnl\b|netherlands|amsterdam|荷兰"#),
    .init(code: "CA", zh: "加拿大", tw: "加拿大", en: "Canada", ru: "Канада", keys: #"🇨🇦|\bca\b|canada|toronto|vancouver|加拿大"#),
    .init(code: "AU", zh: "澳大利亚", tw: "澳洲", en: "Australia", ru: "Австралия", keys: #"🇦🇺|\bau\b|australia|sydney|澳大利亚|澳洲|悉尼"#),
    .init(code: "IN", zh: "印度", tw: "印度", en: "India", ru: "Индия", keys: #"🇮🇳|\bin\b|india|mumbai|印度"#),
    .init(code: "TR", zh: "土耳其", tw: "土耳其", en: "Turkey", ru: "Турция", keys: #"🇹🇷|\btr\b|turkey|istanbul|土耳其"#),
    .init(code: "RU", zh: "俄罗斯", tw: "俄羅斯", en: "Russia", ru: "Россия", keys: #"🇷🇺|\bru\b|russia|moscow|俄罗斯"#),
]

private extension KnownRegion {
    func name(_ lang: String) -> String {
        switch lang {
        case "zh": return zh
        case "zh-TW": return tw
        case "ru": return ru
        default: return en
        }
    }
}

private let knownPatterns: [(KnownRegion, NSRegularExpression)] = known.compactMap { r in
    (try? NSRegularExpression(pattern: r.keys, options: [.caseInsensitive])).map { (r, $0) }
}

private let cityZh: [String: String] = [
    "Los Angeles": "洛杉矶", "San Jose": "圣何塞", "Fremont": "弗里蒙特", "Santa Clara": "圣克拉拉", "Seattle": "西雅图",
    "San Francisco": "旧金山", "Dallas": "达拉斯", "Chicago": "芝加哥", "New York City": "纽约", "New York": "纽约",
    "Ashburn": "阿什本", "Miami": "迈阿密", "Phoenix": "凤凰城", "Tokyo": "东京", "Osaka": "大阪", "Singapore": "新加坡",
    "Hong Kong": "香港", "Taipei": "台北", "Taichung": "台中", "Seoul": "首尔", "Frankfurt am Main": "法兰克福",
    "Frankfurt": "法兰克福", "London": "伦敦", "Amsterdam": "阿姆斯特丹", "Paris": "巴黎", "Sydney": "悉尼",
    "Toronto": "多伦多", "Vancouver": "温哥华", "Mumbai": "孟买", "Istanbul": "伊斯坦布尔", "Moscow": "莫斯科",
]

private let cityTW: [String: String] = [
    "Los Angeles": "洛杉磯", "San Jose": "聖荷西", "Fremont": "佛利蒙", "Santa Clara": "聖塔克拉拉", "Seattle": "西雅圖",
    "San Francisco": "舊金山", "Dallas": "達拉斯", "Chicago": "芝加哥", "New York City": "紐約", "New York": "紐約",
    "Ashburn": "阿什本", "Miami": "邁阿密", "Phoenix": "鳳凰城", "Tokyo": "東京", "Osaka": "大阪", "Singapore": "新加坡",
    "Hong Kong": "香港", "Taipei": "台北", "Taichung": "台中", "Seoul": "首爾", "Frankfurt am Main": "法蘭克福",
    "Frankfurt": "法蘭克福", "London": "倫敦", "Amsterdam": "阿姆斯特丹", "Paris": "巴黎", "Sydney": "雪梨",
    "Toronto": "多倫多", "Vancouver": "溫哥華", "Mumbai": "孟買", "Istanbul": "伊斯坦堡", "Moscow": "莫斯科",
]

private let cityRu: [String: String] = [
    "Los Angeles": "Лос-Анджелес", "San Jose": "Сан-Хосе", "Fremont": "Фримонт", "Santa Clara": "Санта-Клара", "Seattle": "Сиэтл",
    "San Francisco": "Сан-Франциско", "Dallas": "Даллас", "Chicago": "Чикаго", "New York City": "Нью-Йорк", "New York": "Нью-Йорк",
    "Ashburn": "Ашберн", "Miami": "Майами", "Phoenix": "Финикс", "Tokyo": "Токио", "Osaka": "Осака", "Singapore": "Сингапур",
    "Hong Kong": "Гонконг", "Taipei": "Тайбэй", "Taichung": "Тайчжун", "Seoul": "Сеул", "Frankfurt am Main": "Франкфурт-на-Майне",
    "Frankfurt": "Франкфурт", "London": "Лондон", "Amsterdam": "Амстердам", "Paris": "Париж", "Sydney": "Сидней",
    "Toronto": "Торонто", "Vancouver": "Ванкувер", "Mumbai": "Мумбаи", "Istanbul": "Стамбул", "Moscow": "Москва",
    "Helsinki": "Хельсинки", "Stockholm": "Стокгольм", "Warsaw": "Варшава", "Vienna": "Вена", "Berlin": "Берлин",
    "Saint Petersburg": "Санкт-Петербург", "St Petersburg": "Санкт-Петербург", "Almaty": "Алматы", "Riga": "Рига", "Tallinn": "Таллин",
]

private let cities = ["zh": cityZh, "zh-TW": cityTW, "ru": cityRu]

func flagEmoji(_ code: String) -> String {
    String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
}

/// A country's name in the app's language.
func countryName(_ code: String, lang: String = PlaceLanguage.current) -> String {
    let up = code.uppercased()
    if let r = known.first(where: { $0.code == up }) {
        return r.name(lang)
    }
    let locale = Locale(identifier: ["zh": "zh-Hans", "zh-TW": "zh-Hant-TW", "ru": "ru"][lang] ?? "en")
    return locale.localizedString(forRegionCode: up) ?? up
}

/// Where a line is: measured when Linker checked its exit, else guessed
/// from its name. A name never gives a city.
func placeOf(_ name: String, country: String? = nil, city: String? = nil, lang: String = PlaceLanguage.current) -> Place {
    let stripped = name.unicodeScalars.filter { !(0x1F1E6 ... 0x1F1FF).contains($0.value) }
    let label = String(String.UnicodeScalarView(stripped))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let shown = label.isEmpty ? name : label
    if let country, country.count == 2, country.allSatisfy(\.isLetter) {
        let c = countryName(country, lang: lang)
        let town = city.map { cities[lang]?[$0] ?? $0 } ?? ""
        return Place(code: country.uppercased(), place: !town.isEmpty && town != c ? "\(c) · \(town)" : c, label: shown, measured: true)
    }
    let spaced = name.replacingOccurrences(of: #"[-_|·]"#, with: " ", options: .regularExpression)
    let range = NSRange(spaced.startIndex..., in: spaced)
    if let (r, _) = knownPatterns.first(where: { $0.1.firstMatch(in: spaced, range: range) != nil }) {
        return Place(code: r.code, place: r.name(lang), label: shown, measured: false)
    }
    let elsewhere = ["zh": "其他地区", "zh-TW": "其他地區", "ru": "Другие страны"][lang] ?? "Elsewhere"
    return Place(code: "", place: elsewhere, label: shown, measured: false)
}

/// Latency in three bars: great under 200 ms, ok under 500, slow above.
enum Quality {
    case great, ok, slow, down, unknown

    init(_ d: Delay?) {
        if let e = d?.error, !e.isEmpty { self = .down; return }
        guard let ms = d?.ms else { self = .unknown; return }
        self = ms < 200 ? .great : ms < 500 ? .ok : .slow
    }

    var bars: Int {
        switch self {
        case .great: return 3
        case .ok: return 2
        case .slow: return 1
        default: return 0
        }
    }
}
