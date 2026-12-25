import Foundation

public struct UserHomeSectionCard: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var url: String
    public var users: [UserBrief]
    public var links: [HomeIconLink]
    public var feeds: [FeedItem]

    public init(
        id: String,
        title: String,
        url: String = "",
        users: [UserBrief] = [],
        links: [HomeIconLink] = [],
        feeds: [FeedItem] = []
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.users = users
        self.links = links
        self.feeds = feeds
    }
}

public struct UserProfile: Identifiable, Hashable, Sendable {
    public let id: String
    public var username: String
    public var avatar: String
    public var cover: String
    public var bio: String
    public var level: Int
    public var experience: Int
    public var nextLevelExperience: Int
    public var followNum: Int
    public var fansNum: Int
    public var feedNum: Int
    public var likeNum: Int
    public var verifyLabel: String
    public var verifyTitle: String
    public var location: String
    public var isFollowed: Bool
    public var gender: Int
    public var astro: String
    public var ipLocation: String
    public var productOwnerCount: Int
    public var isWishListOpen: Bool
    public var registerDate: Date?
    public var loginTime: Date?
    public var deviceTitle: String
    public var albumNum: Int
    public var apkDevNum: Int
    public var apkFollowNum: Int
    public var discoveryNum: Int
    public var goodsCount: Int
    public var goodsStoreStatus: Int
    public var cloudTabTitles: [String]
    public var homeTabCards: [UserHomeSectionCard]

    public static func == (lhs: UserProfile, rhs: UserProfile) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var genderText: String {
        if gender == 1 { return "男" }
        if gender == 0 && !astro.isEmpty { return "女" }
        if gender == 2 { return "女" }
        return ""
    }

    public var regDaysText: String {
        guard let registerDate else { return "" }
        let days = max(1, Int(Date().timeIntervalSince(registerDate) / 86_400))
        if days >= 365 {
            let years = Double(days) / 365.0
            return String(format: "注册 %.1f 年", years)
        }
        return "注册 \(days) 天"
    }

    public var isRecentlyOnline: Bool {
        guard let loginTime else { return false }
        return Date().timeIntervalSince(loginTime) <= 15 * 60
    }

    public init(json: JSON) {
        id = json.uid.exists ? json.uid.identifier : json.entityId.identifier
        username = json.username.string
        avatar = coolapkNormalizedURL(json.userAvatar.string.isEmpty ? json.userBigAvatar.string : json.userAvatar.string)
        cover = coolapkNormalizedURL(json.cover.string)
        bio = json.bio.string.isEmpty ? json.signature.string : json.bio.string
        level = json.level.int
        experience = json.experience.int
        nextLevelExperience = max(1, json.next_level_experience.int)
        followNum = json.follow_num.int > 0 ? json.follow_num.int : json.follow.int
        fansNum = json.fans_num.int > 0 ? json.fans_num.int : json.fans.int
        feedNum = json.feed_num.int > 0 ? json.feed_num.int : json.feed.int
        likeNum = json.be_like_num.int > 0 ? json.be_like_num.int : json.likenum.int
        verifyLabel = json.verify_label.string
        verifyTitle = json.verify_title.string
        let province = json.province.string
        let city = json.city.string
        let combinedCity = [province, city].filter { !$0.isEmpty }.joined(separator: " ")
        location = json.location.string.isEmpty ? combinedCity : json.location.string
        let followFlag = json.isFollowed.exists
            ? json.isFollowed
            : (json.is_follow.exists ? json.is_follow : (json.isFollow.exists ? json.isFollow : json.userAction.follow))
        isFollowed = followFlag.bool || followFlag.int > 0
        gender = json.gender.exists ? json.gender.int : -1
        astro = json.astro.string
        ipLocation = json.ip_location.string
        productOwnerCount = json.product_owner_count.int
        isWishListOpen = json.is_open_product_wish_list.int > 0 || json.is_open_product_wish_list.bool
        registerDate = json.regdate.date
        loginTime = json.logintime.date
        deviceTitle = json.device_title.string.isEmpty ? json.user_device.string : json.device_title.string
        albumNum = json.album_num.int > 0 ? json.album_num.int : json.albumNum.int
        apkDevNum = json.apk_dev_num.int > 0 ? json.apk_dev_num.int : json.apkDevNum.int
        apkFollowNum = json.apk_follow_num.int > 0 ? json.apk_follow_num.int : json.apkFollowNum.int
        discoveryNum = json.discovery_num.int > 0 ? json.discovery_num.int : json.discoveryNum.int
        goodsCount = json.goods_count.int > 0 ? json.goods_count.int : json.goodsCount.int
        goodsStoreStatus = json.goods_store_status.int > 0 ? json.goods_store_status.int : json.goodsStoreStatus.int
        let rawTabList = !json.tabList.array.isEmpty ? json.tabList.array : json.tabs.array
        cloudTabTitles = rawTabList.compactMap { t in
            let s = !t.string.isEmpty ? t.string : (t.title.string.isEmpty ? t.name.string : t.title.string)
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var parsedCards: [UserHomeSectionCard] = []
        var topLevelHotFeeds: [FeedItem] = []
        for (idx, cardJSON) in json.homeTabCardRows.array.enumerated() {
            let tpl = cardJSON.entityTemplate.string
            if tpl == "configCard" || tpl == "fabCard" || tpl == "sponsorCard" { continue }
            let cardTitle = cardJSON.title.string
            let cardURL = cardJSON.url.string
            let rawEntities = !cardJSON.entities.array.isEmpty
                ? cardJSON.entities.array
                : (!cardJSON.items.array.isEmpty ? cardJSON.items.array : cardJSON.list.array)
            if rawEntities.isEmpty {
                let cType = cardJSON.entityType.string.lowercased()
                if cType == "feed" || !cardJSON.message.string.isEmpty {
                    let f = FeedItem(json: cardJSON)
                    if !f.id.isEmpty {
                        topLevelHotFeeds.append(f)
                    }
                }
                continue
            }
            let entities = rawEntities
            var cardUsers: [UserBrief] = []
            var cardLinks: [HomeIconLink] = []
            var cardFeeds: [FeedItem] = []

            for (eIdx, ent) in entities.enumerated() {
                let eType = ent.entityType.string.lowercased()
                if eType == "user" || ent.url.string.hasPrefix("/u/") {
                    let u = UserBrief(json: ent)
                    if !u.id.isEmpty && !u.username.isEmpty {
                        cardUsers.append(u)
                    }
                } else if eType == "feed" || !ent.message.string.isEmpty {
                    let f = FeedItem(json: ent)
                    if !f.id.isEmpty {
                        cardFeeds.append(f)
                    }
                } else {
                    let title = ent.title.string.isEmpty ? ent.username.string : ent.title.string
                    let image = !ent.logo.string.isEmpty ? ent.logo.string : (!ent.pic.string.isEmpty ? ent.pic.string : ent.userAvatar.string)
                    let url = ent.url.string
                    if !title.isEmpty {
                        cardLinks.append(HomeIconLink(
                            id: "uhcard-\(idx)-\(eIdx)-\(ent.entityId.identifier)-\(title)",
                            title: title,
                            image: coolapkNormalizedURL(image),
                            url: url,
                            subtitle: ent.sub_title.string.isEmpty ? ent.description.string : ent.sub_title.string
                        ))
                    }
                }
            }
            if !cardUsers.isEmpty || !cardLinks.isEmpty || !cardFeeds.isEmpty {
                parsedCards.append(UserHomeSectionCard(
                    id: "uhsec-\(idx)-\(cardTitle)",
                    title: cardTitle.isEmpty ? "精选内容" : cardTitle,
                    url: cardURL,
                    users: cardUsers,
                    links: cardLinks,
                    feeds: cardFeeds
                ))
            }
        }
        if !topLevelHotFeeds.isEmpty {
            parsedCards.append(UserHomeSectionCard(
                id: "uhsec-hot-feeds",
                title: "热门动态",
                url: "",
                users: [],
                links: [],
                feeds: topLevelHotFeeds
            ))
        }
        homeTabCards = parsedCards
    }
}

public struct UserBrief: Identifiable, Hashable, Sendable {
    public let id: String
    public var username: String
    public var avatar: String
    public var level: Int
    public var isFollowed: Bool
    public var bio: String
    public var verifyLabel: String
    public var fansNum: Int
    public var feedNum: Int

