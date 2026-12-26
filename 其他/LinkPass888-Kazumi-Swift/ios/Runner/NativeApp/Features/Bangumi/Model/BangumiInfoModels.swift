import Foundation

struct BangumiRelationItem: Identifiable, Hashable, Sendable {
    var id: Int { item.id }
    var relation: String
    var item: BangumiItem

    static func fromJSON(_ json: JSONValue) -> BangumiRelationItem? {
        guard json["id"].intValue != nil else { return nil }
        return BangumiRelationItem(
            relation: json["relation"].stringValue ?? "",
            item: BangumiItem.fromJSON(json)
        )
    }
}

struct BangumiActorItem: Identifiable, Hashable, Sendable {
    var id: Int
    var type: Int
    var name: String
    var images: [String: String]

    var largeImage: String {
        images["large"] ?? images["medium"] ?? images["small"] ?? ""
    }

    static func fromJSON(_ json: JSONValue) -> BangumiActorItem {
        BangumiActorItem(
            id: json["id"].intValue ?? 0,
            type: json["type"].intValue ?? 0,
            name: json["name"].stringValue ?? "",
            images: BangumiInfoModels.parseImages(json["images"])
        )
    }
}

struct BangumiCharacterItem: Identifiable, Hashable, Sendable {
    var id: Int
    var type: Int
    var name: String
    var relation: String
    var images: [String: String]
    var actors: [BangumiActorItem]

    var largeImage: String {
        images["large"] ?? images["medium"] ?? images["small"] ?? ""
    }

    var actorNames: String {
        actors.map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")
    }

    static func fromJSON(_ json: JSONValue) -> BangumiCharacterItem {
        BangumiCharacterItem(
            id: json["id"].intValue ?? 0,
            type: json["type"].intValue ?? 0,
            name: json["name"].stringValue ?? "",
            relation: json["relation"].stringValue ?? "未知",
            images: BangumiInfoModels.parseImages(json["images"]),
            actors: (json["actors"].arrayValue ?? []).map(BangumiActorItem.fromJSON)
        )
    }
}

struct BangumiStaffItem: Identifiable, Hashable, Sendable {
    var id: Int
    var name: String
    var nameCN: String
    var relations: [String]
    var images: [String: String]

    init(
        id: Int,
        name: String,
        nameCN: String,
        relations: [String],
        images: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.nameCN = nameCN
        self.relations = relations
        self.images = images
    }

    var avatarURL: String {
        images["grid"] ?? images["medium"] ?? images["small"] ?? images["large"] ?? ""
    }

    var displayName: String {
        let translated = nameCN.trimmingCharacters(in: .whitespacesAndNewlines)
        return translated.isEmpty ? name : translated
    }

    var primaryRelation: String {
        relations.first ?? ""
    }

    static func merge(_ list: [JSONValue]) -> [BangumiStaffItem] {
        var staffById: [Int: BangumiStaffItem] = [:]
        var relationsById: [Int: [String]] = [:]
        for entry in list {
            let id = entry["id"].intValue ?? 0
            if staffById[id] == nil {
                staffById[id] = BangumiStaffItem(
                    id: id,
                    name: entry["name"].stringValue ?? "",
                    nameCN: entry["nameCN"].stringValue ?? entry["name_cn"].stringValue ?? "",
                    relations: [],
                    images: BangumiInfoModels.parseImages(entry["images"])
                )
            }
            relationsById[id, default: []].append(entry["relation"].stringValue ?? "")
        }
        return relationsById.map { element -> BangumiStaffItem in
            let id = element.key
            let relations = element.value.sorted { priority(of: $0) < priority(of: $1) }
            var item = staffById[id] ?? BangumiStaffItem(id: id, name: "", nameCN: "", relations: [])
            item.relations = relations
            return item
        }
        .sorted { priority(of: $0.primaryRelation) < priority(of: $1.primaryRelation) }
    }

    private static let relationPriority = [
        String(localized: "动画制作"), String(localized: "原作"), String(localized: "总导演"), String(localized: "导演"), String(localized: "系列构成"), String(localized: "脚本"), String(localized: "人物设定"),
        String(localized: "总作画监督"), String(localized: "作画监督"), String(localized: "美术监督"), String(localized: "色彩设计"), String(localized: "音乐"), String(localized: "音响监督"), String(localized: "摄影监督"),
    ]

    private static func priority(of relation: String) -> Int {
        relationPriority.firstIndex(of: relation) ?? relationPriority.count
    }
}

struct BangumiCommentItem: Identifiable, Hashable, Sendable {
    var userID: Int
    var userName: String
    var userAvatar: String
    var rate: Int
    var comment: String
    var updatedAt: Int
    var replies: [BangumiCommentReply] = []

    var id: String { "\(userID)-\(updatedAt)" }

    var isDeleted: Bool { comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func fromJSON(_ json: JSONValue) -> BangumiCommentItem {
        let user = json["user"]
        let avatar = user["avatar"]
        return BangumiCommentItem(
            userID: user["id"].intValue ?? json["creatorID"].intValue ?? 0,
            userName: user["nickname"].stringValue ?? user["username"].stringValue ?? "",
            userAvatar: avatar["large"].stringValue ?? avatar["medium"].stringValue ?? "",
            rate: json["rate"].intValue ?? 0,
            comment: json["comment"].stringValue ?? json["content"].stringValue ?? "",
            updatedAt: json["updatedAt"].intValue ?? json["createdAt"].intValue ?? 0,
            replies: (json["replies"].arrayValue ?? []).map { BangumiCommentReply.fromJSON($0) }
        )
    }
}

struct BangumiCommentReply: Identifiable, Hashable, Sendable {
    var id: Int
    var userName: String
    var content: String
    var userAvatar: String

    var isDeleted: Bool { content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func fromJSON(_ json: JSONValue) -> BangumiCommentReply {
        let user = json["user"]
        let avatar = user["avatar"]
        return BangumiCommentReply(
            id: json["id"].intValue ?? 0,
            userName: user["nickname"].stringValue ?? user["username"].stringValue ?? "",
            content: json["content"].stringValue ?? json["comment"].stringValue ?? "",
            userAvatar: avatar["large"].stringValue ?? avatar["medium"].stringValue ?? ""
        )
    }
}

struct BangumiCommentPage: Hashable, Sendable {
    var items: [BangumiCommentItem]
    var total: Int
}

enum BangumiInfoModels {
    static func parseImages(_ json: JSONValue) -> [String: String] {
        guard let object = json.objectValue else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in object {
            result[key] = value.stringValue ?? ""
        }
        return result
    }
}