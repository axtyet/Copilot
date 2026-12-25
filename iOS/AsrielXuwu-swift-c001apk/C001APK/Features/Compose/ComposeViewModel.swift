import CoolapkKit
import Foundation
import Observation
import UIKit

@MainActor
@Observable
public final class ComposeViewModel {
    public struct PickedImage: Identifiable {
        public let id = UUID()
        public let image: UIImage
        public let jpegData: Data
        public let resolution: String
        public var uploadedURL: String?

        public init(image: UIImage, jpegData: Data, resolution: String, uploadedURL: String? = nil) {
            self.image = image
            self.jpegData = jpegData
            self.resolution = resolution
            self.uploadedURL = uploadedURL
        }
    }

    @MainActor
    public struct ArticleBlock: Identifiable {
        public let id = UUID()
        public var isImage: Bool
        public var text: String
        public var image: PickedImage?
        public var description: String
        public let controller = RichEmojiTextEditorController()

        public init(text: String = "") {
            self.isImage = false
            self.text = text
            self.image = nil
            self.description = ""
        }

        public init(image: PickedImage, description: String = "") {
            self.isImage = true
            self.text = ""
            self.image = image
            self.description = description
        }
    }

    public enum ProductSubTabOption: String, CaseIterable, Identifiable {
        case none = "0"
        case daoshoujia = "6"
        case battery = "1"
        case benchmark = "2"
        case handsOn = "3"
        case samples = "4"
        case feedback = "5"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .none: return "普通讨论"
            case .daoshoujia: return "到手价"
            case .battery: return "续航时长"
            case .benchmark: return "跑分成绩"
            case .handsOn: return "上手体验"
            case .samples: return "样张展示"
            case .feedback: return "问题反馈"
            }
        }
    }

    public var text = ""
    public var pickedImages: [PickedImage] = []
    public var isSubmitting = false
    public var isSelfOnly = false
    public var largeCover = false
    public var originalType = 0

    // Target & mode
    public var publishKind: FeedPublishKind = .feed
    public var targetKind: ComposeTargetKind?
    public var targetID = ""
    public var targetTitle = ""
    public var targetLogo = ""
    public var allowTargetRating = false
    public var cloudProductSubTabs: [ProductSubTabMetadata] = []
    public var questionID = ""
    public var questionTitle = ""

    // Product sub-tab state
    public var subTabOption: ProductSubTabOption = .none
    public var finalPriceInput = ""
    public var configNameInput = ""
    public var selectedVersionID = ""
    public var productVersions: [ProductConfigVariant] = []
    public var isLoadingVersions = false
    public var versionsError: String?
    private var versionsLoadedProductID = ""

    public var batteryHoursInput = ""
    public var antutuScoreInput = ""
    public var geekBenchSingleInput = ""
    public var geekBenchMultiInput = ""
    public var threeDMarkScoreInput = ""
    public var feedbackLevel = "2"

    // Rich article state (primary paragraph shares `text` so editor never unmounts on mode switches)
    public var articleTitle = ""
    public var articleCover: PickedImage?
    public var articleBlocks: [ArticleBlock] = []

    // Rating state
    public var ratingScore = 5
    public var ratingBuyStatus = true
    public var ratingGood = ""
    public var ratingGeneral = ""
    public var ratingBad = ""

    // Second-hand (ershou) state
    public var ershouProductTitle = ""
    public var ershouPrice = ""
    public var ershouIsFaceDeal = false
    public var ershouDealType = 0
    public var ershouTypeID = ""
    public var ershouTypeTitle = ""
    public var ershouProductID = ""
    public var ershouConfigData = ""
    public var ershouVersionOptions: [ProductConfigVariant] = []
    public var ershouVersionsLoadedProductID = ""
    public var ershouSelectedVersionID = ""
    public var ershouSelectedVersionTitle = ""
    public var ershouTypeConfigGroups: [SecondHandConfigOptionGroup] = []
    public var ershouTypeConfigsLoadedID = ""
    public var ershouSelectedPurity = ""
    public var ershouSelectedExtras: [String] = []
    public var isLoadingErshouDetails = false
    public var ershouLinkURL = ""
    public var ershouCity = ""
    public var ershouProvince = ""
    public var ershouLocation = ""
    public var ershouLongLocation = ""
    public var ershouLocationCity = ""
    public var ershouLocationCountry = "中国"
    public var ershouLatitude = "0.0"
    public var ershouLongitude = "0.0"
    public var secondHandBrands: [SecondHandCategoryItem] = []
    public var secondHandDigitalCategories: [SecondHandDigitalCategory] = []
    public var secondHandProducts: [SecondHandCategoryItem] = []
    public var selectedSecondHandBrandID = ""
    public var isLoadingSecondHand = false
    public var showErshouAgreementPrompt = false
    public var ershouAgreementInfo: SecondHandAgreementInfo?
    public var isAcceptingErshouAgreement = false

    // Extras (goods / dyh / topic recommendations)
    public var selectedGoodsURL = ""
    public var selectedGoodsTitle = ""
    public var selectedDyhID = ""
    public var selectedDyhTitle = ""
    public var editableDyhs: [DyhItem] = []
    public var isLoadingDyhs = false
    public var recommendConfig: TopicRecommendationConfig?
    public var hotRecommendedTopics: [String] = []
    private var didLoadRecommendTopics = false
    private var cachedKeywordTopics: [String] = []

    private var didApplyInitialContext = false

    public init() {}

    public func applyInitialContext(from mode: ComposeMode) {
        guard !didApplyInitialContext else { return }
        didApplyInitialContext = true
        guard let ctx = mode.targetContext else { return }

        targetKind = ctx.kind
        targetID = ctx.id
        targetTitle = ctx.title
        targetLogo = ctx.logo
        cloudProductSubTabs = ctx.subTabs
        allowTargetRating = ctx.allowRating
        publishKind = ctx.preferredPublishKind
        if ctx.kind == .apk && ctx.preferredPublishKind == .feed {
            publishKind = .comment
        }

        if !ctx.defaultSubTabID.isEmpty,
           let matched = ProductSubTabOption(rawValue: ctx.defaultSubTabID) {
            subTabOption = matched
        }

        if !ctx.defaultDyhID.isEmpty {
            selectedDyhID = ctx.defaultDyhID
            selectedDyhTitle = ctx.defaultDyhTitle
        }

        if !ctx.ershouTypeID.isEmpty {
            ershouTypeID = ctx.ershouTypeID
        }
        if !ctx.ershouProductID.isEmpty {
            ershouProductID = ctx.ershouProductID
        }
        if ershouProductTitle.isEmpty && (ctx.kind == .product || ctx.preferredPublishKind == .ershou) && !ctx.title.isEmpty {
            ershouProductTitle = ctx.title
        }
        if !ctx.questionID.isEmpty {
            questionID = ctx.questionID
            questionTitle = ctx.questionTitle
        }

        let tagPrefix = ctx.defaultTags
            .map(TopicItem.cleanTitle)
            .filter { !$0.isEmpty }
            .map { "#\($0)#" }
            .joined(separator: " ")
        if !tagPrefix.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = tagPrefix + " "
        }
    }

    public func applyTargetSelection(
        kind: ComposeTargetKind?,
        id: String,
        title: String,
        logo: String = "",
        allowRating: Bool = false,
        subTabs: [ProductSubTabMetadata] = []
    ) {
        let changedTarget = (targetKind != kind || targetID != id)
        targetKind = kind
        targetID = id
        targetTitle = title
        targetLogo = logo
        allowTargetRating = allowRating || kind == .product || kind == .apk
        cloudProductSubTabs = subTabs

        if changedTarget {
            subTabOption = .none
            productVersions = []
            versionsLoadedProductID = ""
            selectedVersionID = ""
            configNameInput = ""
            if kind == .apk && publishKind == .feed {
                publishKind = .comment
            } else if kind != .apk && publishKind == .comment {
                publishKind = .feed
            }
            if publishKind == .rating && kind == nil {
                publishKind = .feed
            }
            if kind == .product {
                ershouProductID = id
                ershouVersionsLoadedProductID = ""
                ershouVersionOptions = []
                ershouSelectedVersionID = ""
                ershouSelectedVersionTitle = ""
                ershouConfigData = ""
                if ershouProductTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ershouProductTitle = title
                }
            }
        }
    }

    public func clearTargetSelection() {
        applyTargetSelection(kind: nil, id: "", title: "", logo: "", allowRating: false, subTabs: [])
    }

    public var availablePublishKinds: [FeedPublishKind] {
        var kinds: [FeedPublishKind] = []
        if targetKind == .apk {
            kinds.append(.comment)
        } else {
            kinds.append(.feed)
        }
        kinds.append(.article)
        if allowTargetRating || targetKind == .product || targetKind == .tag || targetKind == .apk {
            kinds.append(.rating)
        }
        kinds.append(.ershou)
        if !questionID.isEmpty {
            kinds.append(.answer)
        }
        return kinds
    }

    public var availableProductSubTabOptions: [ProductSubTabOption] {
        guard targetKind == .product else { return [] }
        if !cloudProductSubTabs.isEmpty {
            var list: [ProductSubTabOption] = [.none]
            for meta in cloudProductSubTabs where meta.isOpen {
                if let opt = ProductSubTabOption(rawValue: meta.pageName),
                   opt != .none,
                   !list.contains(opt) {
                    list.append(opt)
                }
            }
            if list.count > 1 { return list }
        }
        return ProductSubTabOption.allCases
    }

    public func subTabMetadata(for option: ProductSubTabOption) -> ProductSubTabMetadata? {
        cloudProductSubTabs.first { $0.pageName == option.rawValue }
    }

    public func subTabTitle(for option: ProductSubTabOption) -> String {
        if option == .none { return "普通讨论" }
        if let title = subTabMetadata(for: option)?.title, !title.isEmpty {
            return title
        }
        return option.title
    }

    public var declarationLabel: String {
        switch originalType {
        case 1: return "原创"
        case 2: return "原创·禁转"
        case 3: return "转载"
        default: return "无需声明"
        }
    }

    public func loadRecommendTagsIfNeeded() async {
        guard !didLoadRecommendTopics else { return }
        didLoadRecommendTopics = true
        async let cfgTask: TopicRecommendationConfig? = try? await API.feedRecommendTags()
        async let hotTask: [TopicItem]? = try? await API.searchTags(keyword: "", page: 1)
        let (cfg, hot) = await (cfgTask, hotTask)
        if let cfg {
            recommendConfig = cfg
        }
        if let hot {
            var seen = Set<String>()
            hotRecommendedTopics = hot.map { TopicItem.cleanTitle($0.title) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }
    }

    public func recommendedTopicSuggestions(isComposing: Bool = false) -> [String] {
        let activeSourceText: String
        if publishKind == .article {
            let blockText = articleBlocks.filter { !$0.isImage }.map(\.text).joined(separator: "\n")
            activeSourceText = [articleTitle, text, blockText]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        } else {
            activeSourceText = text
        }

        let excluded = Set(extractHashtags(in: activeSourceText) + (targetKind == .tag ? [TopicItem.cleanTitle(targetTitle)] : []))
        let lowerText = activeSourceText.lowercased()
        let nodeType: String
        switch targetKind {
        case .tag: nodeType = "3"
        case .apk: nodeType = "1"
        case .product: nodeType = "7"
        default: nodeType = "0"
        }
        let nodeNameLower = targetTitle.lowercased()

        let matchedKeywordTopics: [String]
        if isComposing {
            matchedKeywordTopics = cachedKeywordTopics
        } else if let config = recommendConfig {
            var matched: [String] = []
            var seenMatched = Set<String>()
            for rule in config.rules {
                let matchesNode = rule.nodeType == "0"
                    || (rule.nodeType == nodeType && (rule.nodeName.isEmpty || nodeNameLower.isEmpty || rule.nodeName.lowercased() == nodeNameLower))
                guard matchesNode else { continue }
                let trimmedKw = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedKw.isEmpty else { continue }
                guard lowerText.contains(trimmedKw.lowercased()) else { continue }
                for topic in rule.topics where seenMatched.insert(topic).inserted {
                    matched.append(topic)
                }
            }
            cachedKeywordTopics = matched
            matchedKeywordTopics = matched
        } else {
            matchedKeywordTopics = []
        }

        var candidates: [String] = []
        var seen = Set<String>()

        for topic in matchedKeywordTopics where !excluded.contains(topic) && seen.insert(topic).inserted {
            candidates.append(topic)
        }
        for topic in (recommendConfig?.recommended ?? []) where !excluded.contains(topic) && seen.insert(topic).inserted {
            candidates.append(topic)
        }
        for topic in hotRecommendedTopics where !excluded.contains(topic) && seen.insert(topic).inserted {
            candidates.append(topic)
        }
        return Array(candidates.prefix(12))
    }

    private func extractHashtags(in input: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "#([^#\\n]+)#") else { return [] }
        let nsRange = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.matches(in: input, range: nsRange).compactMap { match in
            guard let r = Range(match.range(at: 1), in: input) else { return nil }
            return String(input[r])
        }
    }

    public func loadProductVersionsIfNeeded() async {
        guard targetKind == .product, !targetID.isEmpty else { return }
        guard versionsLoadedProductID != targetID else { return }
        isLoadingVersions = true
        versionsError = nil
        defer { isLoadingVersions = false }
        do {
            let result = try await API.productMergedVersions(productID: targetID)
            productVersions = result.variants
            versionsLoadedProductID = targetID
            if publishKind == .ershou {
                ershouVersionOptions = result.variants
                ershouVersionsLoadedProductID = targetID
                if let detail = result.detail {
                    if !detail.secondCategoryID.isEmpty {
                        ershouTypeID = detail.secondCategoryID
                    } else if !detail.categoryID.isEmpty && ershouTypeID.isEmpty {
                        ershouTypeID = detail.categoryID
                    }
                }
            }
        } catch {
            versionsError = error.localizedDescription
        }
    }

    public func loadSecondHandBrandsIfNeeded() async {
        guard (secondHandBrands.isEmpty || secondHandDigitalCategories.isEmpty), !isLoadingSecondHand else { return }
        isLoadingSecondHand = true
        defer { isLoadingSecondHand = false }
        async let brandsTask = try? API.secondHandBrands()
        async let categoriesTask = try? API.secondHandDigitalCategories()
        let (brands, categories) = await (brandsTask, categoriesTask)
        if let brands, !brands.isEmpty {
            secondHandBrands = brands
        }
        if let categories, !categories.isEmpty {
            secondHandDigitalCategories = categories
        }
    }

    public func loadErshouDetailsIfNeeded() async {
        let cleanPID = ershouProductID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTypeID = ershouTypeID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPID.isEmpty {
            guard ershouVersionsLoadedProductID != cleanPID else { return }
            isLoadingErshouDetails = true
            defer { isLoadingErshouDetails = false }
            if let result = try? await API.productMergedVersions(productID: cleanPID) {
                ershouVersionOptions = result.variants
                ershouVersionsLoadedProductID = cleanPID
                if let detail = result.detail {
                    if !detail.secondCategoryID.isEmpty {
                        ershouTypeID = detail.secondCategoryID
                    } else if !detail.categoryID.isEmpty && (cleanTypeID.isEmpty || (Int(cleanTypeID) ?? 0) < 1000) {
                        ershouTypeID = detail.categoryID
                    }
                }
            }
            if ershouVersionOptions.isEmpty && !ershouTypeID.isEmpty && ershouTypeConfigsLoadedID != ershouTypeID {
                ershouTypeConfigGroups = (try? await API.secondHandTypeConfigs(ershouTypeID: ershouTypeID)) ?? []
                ershouTypeConfigsLoadedID = ershouTypeID
            }
        } else if !cleanTypeID.isEmpty {
            guard ershouTypeConfigsLoadedID != cleanTypeID else { return }
            isLoadingErshouDetails = true
            defer { isLoadingErshouDetails = false }
            ershouTypeConfigGroups = (try? await API.secondHandTypeConfigs(ershouTypeID: cleanTypeID)) ?? []
            ershouTypeConfigsLoadedID = cleanTypeID
        }
    }

    public func selectSecondHandBrand(_ brand: SecondHandCategoryItem) async {
        selectedSecondHandBrandID = brand.id
        if !brand.children.isEmpty {
            secondHandProducts = brand.children
            return
        }
        secondHandProducts = []
        isLoadingSecondHand = true
        defer { isLoadingSecondHand = false }
        let lookupID = brand.productID.isEmpty ? brand.id : brand.productID
        secondHandProducts = (try? await API.secondHandProducts(brandID: lookupID, listType: "recommend", page: 1)) ?? []
    }

    public func resolveErshouSelection(item: SecondHandCategoryItem, fallbackCategoryID: String = "") async {
        ershouVersionOptions = []
        ershouVersionsLoadedProductID = ""
        ershouSelectedVersionID = ""
        ershouSelectedVersionTitle = ""
        ershouTypeConfigGroups = []
        ershouTypeConfigsLoadedID = ""
        ershouSelectedPurity = ""
        ershouSelectedExtras = []
        ershouConfigData = ""

        if item.isCategoryType {
            let resolvedType = [item.typeID, item.categoryID, item.id, fallbackCategoryID]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            ershouTypeID = resolvedType
            ershouTypeTitle = item.title
            ershouProductID = ""
            ershouProductTitle = item.title
            if !resolvedType.isEmpty {
                isLoadingErshouDetails = true
                defer { isLoadingErshouDetails = false }
                ershouTypeConfigGroups = (try? await API.secondHandTypeConfigs(ershouTypeID: resolvedType)) ?? []
                ershouTypeConfigsLoadedID = resolvedType
            }
            return
        }

        ershouProductTitle = item.title
        let resolvedPID = item.productID.isEmpty ? item.id : item.productID
        ershouProductID = resolvedPID

        var resolvedType = [item.typeID, item.categoryID, fallbackCategoryID]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let typeInt = Int(resolvedType) ?? 0

        if !resolvedPID.isEmpty {
            isLoadingErshouDetails = true
            defer { isLoadingErshouDetails = false }
            if let result = try? await API.productMergedVersions(productID: resolvedPID) {
                ershouVersionOptions = result.variants
                ershouVersionsLoadedProductID = resolvedPID
                if let detail = result.detail, (resolvedType.isEmpty || typeInt < 1000) {
                    if !detail.secondCategoryID.isEmpty {
                        resolvedType = detail.secondCategoryID
                    } else if !detail.categoryID.isEmpty {
                        resolvedType = detail.categoryID
                    }
                }
            }
        }
        if !resolvedType.isEmpty {
            ershouTypeID = resolvedType
        } else if ershouTypeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ershouTypeID = resolvedPID.isEmpty ? "100" : "1000"
        }

        if ershouVersionOptions.isEmpty, !ershouTypeID.isEmpty {
            ershouTypeConfigGroups = (try? await API.secondHandTypeConfigs(ershouTypeID: ershouTypeID)) ?? []
            ershouTypeConfigsLoadedID = ershouTypeID
        }
    }

    public func selectErshouVersion(_ variant: ProductConfigVariant?) {
        guard let variant else {
            ershouSelectedVersionID = ""
            ershouSelectedVersionTitle = ""
            syncErshouConfigData()
            return
        }
        ershouSelectedVersionID = variant.id
        ershouSelectedVersionTitle = variant.title
        ershouConfigData = variant.serializedConfigDataJSON()
    }

    public func selectErshouPurity(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        ershouSelectedPurity = (ershouSelectedPurity == trimmed) ? "" : trimmed
        syncErshouConfigData()
    }

    public func toggleErshouExtra(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = ershouSelectedExtras.firstIndex(of: trimmed) {
            ershouSelectedExtras.remove(at: idx)
        } else {
            ershouSelectedExtras.append(trimmed)
        }
        syncErshouConfigData()
    }

    private func syncErshouConfigData() {
        if let variant = ershouVersionOptions.first(where: { $0.id == ershouSelectedVersionID }) {
            ershouConfigData = variant.serializedConfigDataJSON()
            return
        }
        ershouConfigData = SecondHandConfigOptionGroup.serializedConfigDataJSON(
            purity: ershouSelectedPurity,
            extras: ershouSelectedExtras
        )
    }

    public func loadEditableDyhsIfNeeded() async {
        guard editableDyhs.isEmpty, !isLoadingDyhs else { return }
        isLoadingDyhs = true
        defer { isLoadingDyhs = false }
        editableDyhs = (try? await API.editableDyhs(page: 1)) ?? []
    }

    public func addImageData(_ data: Data) {
        guard let picked = Self.makePickedImage(from: data) else { return }
        pickedImages.append(picked)
    }

    public func setArticleCoverData(_ data: Data) {
        guard let picked = Self.makePickedImage(from: data) else { return }
        articleCover = picked
    }

    public func appendArticleImageData(_ data: Data) {
        guard let picked = Self.makePickedImage(from: data) else { return }
        articleBlocks.append(ArticleBlock(image: picked))
        articleBlocks.append(ArticleBlock())
    }

    public func appendArticleTextBlock() {
        articleBlocks.append(ArticleBlock())
    }

    public func removeArticleBlock(id: UUID) {
        articleBlocks.removeAll { $0.id == id }
    }

    public func removeImage(id: UUID) {
        pickedImages.removeAll { $0.id == id }
    }

    private static func makePickedImage(from data: Data) -> PickedImage? {
        guard let img = UIImage(data: data),
              let jpeg = img.jpegData(compressionQuality: 0.86) else { return nil }
        let pixelWidth = max(1, Int((img.size.width * img.scale).rounded()))
        let pixelHeight = max(1, Int((img.size.height * img.scale).rounded()))
        return PickedImage(
            image: img,
            jpegData: jpeg,
            resolution: "\(pixelWidth)x\(pixelHeight)"
        )
    }

    private func buildSubTabPayload(imageCount: Int) throws -> (id: String, data: String) {
        guard targetKind == .product, subTabOption != .none else { return ("", "") }
        let rule = subTabMetadata(for: subTabOption)?.rule
        switch subTabOption {
        case .none:
            return ("", "")
        case .handsOn, .samples:
            if imageCount == 0 {
                throw APIError.message("\(subTabTitle(for: subTabOption))至少需要一张图片")
            }
            return (subTabOption.rawValue, "")
        case .battery:
            let trimmed = batteryHoursInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let hrs = Double(trimmed), hrs.isFinite, hrs > 0 else {
                throw APIError.message("请填写有效的亮屏续航时长")
            }
            let minVal = (rule?.min.isEmpty == false ? Double(rule!.min) : nil) ?? 2
            let maxVal = (rule?.max.isEmpty == false ? Double(rule!.max) : nil) ?? 17
            if hrs < minVal || hrs > maxVal {
                throw APIError.message("续航时长须在 \(Int(minVal)) 至 \(Int(maxVal)) 小时之间")
            }
            return ("1", trimmed)
        case .benchmark:
            var dict: [String: Double] = [:]
            let inputs: [(key: String, title: String, raw: String, bounds: ProductSubTabBounds?)] = [
                ("antutu_score", "安兔兔", antutuScoreInput, rule?.antutuScore),
                ("geek_bench_single_score", "GeekBench 单核", geekBenchSingleInput, rule?.geekBenchSingleScore),
                ("geek_bench_multi_score", "GeekBench 多核", geekBenchMultiInput, rule?.geekBenchMultiScore),
                ("3d_mark_score", "3DMark WildLife Extreme", threeDMarkScoreInput, rule?.threeDMarkScore)
            ]
            for item in inputs {
                let raw = item.raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                guard let val = Double(raw), val.isFinite, val > 0 else {
                    throw APIError.message("\(item.title)分数无效")
                }
                if let minB = item.bounds?.minValue, minB > 0, val < minB {
                    throw APIError.message("\(item.title)分数低于允许范围（最小 \(Int(minB))）")
                }
                if let maxB = item.bounds?.maxValue, maxB > 0, val > maxB {
                    throw APIError.message("\(item.title)分数超出允许范围（最大 \(Int(maxB))）")
                }
                dict[item.key] = val
            }
            guard !dict.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: dict),
                  let jsonStr = String(data: data, encoding: .utf8) else {
                throw APIError.message("请至少填写一项跑分成绩")
            }
            return ("2", jsonStr)
        case .feedback:
            guard let lv = Int(feedbackLevel), (1...5).contains(lv) else {
                throw APIError.message("请选择问题严重度")
            }
            return ("5", feedbackLevel)
        case .daoshoujia:
            let priceNum = FeedItem.parseNumericPriceString(finalPriceInput)
            guard priceNum.isFinite, priceNum > 0 else {
                throw APIError.message("请填写有效的到手价")
            }
            let cfgID = Int(selectedVersionID) ?? 1
            let chosenConfigTitle = productVersions.first(where: { $0.id == selectedVersionID })?.title ?? configNameInput
            let cfgName = chosenConfigTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cfgName.isEmpty || cfgID > 1 else {
                throw APIError.message("请选择产品配置或填写版本名称")
            }
            let payload: [String: Any] = [
                "final_price": priceNum.truncatingRemainder(dividingBy: 1) == 0 ? Int(priceNum) : priceNum,
                "config_id": max(1, cfgID),
                "config_name": cfgName.isEmpty ? "默认配置" : cfgName
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let jsonStr = String(data: data, encoding: .utf8) else {
                throw APIError.message("到手价数据无效")
            }
            return ("6", jsonStr)
        }
    }

    private func uploadSingleImage(_ picked: PickedImage) async throws -> String {
        if let cached = picked.uploadedURL, !cached.isEmpty {
            return cached
        }
        return try await API.uploadImage(
            data: picked.jpegData,
            filename: "\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).jpg",
            mimeType: "image/jpeg",
            resolution: picked.resolution
        )
    }

    private func buildArticleJSONPayload() async throws -> String {
        var models: [[String: String]] = []
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            models.append([
                "type": "text",
                "message": text
            ])
        }
        for idx in articleBlocks.indices {
            if articleBlocks[idx].isImage {
                guard let img = articleBlocks[idx].image else { continue }
                let uploaded = try await uploadSingleImage(img)
                articleBlocks[idx].image?.uploadedURL = uploaded
                models.append([
                    "type": "image",
                    "url": uploaded,
                    "description": articleBlocks[idx].description.trimmingCharacters(in: .whitespacesAndNewlines)
                ])
            } else {
                let textBody = articleBlocks[idx].text
                if !textBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    models.append([
                        "type": "text",
                        "message": textBody
                    ])
                }
            }
        }
        guard !models.isEmpty else {
            throw APIError.message("请填写图文正文或插入图片")
        }
        let data = try JSONSerialization.data(withJSONObject: models)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    public func submit(mode: ComposeMode, appState: AppState) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if mode.isNewFeed {
            switch publishKind {
            case .feed, .comment:
                if trimmed.isEmpty && pickedImages.isEmpty {
                    appState.showToast("请输入内容或选择图片")
                    return false
                }
            case .article:
                if articleTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.showToast("请输入图文标题")
                    return false
                }
            case .rating:
                if trimmed.isEmpty && ratingGood.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.showToast("请输入点评内容")
                    return false
                }
            case .ershou:
                if ershouProductTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.showToast("请填写二手物品名称")
                    return false
                }
                if FeedItem.parseNumericPriceString(ershouPrice) <= 0 {
                    appState.showToast("请填写有效的二手价格")
                    return false
                }
                let resolvedPID = ershouProductID.isEmpty ? (targetKind == .product ? targetID.trimmingCharacters(in: .whitespacesAndNewlines) : "") : ershouProductID
                if resolvedPID.isEmpty && ershouTypeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.showToast("请选择商品类型")
                    return false
                }
                if ershouCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && ershouLocation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.showToast("请选择发布位置")
                    return false
                }
                let normalizedLink = API.normalizedSecondHandTradeURL(from: ershouLinkURL)
                if normalizedLink.isEmpty {
                    appState.showToast("请填写商品的闲鱼/交易猫链接")
                    return false
                }
                ershouLinkURL = normalizedLink
            case .answer:
                if trimmed.isEmpty && pickedImages.isEmpty {
                    appState.showToast("请输入回答内容")
                    return false
                }
            }
        } else if case .forward = mode {
            // Forwarding allows empty comment text.
        } else if trimmed.isEmpty && pickedImages.isEmpty {
            appState.showToast("请输入内容或选择图片")
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            var uploadedURLs: [String] = []
            if publishKind != .article || !mode.isNewFeed {
                for idx in pickedImages.indices {
                    let link = try await uploadSingleImage(pickedImages[idx])
                    pickedImages[idx].uploadedURL = link
                    uploadedURLs.append(link)
                }
            }

            switch mode {
            case .newFeed, .contextualFeed:
                let resolvedTargetType = targetKind?.rawValue ?? ""
                var resolvedTargetID = targetKind != nil ? targetID.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if targetKind == .tag {
                    let cleanTagTitle = TopicItem.cleanTitle(targetTitle.isEmpty ? resolvedTargetID : targetTitle)
                    if resolvedTargetID.isEmpty || !resolvedTargetID.allSatisfy(\.isNumber) {
                        let lookupTitle = cleanTagTitle.isEmpty ? resolvedTargetID : cleanTagTitle
                        if !lookupTitle.isEmpty,
                           let fetchedTopic = try? await API.topicDetail(tag: lookupTitle),
                           !fetchedTopic.id.isEmpty,
                           !fetchedTopic.id.hasPrefix("topic-"),
                           fetchedTopic.id.allSatisfy(\.isNumber) {
                            resolvedTargetID = fetchedTopic.id
                            targetID = fetchedTopic.id
                        }
                    }
                }

                switch publishKind {
                case .article:
                    var coverURL = ""
                    if let cover = articleCover {
                        coverURL = try await uploadSingleImage(cover)
                        articleCover?.uploadedURL = coverURL
                    }
                    let articleJSON = try await buildArticleJSONPayload()
                    let req = FeedPublishRequest(
                        kind: .article,
                        message: articleJSON,
                        pictures: [],
                        publishStatus: isSelfOnly ? "1" : "0",
                        targetType: resolvedTargetType,
                        targetID: resolvedTargetID,
                        largeCover: false,
                        messageTitle: articleTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                        messageCover: coverURL,
                        originalType: originalType,
                        extraURL: selectedGoodsURL,
                        dyhID: selectedDyhID
                    )
                    try await API.createFeed(request: req)
                case .rating:
                    let resolvedMessage = !trimmed.isEmpty ? trimmed : ratingGood.trimmingCharacters(in: .whitespacesAndNewlines)
                    let req = FeedPublishRequest(
                        kind: .rating,
                        message: resolvedMessage,
                        pictures: uploadedURLs,
                        publishStatus: isSelfOnly ? "1" : "0",
                        targetType: resolvedTargetType,
                        targetID: resolvedTargetID,
                        originalType: originalType,
                        extraURL: selectedGoodsURL,
                        dyhID: selectedDyhID,
                        rating: FeedRatingDraft(
                            score: ratingScore,
                            buyStatus: ratingBuyStatus,
                            commentGood: ratingGood.trimmingCharacters(in: .whitespacesAndNewlines),
                            commentGeneral: ratingGeneral.trimmingCharacters(in: .whitespacesAndNewlines),
                            commentBad: ratingBad.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    )
                    try await API.createFeed(request: req)
                case .ershou:
                    var resolvedTypeID = ershouTypeID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedPID = ershouProductID.isEmpty ? (targetKind == .product ? resolvedTargetID : "") : ershouProductID
                    if !resolvedPID.isEmpty && (resolvedTypeID.isEmpty || (Int(resolvedTypeID) ?? 0) < 1000) {
                        if let detail = try? await API.productDetail(id: resolvedPID) {
                            if !detail.secondCategoryID.isEmpty {
                                resolvedTypeID = detail.secondCategoryID
                            } else if !detail.categoryID.isEmpty {
                                resolvedTypeID = detail.categoryID
                            }
                        }
                    }
                    if resolvedTypeID.isEmpty {
                        if targetKind == .product {
                            resolvedTypeID = "1000"
                        } else {
                            appState.showToast("请选择商品类型")
                            return false
                        }
                    }
                    ershouTypeID = resolvedTypeID

                    let priceNum = FeedItem.parseNumericPriceString(ershouPrice)
                    let normalizedPrice = priceNum.truncatingRemainder(dividingBy: 1) == 0
                        ? String(Int(priceNum))
                        : String(format: "%.2f", priceNum)
                    let bodyMsg = trimmed.isEmpty ? ershouProductTitle.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
                    let req = FeedPublishRequest(
                        kind: .ershou,
                        message: bodyMsg,
                        pictures: uploadedURLs,
                        publishStatus: isSelfOnly ? "1" : "0",
                        targetType: targetKind == .product ? "product_phone" : resolvedTargetType,
                        targetID: targetKind == .product ? resolvedTargetID : resolvedTargetID,
                        originalType: originalType,
                        extraURL: selectedGoodsURL,
                        dyhID: selectedDyhID,
                        secondHand: FeedSecondHandDraft(
                            productTitle: ershouProductTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                            price: normalizedPrice,
                            isFaceDeal: ershouIsFaceDeal,
                            dealType: ershouDealType,
                            ershouTypeID: resolvedTypeID,
                            ershouProductID: resolvedPID,
                            productConfigData: ershouConfigData,
                            linkURL: API.normalizedSecondHandTradeURL(from: ershouLinkURL),
                            city: ershouCity,
                            province: ershouProvince,
                            location: ershouLocation,
                            longLocation: ershouLongLocation,
                            locationCity: ershouLocationCity,
                            locationCountry: ershouLocationCountry,
                            latitude: ershouLatitude,
                            longitude: ershouLongitude
                        )
                    )
                    try await API.createFeed(request: req)
                case .answer:
                    let req = FeedPublishRequest(
                        kind: .answer,
                        message: trimmed,
                        pictures: uploadedURLs,
                        publishStatus: isSelfOnly ? "1" : "0",
                        originalType: originalType,
                        extraURL: selectedGoodsURL,
                        questionID: questionID
                    )
                    try await API.createFeed(request: req)
                case .feed, .comment:
                    let subTab = try buildSubTabPayload(imageCount: uploadedURLs.count)
                    let allowLargeCover = (publishKind == .feed && largeCover && !uploadedURLs.isEmpty && subTab.id != "3" && subTab.id != "4")
                    let req = FeedPublishRequest(
                        kind: resolvedTargetType == "apk" ? .comment : .feed,
                        message: trimmed,
                        pictures: uploadedURLs,
                        publishStatus: isSelfOnly ? "1" : "0",
                        targetType: resolvedTargetType,
                        targetID: resolvedTargetID,
                        subTabID: subTab.id,
                        subTabData: subTab.data,
                        largeCover: allowLargeCover,
                        originalType: originalType,
                        extraURL: selectedGoodsURL,
                        dyhID: selectedDyhID
                    )
                    try await API.createFeed(request: req)
                }
                appState.showToast("发布成功")

            case let .forward(feed):
                try await API.forwardFeed(id: feed.id, message: trimmed)
                appState.showToast("转发成功")
            case let .replyToFeed(feedID, _):
                _ = try await API.postReply(targetID: feedID, message: trimmed, isReply: false, pictures: uploadedURLs)
                appState.showToast("评论已发送")
            case let .replyToComment(targetID, _):
                _ = try await API.postReply(targetID: targetID, message: trimmed, isReply: true, pictures: uploadedURLs)
                appState.showToast("回复已发送")
            }

            appState.feedRefreshTrigger += 1
            return true
        } catch {
            if let apiError = error as? APIError, case let .message(msg) = apiError {
                if mode.isNewFeed && publishKind == .ershou && (msg.contains("二手交易协议") || msg.contains("交易协议")) {
                    ershouAgreementInfo = (try? await API.fetchSecondHandAgreement()) ?? SecondHandAgreementInfo()
                    showErshouAgreementPrompt = true
                    return false
                }
                appState.showToast(msg)
                return false
            }
            let retried = await appState.handleAPIError(error)
            if retried {
                return await submit(mode: mode, appState: appState)
            }
            return false
        }
    }

    public func confirmErshouAgreementAndSubmit(mode: ComposeMode, appState: AppState) async -> Bool {
        guard !isAcceptingErshouAgreement else { return false }
        isAcceptingErshouAgreement = true
        do {
            try await API.acceptSecondHandAgreement()
        } catch {
            isAcceptingErshouAgreement = false
            appState.showToast(error.localizedDescription)
            return false
        }
        isAcceptingErshouAgreement = false
        showErshouAgreementPrompt = false
        return await submit(mode: mode, appState: appState)
    }
}