    public init(
        id: String,
        username: String,
        avatar: String = "",
        level: Int = 0,
        isFollowed: Bool = false,
        bio: String = "",
        verifyLabel: String = "",
        fansNum: Int = 0,
        feedNum: Int = 0
    ) {
        self.id = id
        self.username = username
        self.avatar = avatar
        self.level = level
        self.isFollowed = isFollowed
        self.bio = bio
        self.verifyLabel = verifyLabel
        self.fansNum = fansNum
        self.feedNum = feedNum
    }

    public init(json: JSON) {
        id = json.uid.exists ? json.uid.identifier : json.entityId.identifier
        username = json.username.string
        avatar = coolapkNormalizedURL(json.userAvatar.string.isEmpty ? json.avatar.string : json.userAvatar.string)
        level = json.level.int
        let followFlag = json.isFollowed.exists
            ? json.isFollowed
            : (json.is_follow.exists ? json.is_follow : (json.isFollow.exists ? json.isFollow : json.userAction.follow))
        isFollowed = followFlag.bool || followFlag.int > 0
        bio = json.bio.string
        verifyLabel = json.verify_label.string
        fansNum = json.fans_num.int > 0 ? json.fans_num.int : json.fans.int
        feedNum = json.feed_num.int > 0 ? json.feed_num.int : json.feed.int
    }
}

public struct HomeBanner: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var image: String
    public var url: String

    public init(id: String, title: String, subtitle: String, image: String, url: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.image = image
        self.url = url
    }
}

public struct HomeIconLink: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var image: String
    public var url: String
    public var subtitle: String
    public var hotText: String
    public var rank: Int

    public init(
        id: String,
        title: String,
        image: String,
        url: String,
        subtitle: String = "",
        hotText: String = "",
        rank: Int = 0
    ) {
        self.id = id
        self.title = title
        self.image = image
        self.url = url
        self.subtitle = subtitle
        self.hotText = hotText
        self.rank = rank
    }
}

public struct HomeSection: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var url: String
    public var style: String

    public init(id: String, title: String, subtitle: String, url: String, style: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.style = style
    }
}

public struct AppItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var logo: String
    public var score: String
    public var size: String
    public var version: String
    public var developer: String
    public var category: String
    public var downloadCount: String
    public var description: String
    public var commentCount: Int
    public var followCount: String
    public var followNum: Int
    public var isFollowed: Bool
    public var packageName: String
    public var url: String
    public var updateFlag: String
    public var screenshots: [String]
    public var changelog: String
    public var allowRating: Bool

    public init(json: JSON) {
        id = [
            json.targetId.identifier,
            json.id.identifier,
            json.entityId.identifier,
            json.aid.identifier,
            json.target_id.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        title = json.title.string.isEmpty ? json.shorttitle.string : json.title.string
        subtitle = json.shorttitle.string.isEmpty ? json.subtitle.string : json.shorttitle.string
        logo = coolapkNormalizedURL(json.logo.string)
        score = json.score.string
        size = json.apksize.string
        version = json.apkversionname.string.isEmpty ? json.version.string : json.apkversionname.string
        developer = json.developername.string
        category = json.catName.string
        downloadCount = json.downCount.string.isEmpty ? json.downnum.string : json.downCount.string
        description = json.description.string.isEmpty ? json.introduce.string : json.description.string
        commentCount = json.commentnum.int
        followCount = json.followCount.string.isEmpty ? json.follownum.string : json.followCount.string
        followNum = [
            json.follownum.int,
            json.follow_num.int,
            json.followNum.int,
            Int(json.followCount.string) ?? 0
        ].first { $0 > 0 } ?? 0
        isFollowed = parseEntityFollowedState(json)
        packageName = json.packageName.string.isEmpty ? json.apkname.string : json.packageName.string
        url = json.url.string
        updateFlag = json.updateFlag.string
        changelog = json.changelog.string
        screenshots = json.screenshots.string
            .split(separator: ",")
            .map { coolapkNormalizedURL(String($0)) }
            .filter { !$0.isEmpty }
        if json.allow_rating.exists || json.allowRating.exists {
            allowRating = json.allow_rating.bool || json.allow_rating.int > 0 || json.allowRating.bool || json.allowRating.int > 0
        } else {
            allowRating = true
        }
    }
}

public struct BrowseItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var logo: String
    public var url: String
    public var kindTitle: String
    public var dateline: Date?

    public init(json: JSON) {
        let rawID = [json.id.identifier, json.entityId.identifier, json.product_id.identifier, json.productId.identifier]
            .first { !$0.isEmpty && $0 != "0" } ?? ""
        title = json.title.string.isEmpty ? json.name.string : json.title.string
        id = rawID.isEmpty ? "prod-\(title)-\(json.url.string)" : rawID
        subtitle = json.description.string
        logo = coolapkNormalizedURL(json.logo.string.isEmpty ? json.pic.string : json.logo.string)
        url = json.url.string
        kindTitle = json.typeName.string.isEmpty ? json.target_type_title.string : json.typeName.string
        let stamp = json.dateline.exists ? json.dateline.double : json.lastupdate.double
        dateline = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }
}

public struct PearGoods: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var image: String
    public var price: String
    public var promoTitle: String
    public var mall: String
    public var category: String
    public var buyText: String
    public var buyURL: String
    public var detailURL: String

    public init(json: JSON) {
        let union = json.union_item_id.string
        let rawID = json.id.identifier
        id = !union.isEmpty ? union : (rawID.isEmpty ? json.title.string : rawID)
        title = json.title.string.isEmpty ? json.goods_title.string : json.title.string
        image = json.goods_pic.string
        let priceValue = json.goods_promo_price.double
        price = priceValue > 0 ? String(format: "¥%.2f", priceValue) : ""
        promoTitle = json.goods_promo_title.string
        mall = json.mall_title.string
        category = json.category_title.string
        buyText = json.goods_buy_text.string
        buyURL = json.goods_buy_url.string.isEmpty ? json.goods_url.string : json.goods_buy_url.string
        detailURL = json.goods_url.string
    }
}

public struct LiveTopic: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var summary: String
    public var cover: String
    public var startAt: Date?
    public var presenterUID: String

    public init(json: JSON) {
        id = json.id.identifier
        title = json.title.string
        summary = json.description.string
        cover = json.pic_url.string
        let stamp = json.live_time.double
        startAt = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
        presenterUID = json.presenter_uid.string
    }
}

public struct ProductSpecEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public var label: String
    public var value: String
    public var group: String

    public init(id: String, label: String, value: String, group: String = "") {
        self.id = id
        self.label = label
        self.value = value
        self.group = group
    }
}

