import Foundation

struct PopularPoster: Identifiable, Codable, Hashable, Sendable {
    var id: Int
    var name: String
    var nameCn: String
    var imageURL: String
    var summary: String
    var airDate: String
    var rating: Double
    var totalEpisodes: Int

    var displayName: String {
        let translated = nameCn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !translated.isEmpty { return translated }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var metaLine: String? {
        var parts: [String] = []
        let year = String(airDate.prefix(4))
        if year.count == 4, year.allSatisfy(\.isNumber) { parts.append(year) }
        if totalEpisodes > 0 {
            parts.append(String(localized: "\(String(describing: totalEpisodes)) 集"))
        }
        if rating > 0 { parts.append(String(format: "%.1f", rating)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    init(
        id: Int,
        name: String,
        nameCn: String = "",
        imageURL: String = "",
        summary: String = "",
        airDate: String = "",
        rating: Double = 0,
        totalEpisodes: Int = 0
    ) {
        self.id = id
        self.name = name
        self.nameCn = nameCn
        self.imageURL = imageURL
        self.summary = summary
        self.airDate = airDate
        self.rating = rating
        self.totalEpisodes = totalEpisodes
    }

    init(_ item: BangumiItem) {
        let info = item.info
        self.init(
            id: item.id,
            name: item.name,
            nameCn: item.nameCn,
            imageURL: item.largeImage,
            summary: item.summary,
            airDate: item.airDate.isEmpty ? Self.airDateFromInfo(info) : item.airDate,
            rating: item.ratingScore,
            totalEpisodes: max(item.eps, 0)
        )
    }

    private static let episodesRegex = try? NSRegularExpression(pattern: #"(\d{1,3})话"#)
    private static let fullDateRegex = try? NSRegularExpression(pattern: #"\d{4}年\d{1,2}月\d{1,2}日"#)
    private static let yearMonthRegex = try? NSRegularExpression(pattern: #"\d{4}年\d{1,2}月"#)
    private static let yearOnlyRegex = try? NSRegularExpression(pattern: #"(\d{4})年"#)

    private static func firstMatchRange(_ regex: NSRegularExpression?, in text: String) -> Range<String.Index>? {
        guard let regex,
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return Range(match.range, in: text)
    }

    private static func episodesFromInfo(_ info: String) -> Int {
        guard let range = firstMatchRange(episodesRegex, in: info) else { return 0 }
        let digits = info[range].dropLast()
        return Int(digits) ?? 0
    }

    private static func airDateFromInfo(_ info: String) -> String {
        if let range = firstMatchRange(fullDateRegex, in: info) {
            let parts = info[range].split { !$0.isNumber }
            if parts.count >= 3,
               let year = Int(parts[0]),
               let month = Int(parts[1]),
               let day = Int(parts[2]),
               (1...12).contains(month),
               (1...31).contains(day) {
                return String(format: "%04d-%02d-%02d", year, month, day)
            }
        }
        if let range = firstMatchRange(yearMonthRegex, in: info) {
            let parts = info[range].split { !$0.isNumber }
            if parts.count >= 2,
               let year = Int(parts[0]),
               let month = Int(parts[1]),
               (1...12).contains(month) {
                return String(format: "%04d-%02d-01", year, month)
            }
        }
        guard let range = firstMatchRange(yearOnlyRegex, in: info) else { return "" }
        return String(info[range].dropLast())
    }
}
