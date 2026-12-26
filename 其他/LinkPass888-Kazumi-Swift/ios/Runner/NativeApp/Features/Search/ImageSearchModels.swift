import Foundation

struct ImageSearchItem: Sendable {
    let frameCount: Int?
    let error: String?
    let result: [TraceResultItem]?

    static nonisolated func fromJSON(_ json: JSONValue) -> ImageSearchItem {
        ImageSearchItem(
            frameCount: json["frameCount"].intValue,
            error: json["error"].stringValue,
            result: json["result"].arrayValue?.map(TraceResultItem.fromJSON)
        )
    }
}

struct TraceResultItem: Identifiable, Sendable {
    let id: String
    let anilist: AnilistInfo?
    let filename: String?
    let episode: [Double]
    let from: Double?
    let at: Double?
    let to: Double?
    let duration: Double?
    let similarity: Double?
    let video: String?
    let image: String?

    static nonisolated func fromJSON(_ json: JSONValue) -> TraceResultItem {
        let episodes: [Double]
        switch json["episode"] {
        case .array(let values):
            episodes = values.compactMap(\.doubleValue).filter(\.isFinite)
        case .int(let value):
            episodes = [Double(value)]
        case .double(let value):
            episodes = value.isFinite ? [value] : []
        default:
            episodes = []
        }
        let filename = json["filename"].stringValue
        let from = json["from"].doubleValue
        let at = json["at"].doubleValue
        return TraceResultItem(
            id: "\(filename ?? "")#\(from ?? at ?? -1)",
            anilist: json["anilist"].isNull ? nil : AnilistInfo.fromJSON(json["anilist"]),
            filename: filename,
            episode: episodes,
            from: from,
            at: at,
            to: json["to"].doubleValue,
            duration: json["duration"].doubleValue,
            similarity: json["similarity"].doubleValue,
            video: json["video"].stringValue,
            image: json["image"].stringValue
        )
    }

    var displayTitle: String {
        let title = anilist?.title
        for value in [title?.chinese, title?.native, title?.romaji, title?.english, filename] {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return String(localized: "未知番剧")
    }

    var episodeText: String {
        guard !episode.isEmpty else { return String(localized: "集数未知") }
        let numbers = episode.map { value -> String in
            value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
        }
        let numberList = numbers.joined(separator: " / ")
        return String(localized: "第 \(numberList) 集")
    }

    var similarityText: String {
        guard let similarity, similarity.isFinite else { return "未知" }
        return String(format: "%.1f%%", min(max(similarity, 0), 1) * 100)
    }

    var isLowSimilarity: Bool {
        guard let similarity, similarity.isFinite else { return true }
        return similarity < 0.87
    }

    var timeRangeText: String {
        func time(_ value: Double) -> String {
            let seconds = Int(value.rounded(.down))
            return String(format: "%02d:%02d", seconds / 60, seconds % 60)
        }
        let start = from ?? at
        let end = to
        guard let start, start.isFinite, start >= 0 else { return String(localized: "时间未知") }
        guard let end, end.isFinite, end >= start else { return time(start) }
        return "\(time(start)) – \(time(end))"
    }

    var previewURL: URL? {
        guard let video else { return nil }
        return ImageSearchURL.httpURL(from: video)
    }

    var frameURL: URL? {
        guard let image else { return nil }
        return ImageSearchURL.httpURL(from: image)
    }
}

struct AnilistInfo: Sendable {
    let id: Int?
    let idMal: Int?
    let title: AnilistTitleInfo?
    let format: String?
    let genres: [String]?
    let status: String?
    let seasonYear: Int?
    let episodes: Int?
    let coverImage: CoverImageInfo?
    let synonymsChinese: [String]?

    static nonisolated func fromJSON(_ json: JSONValue) -> AnilistInfo {
        AnilistInfo(
            id: json["id"].intValue,
            idMal: json["idMal"].intValue,
            title: json["title"].isNull ? nil : AnilistTitleInfo.fromJSON(json["title"]),
            format: json["format"].stringValue,
            genres: json["genres"].arrayValue?.compactMap(\.stringValue),
            status: json["status"].stringValue,
            seasonYear: json["seasonYear"].intValue,
            episodes: json["episodes"].intValue,
            coverImage: json["coverImage"].isNull ? nil : CoverImageInfo.fromJSON(json["coverImage"]),
            synonymsChinese: json["synonyms_chinese"].arrayValue?.compactMap(\.stringValue)
        )
    }
}

struct AnilistTitleInfo: Sendable {
    let native: String?
    let romaji: String?
    let chinese: String?
    let english: String?

    static nonisolated func fromJSON(_ json: JSONValue) -> AnilistTitleInfo {
        AnilistTitleInfo(
            native: json["native"].stringValue,
            romaji: json["romaji"].stringValue,
            chinese: json["chinese"].stringValue,
            english: json["english"].stringValue
        )
    }
}

struct CoverImageInfo: Sendable {
    let color: String?
    let large: String?
    let medium: String?
    let extraLarge: String?

    static nonisolated func fromJSON(_ json: JSONValue) -> CoverImageInfo {
        CoverImageInfo(
            color: json["color"].stringValue,
            large: json["large"].stringValue,
            medium: json["medium"].stringValue,
            extraLarge: json["extraLarge"].stringValue
        )
    }
}

enum ImageSearchURL {
    static func httpURL(from value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else { return nil }
        return url
    }
}