public struct ProductSpecSection: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var items: [ProductSpecEntry]

    public init(id: String, title: String, items: [ProductSpecEntry]) {
        self.id = id
        self.title = title
        self.items = items
    }

    /// Parses Coolapk's `m.coolapk.com/mp/product/configInfo` `dataRows` payload.
    public static func sections(fromConfigInfoJSON json: JSON) -> [ProductSpecSection] {
        let dataRowsDict = json.dataRows.dictionary
        guard !dataRowsDict.isEmpty else { return [] }

        var sections: [ProductSpecSection] = []
        for (sectionTitle, rowsJSON) in dataRowsDict.sorted(by: { $0.key < $1.key }) {
            let rows = rowsJSON.array
            var groupPath: [String] = []
            var entries: [ProductSpecEntry] = []

            for (rowIdx, row) in rows.enumerated() {
                let rowType = row.type.string
                if rowType == "groupData" {
                    let groupName = row.keyName.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !groupName.isEmpty {
                        let depth = max(1, row.depth.int)
                        while groupPath.count >= depth { groupPath.removeLast() }
                        while groupPath.count < depth - 1 { groupPath.append("") }
                        groupPath.append(groupName)
                    }
                } else if rowType == "itemData" {
                    let itemData = row.data
                    let name = itemData.title.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, let shown = displayValue(itemData.show_value) else { continue }
                    let unit = itemData.unit.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    let mainValue = (shown == "-" || unit.isEmpty) ? shown : "\(shown)\(unit)"
                    let addition = displayValue(itemData.addition_value)
                    let fullValue: String
                    if let addition, addition != "-", addition != mainValue {
                        fullValue = "\(mainValue)\n\(addition)"
                    } else {
                        fullValue = mainValue
                    }
                    let groupLabel = groupPath.filter { !$0.isEmpty }.joined(separator: " / ")
                    entries.append(ProductSpecEntry(
                        id: "cfginfo-\(sectionTitle)-\(rowIdx)-\(name)",
                        label: name,
                        value: fullValue,
                        group: groupLabel
                    ))
                }
            }

            if !entries.isEmpty {
                sections.append(ProductSpecSection(
                    id: "section-\(sectionTitle)",
                    title: sectionTitle,
                    items: entries
                ))
            }
        }
        return sections
    }

    private static func displayValue(_ json: JSON) -> String? {
        guard !json.isNull else { return nil }
        let text: String
        switch json.value {
        case .string, .number, .bool:
            text = json.string
        case .array:
            text = json.array.compactMap { displayValue($0) }.joined(separator: " / ")
        case .object:
            text = json.dictionary
                .sorted(by: { $0.key < $1.key })
                .compactMap { k, v in displayValue(v).map { "\(k): \($0)" } }
                .joined(separator: " / ")
        case .null:
            text = ""
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public struct ProductConfigVariant: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var priceText: String
    public var releaseTime: String
    public var keywords: String
    public var description: String
    public var ram: String
    public var rom: String
    public var specs: [ProductSpecEntry]

    public init(
        id: String,
        title: String,
        priceText: String = "",
        releaseTime: String = "",
        keywords: String = "",
        description: String = "",
        ram: String = "",
        rom: String = "",
        specs: [ProductSpecEntry] = []
    ) {
        self.id = id
        self.title = title
        self.priceText = priceText
        self.releaseTime = releaseTime
        self.keywords = keywords
        self.description = description
        self.ram = ram
        self.rom = rom
        self.specs = specs
    }

    public init(json: JSON, index: Int) {
        let rawID = json.id.exists ? json.id.identifier : json.config_id.identifier
        id = rawID.isEmpty ? "cfg-\(index)" : rawID
        let resolvedTitle = [json.title.string, json.version_name.string, json.config_name.string, json.name.string]
            .first { !$0.isEmpty } ?? "版本 \(index + 1)"
        title = resolvedTitle
        if json.price.double > 0 {
            priceText = "¥\(Int(json.price.double))"
        } else {
            priceText = [json.price_text.string, json.price.string, json.rmb_price.string].first { !$0.isEmpty } ?? ""
        }
        releaseTime = json.release_time.string
        keywords = json.keywords.string
        description = json.description.string
        specs = Self.extractSpecEntries(from: json, prefix: id)

        func normalizedMemory(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "0" else { return "" }
            if trimmed.allSatisfy(\.isNumber) {
                return "\(trimmed)GB"
            }
            return trimmed
        }

        var parsedRAM = normalizedMemory(json.ram.string.isEmpty ? json.ram.identifier : json.ram.string)
        var parsedROM = normalizedMemory(json.rom.string.isEmpty ? json.rom.identifier : json.rom.string)
        if (parsedRAM.isEmpty || parsedROM.isEmpty) && resolvedTitle.contains("+") {
            let parts = resolvedTitle.split(separator: "+", maxSplits: 1).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if parts.count == 2 {
                if parsedRAM.isEmpty { parsedRAM = parts[0] }
                if parsedROM.isEmpty { parsedROM = parts[1] }
            }
        }
        ram = parsedRAM
        rom = parsedROM
    }

    public func serializedConfigDataJSON() -> String {
        var payload: [String: String] = [:]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            payload["configTitle"] = cleanTitle
        }
        let cleanRAM = ram.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanRAM.isEmpty {
            payload["ram"] = cleanRAM
        }
        let cleanROM = rom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanROM.isEmpty {
            payload["rom"] = cleanROM
        }
        guard !payload.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    public static func extractSpecEntries(from json: JSON, prefix: String) -> [ProductSpecEntry] {
        var entries: [ProductSpecEntry] = []
        var seenLabels = Set<String>()

        func appendEntry(_ label: String, _ value: String) {
            let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !l.isEmpty, !v.isEmpty, seenLabels.insert(l).inserted else { return }
            entries.append(ProductSpecEntry(id: "\(prefix)-\(entries.count)-\(l)", label: l, value: v))
        }

        let candidates: [(JSON, String)] = [
            (json.config_data.parsed.exists ? json.config_data.parsed : json.config_data, "cd"),
            (json.param_list.parsed.exists ? json.param_list.parsed : json.param_list, "pl"),
            (json.params.parsed.exists ? json.params.parsed : json.params, "pr")
        ]
        for (source, _) in candidates where !source.isNull {
            for item in source.array {
                if item.isObject {
                    let lbl = [item.title.string, item.name.string, item.key.string, item.label.string]
                        .first { !$0.isEmpty } ?? ""
                    let val = [
                        item.dictionary["value"]?.string ?? "",
                        item.content.string,
                        item.desc.string,
                        item.text.string
                    ].first { !$0.isEmpty } ?? ""
                    appendEntry(lbl, val)
                    for child in item.entities.array {
                        let cLbl = [child.title.string, child.name.string, child.key.string].first { !$0.isEmpty } ?? ""
                        let cVal = [
                            child.dictionary["value"]?.string ?? "",
                            child.content.string,
                            child.description.string
                        ].first { !$0.isEmpty } ?? ""
                        appendEntry(cLbl, cVal)
                    }
                }
            }
            let dict = source.dictionary
            if !dict.isEmpty {
                for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                    let valStr = v.string
                    if !valStr.isEmpty {
                        appendEntry(k, valStr)
                    } else if !v.array.isEmpty {
                        let joined = v.array.compactMap { elem in
                            let sub = elem.string.isEmpty ? elem.title.string : elem.string
                            return sub.isEmpty ? nil : sub
                        }.joined(separator: " / ")
                        appendEntry(k, joined)
                    }
                }
            }
        }

        let knownFields: [(String, [String])] = [
            ("处理器 / SoC", [json.cpu.string, json.soc.string]),
            ("内存 / 存储", [
                [json.ram.string, json.rom.string].filter { !$0.isEmpty }.joined(separator: " + "),
                json.memory.string
            ]),
            ("屏幕参数", [json.screen.string, json.screen_size.string, json.display.string]),
            ("电池与充电", [json.battery.string, json.charge.string]),
            ("影像系统", [json.camera.string]),
            ("操作系统", [json.os.string, json.system.string]),
            ("机身尺寸 / 重量", [[json.size.string, json.weight.string].filter { !$0.isEmpty }.joined(separator: " · ")]),
            ("参考价格", [json.price_text.string, json.price.string]),
            ("发布时间", [json.release_time.string]),
            ("版本特性", [json.keywords.string])
        ]
        for (label, vals) in knownFields {
            if let first = vals.first(where: { !$0.isEmpty }) {
                appendEntry(label, first)
            }
        }

        return entries
    }
}

