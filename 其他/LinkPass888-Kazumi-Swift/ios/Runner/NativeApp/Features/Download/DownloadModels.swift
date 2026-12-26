import Foundation

enum DownloadStatus: String, Codable, Sendable {
    case pending
    case resolving
    case downloading
    case paused
    case completed
    case failed

    var isActive: Bool {
        self == .pending || self == .resolving || self == .downloading
    }

    var isFinished: Bool {
        self == .completed
    }
}

struct DownloadEpisode: Codable, Identifiable, Sendable, Hashable {
    var number: Int
    var title: String
    var pageURL: String
    var mediaURL: String
    var status: DownloadStatus
    var progress: Double
    var totalBytes: Int64
    var downloadedBytes: Int64
    var totalSegments: Int? = nil
    var errorMessage: String?
    var fileName: String?
    var directoryPath: String?
    var updatedAt: Date

    var id: Int { number }

    var displayTitle: String {
        if title.isEmpty || title.hasPrefix("http://") || title.hasPrefix("https://") {
            return String(localized: "第 \(String(describing: number)) 集")
        }
        return title
    }

    var isPlayableOffline: Bool {
        status == .completed && fileName != nil
    }

    init(
        number: Int,
        title: String = "",
        pageURL: String,
        mediaURL: String = "",
        status: DownloadStatus = .pending,
        progress: Double = 0,
        totalBytes: Int64 = 0,
        downloadedBytes: Int64 = 0,
        totalSegments: Int? = nil,
        errorMessage: String? = nil,
        fileName: String? = nil,
        directoryPath: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.number = number
        self.title = title
        self.pageURL = pageURL
        self.mediaURL = mediaURL
        self.status = status
        self.progress = progress
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.totalSegments = totalSegments
        self.errorMessage = errorMessage
        self.fileName = fileName
        self.directoryPath = directoryPath
        self.updatedAt = updatedAt
    }
}

struct DownloadRecord: Codable, Identifiable, Sendable {
    var bangumiID: Int
    var title: String
    var coverURL: String
    var pluginName: String
    var road: Int
    var episodes: [DownloadEpisode]
    var createdAt: Date
    var itemSource: String = ""

    init(
        bangumiID: Int,
        title: String,
        coverURL: String,
        pluginName: String,
        road: Int,
        episodes: [DownloadEpisode],
        createdAt: Date,
        itemSource: String = ""
    ) {
        self.bangumiID = bangumiID
        self.title = title
        self.coverURL = coverURL
        self.pluginName = pluginName
        self.road = road
        self.episodes = episodes
        self.createdAt = createdAt
        self.itemSource = itemSource
    }

    private enum CodingKeys: String, CodingKey {
        case bangumiID, title, coverURL, pluginName, road, episodes, createdAt, itemSource
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bangumiID = try container.decode(Int.self, forKey: .bangumiID)
        title = try container.decode(String.self, forKey: .title)
        coverURL = try container.decode(String.self, forKey: .coverURL)
        pluginName = try container.decode(String.self, forKey: .pluginName)
        road = try container.decode(Int.self, forKey: .road)
        episodes = try container.decode([DownloadEpisode].self, forKey: .episodes)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        itemSource = try container.decodeIfPresent(String.self, forKey: .itemSource) ?? ""
    }

    var id: String { Self.key(bangumiID: bangumiID, pluginName: pluginName, road: road) }

    static func key(bangumiID: Int, pluginName: String, road: Int) -> String {
        "\(bangumiID)|\(pluginName)|\(road)"
    }

    var completedNumbers: [Int] {
        episodes.filter(\.isPlayableOffline).map(\.number).sorted()
    }

    var totalBytes: Int64 {
        episodes.filter { $0.status == .completed && $0.fileName != nil }
            .reduce(0) { $0 + $1.totalBytes }
    }
}