public struct ProductItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var logo: String
    public var cover: String
    public var description: String
    public var recommendReason: String
    public var priceText: String
    public var releaseTime: String
    public var score: String
    public var followNum: Int
    public var commentNum: Int
    public var feedNum: Int
    public var hotNum: Int
    public var isFollowed: Bool
    public var url: String
    public var tabs: [HomeSection]
    public var configVariants: [ProductConfigVariant]
    public var specEntries: [ProductSpecEntry]
    public var specTags: [String]
    public var ratingDimensions: [FeedRatingDimension]
    public var ownerScore: String
    public var ratingTotalNum: Int
    public var isWished: Bool
    public var subTabs: [ProductSubTabMetadata]
    public var allowRate: Bool
    public var categoryID: String
    public var secondCategoryID: String

    public init(json: JSON) {
        id = [
            json.targetId.identifier,
            json.id.identifier,
            json.entityId.identifier,
            json.product_id.identifier,
            json.target_id.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        title = json.title.string
        subtitle = json.sub_title.string.isEmpty ? json.description.string : json.sub_title.string
        logo = coolapkNormalizedURL(json.logo.string.isEmpty ? json.pic.string : json.logo.string)
        cover = json.cover.string.isEmpty ? (json.coverArr.array.first?.string ?? "") : json.cover.string
        description = json.description.string.isEmpty ? json.introduce.string : json.description.string
        recommendReason = json.recommend_reason.string
        if json.price_min.double > 0 {
            let minP = Int(json.price_min.double)
            let maxP = Int(json.price_max.double)
            priceText = maxP > minP ? "¥\(minP)-\(maxP)" : "¥\(minP) 起"
        } else {
            priceText = json.price_text.string
        }
        releaseTime = json.release_time.string
        score = json.score.string.isEmpty
            ? (json.avg_score.string.isEmpty ? json.star_average_score.string : json.avg_score.string)
            : json.score.string
        followNum = json.follow_num.int
        commentNum = json.feed_comment_num.int > 0 ? json.feed_comment_num.int : json.comment_num.int
        feedNum = json.feed_num.int
        hotNum = json.hot_num.int
        isFollowed = parseEntityFollowedState(json)
        url = json.url.string
        let rawTabs = json.tabList.array
        tabs = rawTabs.enumerated().compactMap { idx, entry in
            let tabTitle = entry.title.string
            let tabURL = entry.url.string.isEmpty ? entry.page_name.string : entry.url.string
            guard !tabTitle.isEmpty, !tabURL.isEmpty else { return nil }
            return HomeSection(
                id: "ptab-\(idx)-\(entry.entityId.identifier)-\(tabTitle)",
                title: tabTitle,
                subtitle: entry.sub_title.string,
                url: tabURL,
                style: entry.pic.string
            )
        }

        let variantArrays = [
            json.configRows.array,
            json.configList.array,
            json.version_list.array,
            json.skuRows.array,
            json.config_data.array,
            json.config_data.parsed.array
        ]
        if let found = variantArrays.first(where: { !$0.isEmpty }) {
            configVariants = found.enumerated().map { ProductConfigVariant(json: $0.element, index: $0.offset) }
        } else {
            configVariants = []
        }
        specEntries = ProductConfigVariant.extractSpecEntries(from: json, prefix: id)

        var parsedSpecTags: [String] = []
        var seenSpecTag = Set<String>()
        let rawProductSpecs = json.product_specs.exists ? json.product_specs : json.productSpecs
        if !rawProductSpecs.array.isEmpty {
            for elem in rawProductSpecs.array {
                let t = elem.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && seenSpecTag.insert(t).inserted { parsedSpecTags.append(t) }
            }
        } else if !rawProductSpecs.string.isEmpty {
            let parts = rawProductSpecs.string.components(separatedBy: CharacterSet(charactersIn: "|·,，/"))
            for part in parts {
                let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && seenSpecTag.insert(t).inserted { parsedSpecTags.append(t) }
            }
        }
        specTags = parsedSpecTags
        ratingDimensions = FeedRatingDimension.parseList(from: json)
        ownerScore = json.owner_star_average_score.string
        ratingTotalNum = [
            json.owner_rating_total_num.int,
            json.rating_total_num.int,
            json.star_total_count.int
        ].first { $0 > 0 } ?? 0
        isWished = json.userAction.wish.bool || json.userAction.wish.int > 0

        let rawSubTabs = !json.subTab.array.isEmpty ? json.subTab.array : json.sub_tab.array
        var parsedSubTabs: [ProductSubTabMetadata] = []
        var seenSubTabIDs = Set<String>()
        for entry in rawSubTabs {
            let meta = ProductSubTabMetadata(json: entry)
            guard !meta.pageName.isEmpty, !meta.title.isEmpty, seenSubTabIDs.insert(meta.pageName).inserted else {
                continue
            }
            parsedSubTabs.append(meta)
        }
        subTabs = parsedSubTabs
        if json.allow_rate.exists || json.open_rate.exists {
            allowRate = json.allow_rate.bool || json.allow_rate.int > 0 || json.open_rate.bool || json.open_rate.int > 0
        } else {
            allowRate = true
        }
        let rawCat = json.category_id.identifier
        categoryID = (rawCat.isEmpty || rawCat == "0") ? "" : rawCat
        let rawSecCat = json.second_category_id.identifier
        secondCategoryID = (rawSecCat.isEmpty || rawSecCat == "0") ? "" : rawSecCat
    }
}

public struct TopicItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var description: String
    public var logo: String
    public var url: String
    public var feedNum: Int
    public var followNum: Int
    public var hotNum: Int
    public var feedNumText: String
    public var hotNumText: String
    public var isFollowed: Bool
    public var selectedTab: String
    public var tabs: [HomeSection]
    public var ratingScore: String
    public var ratingTotalNum: Int
    public var ratingDimensions: [FeedRatingDimension]
    public var allowRate: Bool
    public var openRate: Bool
    public var allowRateDevice: Bool
    public var allowRateOS: Bool
    public var bindProductID: String

    public static func cleanTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    public init(json: JSON) {
        let rawID = [json.id.identifier, json.entityId.identifier].first { !$0.isEmpty && $0 != "0" } ?? ""
        let cleanT = Self.cleanTitle(json.title.string)
        title = cleanT
        id = rawID.isEmpty ? "topic-\(cleanT)-\(json.url.string)" : rawID
        description = json.description.string
        logo = coolapkNormalizedURL(json.logo.string.isEmpty ? json.pic.string : json.logo.string)
        url = json.url.string
        let rawFeedTxt = [
            json.commentnum_txt.string,
            json.feed_comment_num_txt.string,
            json.feed_num_txt.string
        ].first { !$0.isEmpty } ?? ""
        let rawHotTxt = json.hot_num_txt.string
        feedNum = [
            json.feed_num.int,
            json.commentnum.int,
            json.feed_comment_num.int,
            json.commentCount.int,
            json.comment_num.int,
            Self.parseCompactCount(rawFeedTxt)
        ].first { $0 > 0 } ?? 0
        followNum = [json.follow_num.int, json.follownum.int].first { $0 > 0 } ?? 0
        hotNum = [json.hot_num.int, Self.parseCompactCount(rawHotTxt)].first { $0 > 0 } ?? 0
        feedNumText = rawFeedTxt
        hotNumText = rawHotTxt
        isFollowed = parseEntityFollowedState(json)
        selectedTab = json.selectedTab.string.isEmpty ? json.selected_tab.string : json.selectedTab.string
        var parsedTabs: [HomeSection] = []
        var seenTabIDs = Set<String>()
        for (idx, entry) in json.tabList.array.enumerated() {
            let tabTitle = entry.title.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let pageName = entry.page_name.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawURL = entry.url.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let tabURL = rawURL.isEmpty ? pageName : rawURL
            guard !tabTitle.isEmpty, (!tabURL.isEmpty || !pageName.isEmpty) else { continue }
            let baseID = !pageName.isEmpty ? pageName : tabURL
            let uniqueID = seenTabIDs.insert(baseID).inserted ? baseID : "\(baseID)-\(idx)"
            parsedTabs.append(HomeSection(
                id: uniqueID,
                title: tabTitle,
                subtitle: pageName,
                url: tabURL,
                style: entry.pic.string
            ))
        }
        tabs = parsedTabs
        ratingScore = [
            json.owner_star_average_score.string,
            json.star_average_score.string,
            json.avg_score.string,
            json.score.string
        ].first { !$0.isEmpty && $0 != "0" && $0 != "0.0" } ?? ""
        ratingTotalNum = [
            json.owner_rating_total_num.int,
            json.rating_total_num.int,
            json.star_total_count.int
        ].first { $0 > 0 } ?? 0
        ratingDimensions = FeedRatingDimension.parseList(from: json)
        allowRate = json.allow_rate.bool || json.allow_rate.int > 0
        openRate = json.open_rate.bool || json.open_rate.int > 0
        allowRateDevice = json.allow_rate_device.bool || json.allow_rate_device.int > 0
        allowRateOS = json.allow_rate_os.bool || json.allow_rate_os.int > 0
        bindProductID = [json.bind_product_id.identifier, json.bindProductId.identifier]
            .first { !$0.isEmpty && $0 != "0" } ?? ""
    }

    private static func parseCompactCount(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return 0 }
        if trimmed.hasSuffix("亿"), let val = Double(trimmed.dropLast()) {
            return Int(val * 100_000_000)
        }
        if trimmed.hasSuffix("万") || trimmed.hasSuffix("w"), let val = Double(trimmed.dropLast()) {
            return Int(val * 10_000)
        }
        if trimmed.hasSuffix("k"), let val = Double(trimmed.dropLast()) {
            return Int(val * 1_000)
        }
        return Int(trimmed) ?? Int(Double(trimmed) ?? 0)
    }
}

public struct CollectionItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var description: String
    public var logo: String
    public var username: String
    public var avatar: String
    public var uid: String
    public var itemNum: Int
    public var followNum: Int
    public var likeNum: Int
    public var isFollowed: Bool
    public var isBeCollected: Bool

    public init(json: JSON) {
        let primaryID = json.id.exists ? json.id.identifier : json.entityId.identifier
        id = primaryID.isEmpty ? json.target_id.identifier : primaryID
        title = json.title.string
        subtitle = json.sub_title.string
        description = json.description.string.isEmpty ? json.intro.string : json.description.string
        let rawLogo = !json.cover_pic.string.isEmpty
            ? json.cover_pic.string
            : (!json.coverPic.string.isEmpty
                ? json.coverPic.string
                : (!json.logo.string.isEmpty ? json.logo.string : json.pic.string))
        logo = coolapkNormalizedURL(rawLogo)
        username = json.username.string.isEmpty ? json.userInfo.username.string : json.username.string
        avatar = coolapkNormalizedURL(json.userAvatar.string.isEmpty ? json.userInfo.userAvatar.string : json.userAvatar.string)
        uid = json.uid.identifier.isEmpty ? json.userInfo.uid.identifier : json.uid.identifier
        itemNum = json.item_num.int > 0
            ? json.item_num.int
            : (json.itemNum.int > 0 ? json.itemNum.int : json.feed_num.int)
        followNum = json.follow_num.int > 0
            ? json.follow_num.int
            : (json.followNum.int > 0 ? json.followNum.int : json.follownum.int)
        likeNum = json.like_num.int
        isFollowed = parseEntityFollowedState(json)
        isBeCollected = json.isBeCollected.int > 0 || json.isBeCollected.bool
    }
}

public struct DyhItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var description: String
    public var logo: String
    public var username: String
    public var avatar: String
    public var uid: String
    public var followNum: Int
    public var likeNum: Int
    public var isFollowed: Bool

    public init(json: JSON) {
        let rawURL = json.url.string
        let urlDyhID: String = {
            if let range = rawURL.range(of: "/dyh/") {
                let tail = String(rawURL[range.upperBound...])
                let seg = tail.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "&" }).first.map(String.init) ?? ""
                if !seg.isEmpty && seg.allSatisfy(\.isNumber) {
                    return seg
                }
            }
            if let range = rawURL.range(of: "dyhId=") {
                let tail = String(rawURL[range.upperBound...])
                let seg = tail.split(whereSeparator: { $0 == "&" || $0 == "#" }).first.map(String.init) ?? ""
                if !seg.isEmpty && seg.allSatisfy(\.isNumber) {
                    return seg
                }
            }
            return ""
        }()
        id = [
            json.dyh_id.identifier,
            json.dyhId.identifier,
            json.id.identifier,
            json.entityId.identifier,
            urlDyhID
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        title = json.title.string.isEmpty ? json.dyh_name.string : json.title.string
        description = json.description.string.isEmpty ? json.sub_title.string : json.description.string
        logo = coolapkNormalizedURL(json.logo.string.isEmpty ? json.pic.string : json.logo.string)
        username = json.username.string.isEmpty ? json.author.string : json.username.string
        avatar = coolapkNormalizedURL(json.userAvatar.string)
        uid = json.uid.identifier
        followNum = [json.follownum.int, json.follow_num.int, json.followNum.int].first { $0 > 0 } ?? 0
        likeNum = [json.likenum.int, json.like_num.int, json.likeNum.int].first { $0 > 0 } ?? 0
        isFollowed = parseEntityFollowedState(json)
    }
}

public struct EventItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var description: String
    public var cover: String
    public var url: String
    public var startTimeText: String
    public var statusText: String
    public var joinNum: Int

    public init(
        id: String,
        title: String = "",
        description: String = "",
        cover: String = "",
        url: String = "",
        startTimeText: String = "",
        statusText: String = "",
        joinNum: Int = 0
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.cover = cover
        self.url = url
        self.startTimeText = startTimeText
        self.statusText = statusText
        self.joinNum = joinNum
    }

    public init(json: JSON) {
        let rawID = json.id.exists ? json.id.identifier : json.entityId.identifier
        let rawURL = json.url.string
        if !rawID.isEmpty {
            id = rawID
        } else if let range = rawURL.range(of: "/event/") {
            let tail = String(rawURL[range.upperBound...])
            id = String(tail.prefix { $0 != "?" && $0 != "/" })
        } else {
            id = rawURL
        }
        title = json.title.string
        description = [json.description.string, json.intro.string, json.content.string, json.message.string, json.sub_title.string]
            .first { !$0.isEmpty } ?? ""
        cover = [json.pic.string, json.cover.string, json.logo.string]
            .first { !$0.isEmpty } ?? ""
        url = rawURL
        startTimeText = json.dateline_text.string.isEmpty ? json.start_time_text.string : json.dateline_text.string
        statusText = json.status_text.string.isEmpty ? json.label.string : json.status_text.string
        joinNum = json.join_num.int > 0 ? json.join_num.int : json.follow_num.int
    }
}

public struct HomeTab: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var pageName: String
    public var logo: String
    public var link: String

    public init(id: String, title: String, pageName: String, logo: String = "", link: String = "") {
        self.id = id
        self.title = title
        self.pageName = pageName
        self.logo = logo
        self.link = link
    }
}

public struct SidebarSection: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var tabs: [HomeTab]

    public init(id: String, title: String, tabs: [HomeTab]) {
        self.id = id
        self.title = title
        self.tabs = tabs
    }
}

public struct AlbumItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var intro: String
    public var cover: String
    public var apkNum: Int
    public var followNum: Int
    public var commentNum: Int
    public var isFollowed: Bool
    public var url: String
    public var username: String
    public var avatar: String
    public var uid: String

    public init(
        id: String,
        title: String = "",
        intro: String = "",
        cover: String = "",
        apkNum: Int = 0,
        followNum: Int = 0,
        commentNum: Int = 0,
        isFollowed: Bool = false,
        url: String = "",
        username: String = "",
        avatar: String = "",
        uid: String = ""
    ) {
        self.id = id
        self.title = title
        self.intro = intro
        self.cover = cover
        self.apkNum = apkNum
        self.followNum = followNum
        self.commentNum = commentNum
        self.isFollowed = isFollowed
        self.url = url
        self.username = username
        self.avatar = avatar
        self.uid = uid
    }

    public init(json: JSON) {
        let rawID = [json.id.identifier, json.album_id.identifier, json.albumId.identifier, json.entityId.identifier]
            .first { !$0.isEmpty && $0 != "0" } ?? ""
        id = rawID
        title = json.title.string
        intro = [json.intro.string, json.description.string, json.sub_title.string].first { !$0.isEmpty } ?? ""
        cover = coolapkNormalizedURL([json.cover.string, json.logo.string, json.pic.string].first { !$0.isEmpty } ?? "")
        apkNum = [json.apknum.int, json.apk_num.int, json.item_num.int].first { $0 > 0 } ?? 0
        followNum = [json.follownum.int, json.follow_num.int, json.subnum.int].first { $0 > 0 } ?? 0
        commentNum = [json.commentnum.int, json.replynum.int].first { $0 > 0 } ?? 0
        isFollowed = parseEntityFollowedState(json)
        let rawURL = json.url.string
        url = !rawURL.isEmpty ? rawURL : (rawID.isEmpty ? "" : "/album/\(rawID)")
        username = json.username.string.isEmpty ? json.userInfo.username.string : json.username.string
        avatar = coolapkNormalizedURL(json.userAvatar.string.isEmpty ? json.userInfo.userAvatar.string : json.userAvatar.string)
        uid = json.uid.identifier.isEmpty ? json.userInfo.uid.identifier : json.uid.identifier
    }
}

public enum HomeFeedRow: Identifiable, Hashable, Sendable {
    case feed(FeedItem)
    case product(ProductItem)
    case topic(TopicItem)
    case user(UserBrief)
    case app(AppItem)
    case banners(String, [HomeBanner])
    case icons(String, [HomeIconLink])
    case sections(String, [HomeSection])
    case text(String, String)
    case sectionTitle(key: String, title: String, url: String, subtitle: String)
    case linkBar(String, [HomeSection])
    case linkList(String, [HomeSection])
    case columnTabs(String, [HomeSection])
    case loginPrompt(String, String)
    case notice(String, String)
    case goods(String, [PearGoods])
    case lives(String, [LiveTopic])
    case browse(BrowseItem)
    case collection(CollectionItem)
    case album(AlbumItem)
    case event(EventItem)
    case dyh(DyhItem)
    case goodsRanking(GoodsRankingItem)

    public var id: String {
        switch self {
        case let .feed(item): return "feed-\(item.id)"
        case let .product(item): return "product-\(item.id)"
        case let .topic(item): return "topic-\(item.id)"
        case let .user(item): return "user-\(item.id)"
        case let .app(item): return "app-\(item.id)"
        case let .banners(key, _): return "banner-\(key)"
        case let .icons(key, _): return "icons-\(key)"
        case let .sections(key, _): return "sections-\(key)"
        case let .text(key, _): return "text-\(key)"
        case let .sectionTitle(key, _, _, _): return "section-\(key)"
        case let .linkBar(key, _): return "linkbar-\(key)"
        case let .linkList(key, _): return "linklist-\(key)"
        case let .columnTabs(key, _): return "columns-\(key)"
        case let .loginPrompt(key, _): return "login-\(key)"
        case let .notice(key, _): return "notice-\(key)"
        case let .goods(key, _): return "goods-\(key)"
        case let .lives(key, _): return "lives-\(key)"
        case let .browse(item): return "browse-\(item.id)"
        case let .collection(item): return "collection-\(item.id)"
        case let .album(item): return "album-\(item.id)"
        case let .event(item): return "event-\(item.id)"
        case let .dyh(item): return "dyh-\(item.id)"
        case let .goodsRanking(item): return "goodsranking-\(item.id)"
        }
    }

    public var date: Date? {
        if case let .feed(item) = self { return item.dateline }
        return nil
    }
}

public func parseEntityFollowedState(_ json: JSON) -> Bool {
    if json.userAction.follow.bool || json.userAction.follow.int > 0 { return true }
    if json.isFollowed.bool || json.isFollowed.int > 0 { return true }
    if json.is_follow.bool || json.is_follow.int > 0 { return true }
    if json.isFollow.bool || json.isFollow.int > 0 { return true }
    if json.follow_status.bool || json.follow_status.int > 0 { return true }
    if json.followStatus.bool || json.followStatus.int > 0 { return true }
    if json.follow.bool || json.follow.int == 1 { return true }
    if json.extraData.parsed.showCancelFollowMenu.bool || json.extraData.parsed.showCancelFollowMenu.int > 0 { return true }
    if json.extraDataArr.showCancelFollowMenu.bool || json.extraDataArr.showCancelFollowMenu.int > 0 { return true }
    if json.extraData.showCancelFollowMenu.bool || json.extraData.showCancelFollowMenu.int > 0 { return true }
    return false
}

public struct GoodsRankingProduct: Identifiable, Hashable, Sendable {
    public let id: String
    public var rank: Int
    public var title: String
    public var cover: String
    public var priceText: String
    public var url: String

    public init(id: String, rank: Int, title: String, cover: String, priceText: String = "", url: String = "") {
        self.id = id
        self.rank = rank
        self.title = title
        self.cover = cover
        self.priceText = priceText
        self.url = url
    }
}

public struct GoodsRankingItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var cover: String
    public var statsText: String
    public var dateText: String
    public var url: String
    public var products: [GoodsRankingProduct]

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        cover: String = "",
        statsText: String = "",
        dateText: String = "",
        url: String = "",
        products: [GoodsRankingProduct] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
        self.statsText = statsText
        self.dateText = dateText
        self.url = url
        self.products = products
    }

    public static func looksLikeGoodsRankingJSON(_ json: JSON) -> Bool {
        let eType = json.entityType.string.lowercased()
        let fType = json.feedType.string.lowercased()
        let tpl = json.entityTemplate.string.lowercased()
        if eType == "goodslist" || fType == "goodslist" || tpl.contains("goodslist") {
            return true
        }
        if json.goodsListInfo.isObject || json.goods_list_info.isObject {
            return true
        }
        if !json.goodsListItem.array.isEmpty || !json.goods_list_item.array.isEmpty {
            return true
        }
        if let first = json.entities.array.first,
           (!first.product_goods_title.string.isEmpty || !first.product_goods_cover.string.isEmpty || first.goodsListInfo.isObject) {
            return true
        }
        return false
    }

    public init(json: JSON) {
        let info = json.goodsListInfo.isObject
            ? json.goodsListInfo
            : (json.goods_list_info.isObject ? json.goods_list_info : (json.targetRow.isObject ? json.targetRow : json))
        let rawID = [
            json.feed_id.identifier,
            json.feedId.identifier,
            json.id.identifier,
            info.feed_id.identifier,
            info.id.identifier,
            json.entityId.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? UUID().uuidString
        id = rawID
        title = [
            info.title.string,
            json.title.string,
            json.message_title.string,
            FeedHTMLParser.plainText(json.message.string)
        ].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "好物榜"
        subtitle = [info.description.string, info.sub_title.string, json.sub_title.string, json.description.string]
            .first { !$0.isEmpty } ?? ""
        cover = coolapkNormalizedURL([info.cover.string, info.pic.string, info.logo.string, json.pic.string, json.cover.string].first { !$0.isEmpty } ?? "")

        let itemNum = info.item_num.int > 0 ? info.item_num.int : json.item_num.int
        let voteNum = [info.vote_num.int, info.join_num.int, json.vote_num.int, json.replynum.int, json.likenum.int].first { $0 > 0 } ?? 0
        var statParts: [String] = []
        if itemNum > 0 { statParts.append("共 \(itemNum) 件好物") }
        if voteNum > 0 { statParts.append("\(voteNum) 人参与推荐") }
        if statParts.isEmpty, !info.sub_title.string.isEmpty {
            statParts.append(info.sub_title.string)
        }
        statsText = statParts.joined(separator: " · ")

        let rawDateline = info.dateline.double > 0 ? info.dateline.double : json.dateline.double
        if rawDateline > 0 {
            let d = Date(timeIntervalSince1970: rawDateline)
            let fmt = DateFormatter()
            fmt.dateFormat = "MM-dd"
            dateText = fmt.string(from: d)
        } else {
            dateText = ""
        }

        let feedMainID = [json.feed_id.identifier, json.feedId.identifier, json.id.identifier, info.feed_id.identifier]
            .first { !$0.isEmpty && $0 != "0" && $0.allSatisfy(\.isNumber) }
        let directURL = [json.url.string, info.url.string].first { !$0.isEmpty } ?? ""
        if directURL.contains("/feed/") {
            url = directURL
        } else if let feedMainID {
            url = "/feed/\(feedMainID)"
        } else if !directURL.isEmpty {
            url = directURL
        } else if rawID.allSatisfy(\.isNumber) {
            url = "/feed/\(rawID)"
        } else {
            url = ""
        }

        let rawProducts: [JSON] = {
            if !json.goodsListItem.array.isEmpty { return json.goodsListItem.array }
            if !json.goods_list_item.array.isEmpty { return json.goods_list_item.array }
            if !info.goodsListItem.array.isEmpty { return info.goodsListItem.array }
            if !info.goods_list_item.array.isEmpty { return info.goods_list_item.array }
            if !info.entities.array.isEmpty { return info.entities.array }
            if !json.entities.array.isEmpty { return json.entities.array }
            return []
        }()

        var parsedProducts: [GoodsRankingProduct] = []
        for (idx, p) in rawProducts.prefix(6).enumerated() {
            let pTitle = [
                p.product_goods_title.string,
                p.goods_title.string,
                p.title.string,
                p.product_title.string
            ].first { !$0.isEmpty } ?? ""
            let pCover = coolapkNormalizedURL([
                p.product_goods_cover.string,
                p.goods_pic.string,
                p.cover.string,
                p.pic.string,
                p.logo.string
            ].first { !$0.isEmpty } ?? "")
            guard !pTitle.isEmpty || !pCover.isEmpty else { continue }
            let rawPrice = [p.price.string, p.goods_price.string, p.price_text.string, p.sub_title.string].first { !$0.isEmpty } ?? ""
            let formattedPrice: String = {
                if rawPrice.isEmpty { return "" }
                if rawPrice.hasPrefix("¥") || rawPrice.hasPrefix("￥") { return rawPrice }
                if Double(rawPrice) != nil { return "¥\(rawPrice)" }
                return rawPrice
            }()
            let pID = [p.product_goods_id.identifier, p.id.identifier, p.entityId.identifier].first { !$0.isEmpty && $0 != "0" } ?? "\(rawID)-p-\(idx)"
            let sourceGoods = p.extra_entities.array.first ?? p.extraEntities.array.first ?? p
            let pURL = [
                sourceGoods.product_goods_url.string,
                sourceGoods.goods_url.string,
                sourceGoods.sell_url.string,
                sourceGoods.goods_buy_url.string,
                sourceGoods.url.string,
                p.product_goods_url.string,
                p.goods_url.string,
                p.sell_url.string,
                p.target_url.string,
                p.url.string
            ].first { !$0.isEmpty } ?? url
            let pRank = p.sort.int > 0 ? p.sort.int : (idx + 1)
            parsedProducts.append(GoodsRankingProduct(
                id: "\(rawID)-\(idx)-\(pID)",
                rank: pRank,
                title: pTitle,
                cover: pCover,
                priceText: formattedPrice,
                url: pURL
            ))
        }
        products = parsedProducts
    }
}

public struct ProductCategoryGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var logo: String
    public var items: [HomeIconLink]

    public init(id: String, title: String, logo: String = "", items: [HomeIconLink] = []) {
        self.id = id
        self.title = title
        self.logo = logo
        self.items = items
    }
}

public struct ProductSubTabBounds: Hashable, Sendable, Codable {
    public var min: String
    public var max: String

    public init(min: String = "", max: String = "") {
        self.min = min
        self.max = max
    }

    public init?(json: JSON) {
        guard json.isObject else { return nil }
        let minStr = json.min.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxStr = json.max.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !minStr.isEmpty || !maxStr.isEmpty else { return nil }
        self.min = minStr
        self.max = maxStr
    }

    public var minValue: Double? { Double(min) }
    public var maxValue: Double? { Double(max) }
}

public struct ProductSubTabRule: Hashable, Sendable, Codable {
    public var min: String
    public var max: String
    public var antutuScore: ProductSubTabBounds?
    public var geekBenchSingleScore: ProductSubTabBounds?
    public var geekBenchMultiScore: ProductSubTabBounds?
    public var threeDMarkScore: ProductSubTabBounds?

    public init(
        min: String = "",
        max: String = "",
        antutuScore: ProductSubTabBounds? = nil,
        geekBenchSingleScore: ProductSubTabBounds? = nil,
        geekBenchMultiScore: ProductSubTabBounds? = nil,
        threeDMarkScore: ProductSubTabBounds? = nil
    ) {
        self.min = min
        self.max = max
        self.antutuScore = antutuScore
        self.geekBenchSingleScore = geekBenchSingleScore
        self.geekBenchMultiScore = geekBenchMultiScore
        self.threeDMarkScore = threeDMarkScore
    }

    public init?(json: JSON) {
        guard json.isObject else { return nil }
        let minStr = json.min.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxStr = json.max.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let antutu = ProductSubTabBounds(json: json.antutu_score.exists ? json.antutu_score : json.antutuScore)
        let gbSingle = ProductSubTabBounds(json: json.geek_bench_single_score.exists ? json.geek_bench_single_score : json.geekBenchSingleScore)
        let gbMulti = ProductSubTabBounds(json: json.geek_bench_multi_score.exists ? json.geek_bench_multi_score : json.geekBenchMultiScore)
        let markNode = json.dictionary["3d_mark_score"] ?? json.threeDMarkScore
        let threeD = ProductSubTabBounds(json: markNode)
        guard !minStr.isEmpty || !maxStr.isEmpty || antutu != nil || gbSingle != nil || gbMulti != nil || threeD != nil else {
            return nil
        }
        self.min = minStr
        self.max = maxStr
        self.antutuScore = antutu
        self.geekBenchSingleScore = gbSingle
        self.geekBenchMultiScore = gbMulti
        self.threeDMarkScore = threeD
    }
}

public struct ProductSubTabMetadata: Identifiable, Hashable, Sendable, Codable {
    public var id: String { pageName }
    public var pageName: String
    public var title: String
    public var isSubtab: Int
    public var isOpen: Bool
    public var rule: ProductSubTabRule?

    public init(
        pageName: String,
        title: String,
        isSubtab: Int = 1,
        isOpen: Bool = true,
        rule: ProductSubTabRule? = nil
    ) {
        self.pageName = pageName
        self.title = title
        self.isSubtab = isSubtab
        self.isOpen = isOpen
        self.rule = rule
    }

    public init(json: JSON) {
        self.pageName = (json.page_name.string.isEmpty ? json.pageName.string : json.page_name.string)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = json.title.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.is_subtab.exists || json.isSubtab.exists {
            self.isSubtab = json.is_subtab.exists ? json.is_subtab.int : json.isSubtab.int
        } else {
            self.isSubtab = 1
        }
        if json.is_open.exists || json.isOpen.exists {
            self.isOpen = json.is_open.bool || json.is_open.int > 0 || json.isOpen.bool || json.isOpen.int > 0
        } else {
            self.isOpen = true
        }
        let ruleNode = json.rule.exists ? json.rule : json.subTabRule
        self.rule = ProductSubTabRule(json: ruleNode)
    }
}

public struct PagePublishMetadata: Hashable, Sendable, Codable {
    public var fabTargetNode: String
    public var cardPageName: String
    public var pageTitle: String
    public var fabTitle: String
    public var fabURL: String
    public var filterTag: String
    public var orTagKeywords: String
    public var dyhID: String
    public var isErshouPage: Bool

    public init(
        fabTargetNode: String = "",
        cardPageName: String = "",
        pageTitle: String = "",
        fabTitle: String = "",
        fabURL: String = "",
        filterTag: String = "",
        orTagKeywords: String = "",
        dyhID: String = "",
        isErshouPage: Bool = false
    ) {
        self.fabTargetNode = fabTargetNode
        self.cardPageName = cardPageName
        self.pageTitle = pageTitle
        self.fabTitle = fabTitle
        self.fabURL = fabURL
        self.filterTag = filterTag
        self.orTagKeywords = orTagKeywords
        self.dyhID = dyhID
        self.isErshouPage = isErshouPage
    }

    public mutating func merge(_ other: PagePublishMetadata) {
        if fabTargetNode.isEmpty { fabTargetNode = other.fabTargetNode }
        if cardPageName.isEmpty { cardPageName = other.cardPageName }
        if pageTitle.isEmpty { pageTitle = other.pageTitle }
        if fabTitle.isEmpty { fabTitle = other.fabTitle }
        if fabURL.isEmpty { fabURL = other.fabURL }
        if filterTag.isEmpty { filterTag = other.filterTag }
        if orTagKeywords.isEmpty { orTagKeywords = other.orTagKeywords }
        if dyhID.isEmpty { dyhID = other.dyhID }
        if other.isErshouPage { isErshouPage = true }
    }
}

public struct TopicRecommendationRule: Hashable, Sendable, Codable {
    public var nodeType: String
    public var nodeName: String
    public var keyword: String
    public var topics: [String]

    public init(nodeType: String, nodeName: String, keyword: String, topics: [String]) {
        self.nodeType = nodeType
        self.nodeName = nodeName
        self.keyword = keyword
        self.topics = topics
    }
}

public struct TopicRecommendationConfig: Hashable, Sendable, Codable {
    public var recommended: [String]
    public var rules: [TopicRecommendationRule]

    public init(recommended: [String] = [], rules: [TopicRecommendationRule] = []) {
        self.recommended = recommended
        self.rules = rules
    }
}

public struct SecondHandAgreementInfo: Hashable, Sendable {
    public let title: String
    public let content: String
    public let url: String
    public let isAgreed: Bool

    public init(
        title: String = "二手交易协议",
        content: String = "",
        url: String = "https://www.coolapk.com",
        isAgreed: Bool = false
    ) {
        self.title = title
        self.content = content
        self.url = url
        self.isAgreed = isAgreed
    }
}

public struct SecondHandCategoryItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var logo: String
    public var url: String
    public var typeID: String
    public var productID: String
    public var categoryID: String
    public var isSecondCategory: Bool
    public var isCategoryType: Bool
    public var children: [SecondHandCategoryItem]

    public init(
        id: String,
        title: String,
        logo: String = "",
        url: String = "",
        typeID: String = "",
        productID: String = "",
        categoryID: String = "",
        isSecondCategory: Bool = false,
        isCategoryType: Bool = false,
        children: [SecondHandCategoryItem] = []
    ) {
        self.id = id
        self.title = title
        self.logo = logo
        self.url = url
        self.typeID = typeID
        self.productID = productID
        self.categoryID = categoryID
        self.isSecondCategory = isSecondCategory
        self.isCategoryType = isCategoryType
        self.children = children
    }

    public init(json: JSON) {
        let eType = json.entityType.string.lowercased()
        let categoryFlag = eType == "mainershoutype" || json.type.string.lowercased() == "ershoutype"
        let rawID = [
            json.id.identifier,
            json.entityId.identifier,
            json.product_id.identifier,
            json.ershou_product_id.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        title = json.title.string.isEmpty ? json.name.string : json.title.string
        logo = coolapkNormalizedURL(json.logo.string.isEmpty ? json.pic.string : json.logo.string)
        let resolvedURL = json.url.string
        url = resolvedURL
        let resolvedTypeID = [
            json.ershouTypeId.identifier,
            json.ershou_type_id.identifier,
            json.type_id.identifier,
            json.type.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        typeID = categoryFlag && !rawID.isEmpty ? rawID : resolvedTypeID
        productID = categoryFlag
            ? ""
            : ([json.ershou_product_id.identifier, json.product_id.identifier, rawID]
                .first { !$0.isEmpty && $0 != "0" } ?? "")
        categoryID = [
            json.second_category_id.identifier,
            json.category_id.identifier,
            json.cat_id.identifier
        ].first { !$0.isEmpty && $0 != "0" } ?? ""
        isSecondCategory = resolvedURL.lowercased().contains("second_category") || !json.second_category_id.identifier.isEmpty
        isCategoryType = categoryFlag
        children = []
        id = rawID.isEmpty ? "es-\(title)-\(url)" : rawID
    }
}

public struct SecondHandDigitalCategory: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var logo: String
    public var url: String
    public var categoryID: String
    public var isSecondCategory: Bool
    public var subCategories: [SecondHandDigitalCategory]

    public init(
        id: String,
        title: String,
        logo: String = "",
        url: String = "",
        categoryID: String = "",
        isSecondCategory: Bool = false,
        subCategories: [SecondHandDigitalCategory] = []
    ) {
        self.id = id
        self.title = title
        self.logo = logo
        self.url = url
        self.categoryID = categoryID.isEmpty ? id : categoryID
        self.isSecondCategory = isSecondCategory
        self.subCategories = subCategories
    }
}

public struct SecondHandCategoryDetailResult: Hashable, Sendable {
    public var brands: [SecondHandCategoryItem]
    public var series: [SecondHandCategoryItem]
    public var products: [SecondHandCategoryItem]

    public init(
        brands: [SecondHandCategoryItem] = [],
        series: [SecondHandCategoryItem] = [],
        products: [SecondHandCategoryItem] = []
    ) {
        self.brands = brands
        self.series = series
        self.products = products
    }
}

public struct SecondHandConfigOptionGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public var key: String
    public var title: String
    public var options: [String]
    public var isSingleSelect: Bool

    public init(
        key: String,
        title: String,
        options: [String],
        isSingleSelect: Bool
    ) {
        self.id = key
        self.key = key
        self.title = title
        self.options = options
        self.isSingleSelect = isSingleSelect
    }

    public static func serializedConfigDataJSON(purity: String, extras: [String]) -> String {
        var payload: [String: String] = [:]
        let cleanPurity = purity.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPurity.isEmpty {
            payload["purity"] = cleanPurity.hasPrefix("成色：") ? cleanPurity : "成色：\(cleanPurity)"
        }
        let cleanExtras = extras
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanExtras.isEmpty {
            payload["extra"] = cleanExtras.joined(separator: ",")
        }
        guard !payload.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }
}

public func coolapkNormalizedGoodsURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let lower = trimmed.lowercased()
    if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
        return trimmed
    }
    if trimmed.hasPrefix("//") {
        return "https:" + trimmed
    }
    if trimmed.contains(".") || trimmed.contains("/") {
        return "https://" + trimmed
    }
    return trimmed
}

public struct FeedGoodsPreparedItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var price: String
    public var cover: String
    public var url: String
    public var mallURL: String
    public var mallTitle: String
    public var isMallGoods: Bool

    public init(json: JSON) {
        id = [json.id.identifier, json.goods_id.identifier, json.union_item_id.identifier, json.url.string]
            .first { !$0.isEmpty && $0 != "0" } ?? UUID().uuidString
        title = [json.goods_title.string, json.title.string].first { !$0.isEmpty } ?? ""
        let p = json.goods_price.string.isEmpty ? json.goods_promo_price.string : json.goods_price.string
        price = p
        cover = coolapkNormalizedURL(json.goods_pic.string.isEmpty ? json.pic.string : json.goods_pic.string)
        let directURL = coolapkNormalizedGoodsURL(json.url.string)
        let fallbackMallURL = [json.goods_url.string, json.goods_buy_url.string]
            .map(coolapkNormalizedGoodsURL)
            .first { !$0.isEmpty } ?? ""
        mallURL = fallbackMallURL
        url = directURL.isEmpty ? fallbackMallURL : directURL
        isMallGoods = json.entityType.string.lowercased() == "pear_goods" || directURL.isEmpty
        mallTitle = json.mall_title.string
    }
}

public enum FeedPublishKind: String, CaseIterable, Hashable, Sendable, Codable {
    case feed
    case article
    case rating
    case ershou
    case comment
    case answer
}

public struct FeedRatingDraft: Hashable, Sendable, Codable {
    public var score: Int
    public var buyStatus: Bool
    public var commentGood: String
    public var commentGeneral: String
    public var commentBad: String

    public init(
        score: Int = 5,
        buyStatus: Bool = true,
        commentGood: String = "",
        commentGeneral: String = "",
        commentBad: String = ""
    ) {
        self.score = score
        self.buyStatus = buyStatus
        self.commentGood = commentGood
        self.commentGeneral = commentGeneral
        self.commentBad = commentBad
    }
}

public struct FeedSecondHandDraft: Hashable, Sendable, Codable {
    public var productTitle: String
    public var price: String
    public var isFaceDeal: Bool
    public var dealType: Int
    public var ershouTypeID: String
    public var ershouProductID: String
    public var productConfigData: String
    public var linkURL: String
    public var city: String
    public var province: String
    public var location: String
    public var longLocation: String
    public var locationCity: String
    public var locationCountry: String
    public var latitude: String
    public var longitude: String

    public init(
        productTitle: String = "",
        price: String = "",
        isFaceDeal: Bool = false,
        dealType: Int = 0,
        ershouTypeID: String = "",
        ershouProductID: String = "",
        productConfigData: String = "",
        linkURL: String = "",
        city: String = "",
        province: String = "",
        location: String = "",
        longLocation: String = "",
        locationCity: String = "",
        locationCountry: String = "中国",
        latitude: String = "0.0",
        longitude: String = "0.0"
    ) {
        self.productTitle = productTitle
        self.price = price
        self.isFaceDeal = isFaceDeal
        self.dealType = dealType
        self.ershouTypeID = ershouTypeID
        self.ershouProductID = ershouProductID
        self.productConfigData = productConfigData
        self.linkURL = linkURL
        self.city = city
        self.province = province
        self.location = location
        self.longLocation = longLocation
        self.locationCity = locationCity
        self.locationCountry = locationCountry
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct FeedPublishRequest: Hashable, Sendable {
    public var kind: FeedPublishKind
    public var message: String
    public var pictures: [String]
    public var publishStatus: String
    public var targetType: String
    public var targetID: String
    public var subTabID: String
    public var subTabData: String
    public var largeCover: Bool
    public var messageTitle: String
    public var messageCover: String
    public var originalType: Int
    public var extraURL: String
    public var dyhID: String
    public var questionID: String
    public var rating: FeedRatingDraft?
    public var secondHand: FeedSecondHandDraft?

    public init(
        kind: FeedPublishKind = .feed,
        message: String,
        pictures: [String] = [],
        publishStatus: String = "0",
        targetType: String = "",
        targetID: String = "",
        subTabID: String = "",
        subTabData: String = "",
        largeCover: Bool = false,
        messageTitle: String = "",
        messageCover: String = "",
        originalType: Int = 0,
        extraURL: String = "",
        dyhID: String = "",
        questionID: String = "",
        rating: FeedRatingDraft? = nil,
        secondHand: FeedSecondHandDraft? = nil
    ) {
        self.kind = kind
        self.message = message
        self.pictures = pictures
        self.publishStatus = publishStatus
        self.targetType = targetType
        self.targetID = targetID
        self.subTabID = subTabID
        self.subTabData = subTabData
        self.largeCover = largeCover
        self.messageTitle = messageTitle
        self.messageCover = messageCover
        self.originalType = originalType
        self.extraURL = extraURL
        self.dyhID = dyhID
        self.questionID = questionID
        self.rating = rating
        self.secondHand = secondHand
    }
}
