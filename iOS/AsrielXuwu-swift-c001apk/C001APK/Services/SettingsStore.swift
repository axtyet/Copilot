import CoolapkKit
import Foundation
import Observation
import SwiftUI
import UIKit

public enum AppearanceMode: Int, CaseIterable, Codable, Identifiable, Sendable {
    case system = 0
    case light = 1
    case dark = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "始终浅色"
        case .dark: return "始终深色"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

public enum MediaDisplayStyle: Int, CaseIterable, Codable, Identifiable, Sendable {
    case stackedCards = 0
    case grid = 1

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .stackedCards: return "堆叠卡片 (iMessage)"
        case .grid: return "传统九宫格"
        }
    }
}

public enum FavoriteStorageMode: Int, CaseIterable, Codable, Identifiable, Sendable {
    case local = 0
    case cloud = 1

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .local: return "本机收藏（防风控推荐）"
        case .cloud: return "同步至云端收藏夹"
        }
    }
}

public enum FollowStorageMode: Int, CaseIterable, Codable, Identifiable, Sendable {
    case local = 0
    case cloud = 1

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .local: return "本机关注（防风控推荐）"
        case .cloud: return "同步至云端关注"
        }
    }
}

public struct BrandPreset: Identifiable, Sendable {
    public static let customID = -1

    public let id: Int
    public let name: String
    public let color: Color

    public static let presets: [BrandPreset] = [
        BrandPreset(id: 0, name: "酷安绿", color: Color(red: 0.059, green: 0.722, blue: 0.376)),
        BrandPreset(id: 1, name: "系统蓝", color: .blue),
        BrandPreset(id: 2, name: "靛紫", color: .indigo),
        BrandPreset(id: 3, name: "青碧", color: .teal),
        BrandPreset(id: 4, name: "橙琥珀", color: .orange),
        BrandPreset(id: 5, name: "樱桃粉", color: .pink),
        BrandPreset(id: 6, name: "绯红", color: .red)
    ]
}

public struct CustomThemeColorRGB: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public static let defaultCoolapkGreen = CustomThemeColorRGB(
        red: 0.059,
        green: 0.722,
        blue: 0.376
    )

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(color: Color) {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            self.red = Double(r)
            self.green = Double(g)
            self.blue = Double(b)
        } else if let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
                  let converted = uiColor.cgColor.converted(to: space, intent: .defaultIntent, options: nil),
                  let components = converted.components,
                  components.count >= 3 {
            self.red = Double(components[0])
            self.green = Double(components[1])
            self.blue = Double(components[2])
        } else {
            self = .defaultCoolapkGreen
        }
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

@MainActor
@Observable
public final class SettingsStore {
    private let defaults = UserDefaults.standard

    public var appearanceMode: AppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: "settings.appearanceMode") }
    }
    public var brandPresetIndex: Int {
        didSet { defaults.set(brandPresetIndex, forKey: "settings.brandPresetIndex") }
    }
    public var customAccentColorRGB: CustomThemeColorRGB {
        didSet {
            if let data = try? JSONEncoder().encode(customAccentColorRGB) {
                defaults.set(data, forKey: "settings.customAccentColor")
            }
        }
    }
    public static let autoExpandCategoryWheelKey = "settings.autoExpandCategoryWheelOnScroll"
    public static var isAutoExpandCategoryWheelEnabled: Bool {
        UserDefaults.standard.object(forKey: autoExpandCategoryWheelKey) as? Bool ?? false
    }
    public static let categoryWheelVerticalOffsetRatioKey = "settings.categoryWheelVerticalOffsetRatio"

    public var autoMinimizeTabBarOnScroll: Bool {
        didSet { defaults.set(autoMinimizeTabBarOnScroll, forKey: "settings.autoMinimizeTabBarOnScroll") }
    }
    public var autoExpandCategoryWheelOnScroll: Bool {
        didSet { defaults.set(autoExpandCategoryWheelOnScroll, forKey: Self.autoExpandCategoryWheelKey) }
    }
    public var categoryWheelVerticalOffsetRatio: Double {
        didSet {
            let clamped = min(1.0, max(0.0, categoryWheelVerticalOffsetRatio))
            if clamped != categoryWheelVerticalOffsetRatio {
                categoryWheelVerticalOffsetRatio = clamped
                return
            }
            defaults.set(clamped, forKey: Self.categoryWheelVerticalOffsetRatioKey)
        }
    }
    public var homeTabConfig: HomeTabConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(homeTabConfig) {
                defaults.set(data, forKey: "settings.homeTabConfig")
            }
        }
    }
    public var rootTabConfig: RootTabConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(rootTabConfig) {
                defaults.set(data, forKey: "settings.rootTabConfig.v2")
            }
        }
    }
    public var hideHomePublishButton: Bool {
        didSet { defaults.set(hideHomePublishButton, forKey: "settings.hideHomePublishButton") }
    }
    public var fontScale: Double {
        didSet { defaults.set(fontScale, forKey: "settings.fontScale") }
    }
    public var showEmoji: Bool {
        didSet { defaults.set(showEmoji, forKey: "settings.showEmoji") }
    }

    public var showSearchHotWords: Bool {
        didSet { defaults.set(showSearchHotWords, forKey: "settings.showSearchHotWords") }
    }

    public var showSearchHotRanking: Bool {
        didSet { defaults.set(showSearchHotRanking, forKey: "settings.showSearchHotRanking") }
    }
    public var foldCoinReplies: Bool {
        didSet { defaults.set(foldCoinReplies, forKey: "settings.foldCoinReplies") }
    }
    public var mediaDisplayStyle: MediaDisplayStyle {
        didSet { defaults.set(mediaDisplayStyle.rawValue, forKey: "settings.mediaDisplayStyle") }
    }
    public var disableHDR: Bool {
        didSet { defaults.set(disableHDR, forKey: "settings.disableHDR") }
    }
    public var alwaysLoadOriginalImages: Bool {
        didSet { defaults.set(alwaysLoadOriginalImages, forKey: "settings.alwaysLoadOriginalImages") }
    }
    public var livePhotoAutoPlay: Bool {
        didSet { defaults.set(livePhotoAutoPlay, forKey: "settings.livePhotoAutoPlay") }
    }
    public var recordHistory: Bool {
        didSet { defaults.set(recordHistory, forKey: "settings.recordHistory") }
    }
    public var openInBrowser: Bool {
        didSet { defaults.set(openInBrowser, forKey: "settings.openInBrowser") }
    }
    public var autoDetectClipboardLink: Bool {
        didSet { defaults.set(autoDetectClipboardLink, forKey: "settings.autoDetectClipboardLink") }
    }
    public var autoCheckUpdate: Bool {
        didSet { defaults.set(autoCheckUpdate, forKey: "settings.autoCheckUpdate") }
    }
    public var defaultFavoriteTarget: FavoriteStorageMode {
        didSet { defaults.set(defaultFavoriteTarget.rawValue, forKey: "settings.defaultFavoriteTarget") }
    }
    public var defaultFollowTarget: FollowStorageMode {
        didSet { defaults.set(defaultFollowTarget.rawValue, forKey: "settings.defaultFollowTarget") }
    }
    public var enableCloudFavoritesLoad: Bool {
        didSet { defaults.set(enableCloudFavoritesLoad, forKey: "settings.enableCloudFavoritesLoad") }
    }
    public var enableCloudFollowLoad: Bool {
        didSet { defaults.set(enableCloudFollowLoad, forKey: "settings.enableCloudFollowLoad") }
    }
    public var enableCloudHistoryLoad: Bool {
        didSet { defaults.set(enableCloudHistoryLoad, forKey: "settings.enableCloudHistoryLoad") }
    }
    public var autoAcquireSzlmOnLaunch: Bool {
        didSet { defaults.set(autoAcquireSzlmOnLaunch, forKey: "settings.autoAcquireSzlmOnLaunch") }
    }
    public var enableHapticFeedback: Bool {
        didSet { defaults.set(enableHapticFeedback, forKey: "settings.enableHapticFeedback") }
    }
    public static let imageCacheLimitOptionsMB: [Int] = [100, 250, 500, 1024, 2048]
    public static let cachePruneTargetPercentOptions: [Int] = [20, 35, 50, 65, 80]

    public var livePhotoLoopPlay: Bool {
        didSet { defaults.set(livePhotoLoopPlay, forKey: "settings.livePhotoLoopPlay") }
    }
    public var maxImageCacheMB: Int {
        didSet {
            defaults.set(maxImageCacheMB, forKey: "settings.maxImageCacheMB")
            let limitBytes = Int64(max(50, maxImageCacheMB)) * 1024 * 1024
            Task { await ImagePipeline.shared.updateMaxDiskBytes(limitBytes) }
        }
    }
    public var cachePruneTargetPercent: Int {
        didSet {
            defaults.set(cachePruneTargetPercent, forKey: "settings.cachePruneTargetPercent")
            let ratio = Double(cachePruneTargetPercent) / 100.0
            Task { await ImagePipeline.shared.updatePruneTargetRatio(ratio) }
        }
    }
    public var useOledPureBlackDarkMode: Bool {
        didSet { defaults.set(useOledPureBlackDarkMode, forKey: "settings.useOledPureBlackDarkMode") }
    }
    public var onboardingCompleted: Bool {
        didSet { defaults.set(onboardingCompleted, forKey: "settings.onboardingCompleted") }
    }
    public var searchHistory: [String] {
        didSet { defaults.set(searchHistory, forKey: "settings.searchHistory") }
    }
    public var protocolParameters: ProtocolParameters {
        didSet {
            if let data = try? JSONEncoder().encode(protocolParameters) {
                defaults.set(data, forKey: "settings.protocolParameters")
            }
            Task {
                await CoolapkClient.shared.updateParameters(protocolParameters)
                await ImagePipeline.shared.updateUserAgent(protocolParameters.userAgent)
            }
        }
    }

    public var szlmLastAcquiredAt: Date? {
        didSet { defaults.set(szlmLastAcquiredAt?.timeIntervalSince1970, forKey: "settings.szlmLastAcquiredAt") }
    }
    public var szlmAcquisitionAttempts: [Date] {
        didSet { defaults.set(szlmAcquisitionAttempts.map(\.timeIntervalSince1970), forKey: "settings.szlmAcquisitionAttempts") }
    }

    public var customAccentColor: Color {
        get { customAccentColorRGB.color }
        set { customAccentColorRGB = CustomThemeColorRGB(color: newValue) }
    }

    public var accentColor: Color {
        if brandPresetIndex == BrandPreset.customID {
            return customAccentColorRGB.color
        }
        return BrandPreset.presets.first { $0.id == brandPresetIndex }?.color ?? BrandPreset.presets[0].color
    }

    public init() {
        self.appearanceMode = AppearanceMode(rawValue: defaults.integer(forKey: "settings.appearanceMode")) ?? .system
        self.brandPresetIndex = defaults.integer(forKey: "settings.brandPresetIndex")
        if let colorData = defaults.data(forKey: "settings.customAccentColor"),
           let decodedColor = try? JSONDecoder().decode(CustomThemeColorRGB.self, from: colorData) {
            self.customAccentColorRGB = decodedColor
        } else {
            self.customAccentColorRGB = .defaultCoolapkGreen
        }
        self.autoMinimizeTabBarOnScroll = defaults.object(forKey: "settings.autoMinimizeTabBarOnScroll") as? Bool ?? true
        self.autoExpandCategoryWheelOnScroll = defaults.object(forKey: Self.autoExpandCategoryWheelKey) as? Bool ?? false
        if let savedWheelOffset = defaults.object(forKey: Self.categoryWheelVerticalOffsetRatioKey) as? NSNumber {
            self.categoryWheelVerticalOffsetRatio = min(1.0, max(0.0, savedWheelOffset.doubleValue))
        } else {
            self.categoryWheelVerticalOffsetRatio = 0.0
        }

        if let tabData = defaults.data(forKey: "settings.homeTabConfig"),
           let decodedTabs = try? JSONDecoder().decode(HomeTabConfiguration.self, from: tabData) {
            self.homeTabConfig = decodedTabs
        } else {
            self.homeTabConfig = HomeTabConfiguration()
        }

        if let rootData = defaults.data(forKey: "settings.rootTabConfig.v2"),
           let decodedRoot = try? JSONDecoder().decode(RootTabConfiguration.self, from: rootData) {
            self.rootTabConfig = RootTabConfiguration(order: decodedRoot.order, hidden: decodedRoot.hidden)
        } else {
            self.rootTabConfig = RootTabConfiguration()
        }

        self.hideHomePublishButton = defaults.bool(forKey: "settings.hideHomePublishButton")
        let savedScale = defaults.double(forKey: "settings.fontScale")
        self.fontScale = savedScale > 0 ? savedScale : 1.0

        self.showEmoji = defaults.object(forKey: "settings.showEmoji") as? Bool ?? true
        self.showSearchHotWords = defaults.object(forKey: "settings.showSearchHotWords") as? Bool ?? true
        self.showSearchHotRanking = defaults.object(forKey: "settings.showSearchHotRanking") as? Bool ?? true
        self.foldCoinReplies = defaults.bool(forKey: "settings.foldCoinReplies")
        self.mediaDisplayStyle = MediaDisplayStyle(rawValue: defaults.integer(forKey: "settings.mediaDisplayStyle")) ?? .stackedCards
        self.disableHDR = defaults.bool(forKey: "settings.disableHDR")
        self.alwaysLoadOriginalImages = defaults.bool(forKey: "settings.alwaysLoadOriginalImages")
        self.livePhotoAutoPlay = defaults.object(forKey: "settings.livePhotoAutoPlay") as? Bool ?? true
        self.recordHistory = defaults.object(forKey: "settings.recordHistory") as? Bool ?? true
        self.openInBrowser = defaults.bool(forKey: "settings.openInBrowser")
        self.autoDetectClipboardLink = defaults.object(forKey: "settings.autoDetectClipboardLink") as? Bool ?? true
        self.autoCheckUpdate = defaults.object(forKey: "settings.autoCheckUpdate") as? Bool ?? true
        self.defaultFavoriteTarget = FavoriteStorageMode(rawValue: defaults.integer(forKey: "settings.defaultFavoriteTarget")) ?? .local
        self.defaultFollowTarget = FollowStorageMode(rawValue: defaults.integer(forKey: "settings.defaultFollowTarget")) ?? .local
        self.enableCloudFavoritesLoad = defaults.object(forKey: "settings.enableCloudFavoritesLoad") as? Bool ?? true
        self.enableCloudFollowLoad = defaults.object(forKey: "settings.enableCloudFollowLoad") as? Bool ?? true
        self.enableCloudHistoryLoad = defaults.object(forKey: "settings.enableCloudHistoryLoad") as? Bool ?? true
        self.autoAcquireSzlmOnLaunch = defaults.object(forKey: "settings.autoAcquireSzlmOnLaunch") as? Bool ?? true
        self.enableHapticFeedback = defaults.object(forKey: "settings.enableHapticFeedback") as? Bool ?? true
        self.livePhotoLoopPlay = defaults.bool(forKey: "settings.livePhotoLoopPlay")
        let savedMaxCacheMB = defaults.integer(forKey: "settings.maxImageCacheMB")
        self.maxImageCacheMB = savedMaxCacheMB > 0 ? savedMaxCacheMB : 1024
        let savedTargetPercent = defaults.integer(forKey: "settings.cachePruneTargetPercent")
        self.cachePruneTargetPercent = Self.cachePruneTargetPercentOptions.contains(savedTargetPercent) ? savedTargetPercent : 35
        self.useOledPureBlackDarkMode = defaults.bool(forKey: "settings.useOledPureBlackDarkMode")
        self.onboardingCompleted = defaults.bool(forKey: "settings.onboardingCompleted")
        self.searchHistory = defaults.stringArray(forKey: "settings.searchHistory") ?? []

        if let protoData = defaults.data(forKey: "settings.protocolParameters"),
           let decodedProto = try? JSONDecoder().decode(ProtocolParameters.self, from: protoData) {
            let normalized = decodedProto.normalized()
            self.protocolParameters = normalized
            if normalized != decodedProto, let reencoded = try? JSONEncoder().encode(normalized) {
                defaults.set(reencoded, forKey: "settings.protocolParameters")
            }
        } else {
            let initial = ProtocolParameters()
            if let encoded = try? JSONEncoder().encode(initial) {
                defaults.set(encoded, forKey: "settings.protocolParameters")
            }
            self.protocolParameters = initial
        }

        if let ts = defaults.object(forKey: "settings.szlmLastAcquiredAt") as? TimeInterval {
            self.szlmLastAcquiredAt = Date(timeIntervalSince1970: ts)
        } else {
            self.szlmLastAcquiredAt = nil
        }
        let attemptTimes = defaults.array(forKey: "settings.szlmAcquisitionAttempts") as? [TimeInterval] ?? []
        self.szlmAcquisitionAttempts = attemptTimes.map(Date.init(timeIntervalSince1970:))
        let initialUA = self.protocolParameters.userAgent
        Task {
            await ImagePipeline.shared.updateUserAgent(initialUA)
        }
    }

    public func syncProtocolToClient() async {
        await CoolapkClient.shared.updateParameters(protocolParameters)
        await ImagePipeline.shared.updateUserAgent(protocolParameters.userAgent)
    }

    public func addSearchHistory(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0 == trimmed }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 20 { searchHistory = Array(searchHistory.prefix(20)) }
    }

    public func removeSearchHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
    }

    public func clearSearchHistory() {
        searchHistory.removeAll()
    }

    // MARK: - SZLM Acquisition Rate Limiter

    public var szlmNextAllowedAt: Date? {
        let now = Date()
        let threshold = now.addingTimeInterval(-86400)
        let recent = szlmAcquisitionAttempts.filter { $0 > threshold }.sorted()
        var candidates: [Date] = []
        if let lastSuccess = szlmLastAcquiredAt {
            candidates.append(lastSuccess.addingTimeInterval(7 * 86400))
        }
        if let lastAttempt = recent.last {
            candidates.append(lastAttempt.addingTimeInterval(5 * 60))
        }
        if recent.count >= 3 {
            candidates.append(recent[recent.count - 3].addingTimeInterval(86400))
        }
        return candidates.filter { $0 > now }.max()
    }

    @discardableResult
    public func randomizeDeviceParameters() -> ProtocolParameters {
        var updated = protocolParameters
        let preset = CoolapkToken.randomDevicePreset(
            appVersion: updated.appVersion,
            appCode: updated.appCode,
            identifier: updated.szlmID.isEmpty ? nil : updated.szlmID
        )
        updated.deviceBrand = preset.brand
        updated.deviceModel = preset.model
        updated.sdkInt = preset.sdkInt
        updated.userAgent = preset.userAgent
        updated.deviceCode = preset.deviceCode
        updated = updated.normalized()
        protocolParameters = updated
        return updated
    }

    @discardableResult
    public func resetDeviceParametersToDefault(preserveSzlmID: Bool = true) -> ProtocolParameters {
        let sdk = Int(CoolapkToken.defaultSDKInt) ?? 35
        let build = CoolapkToken.buildID(forSDKInt: sdk)
        let keptSzlm = preserveSzlmID ? protocolParameters.szlmID : ""
        let reset = ProtocolParameters(
            appVersion: CoolapkToken.defaultAppVersion,
            appCode: CoolapkToken.defaultAppCode,
            apiVersion: CoolapkToken.defaultAPIVersion,
            sdkInt: CoolapkToken.defaultSDKInt,
            deviceBrand: CoolapkToken.defaultDeviceBrand,
            deviceModel: CoolapkToken.defaultDeviceModel,
            userAgent: CoolapkToken.defaultUserAgent(),
            deviceCode: CoolapkToken.makeDeviceCode(
                brand: CoolapkToken.defaultDeviceBrand,
                model: CoolapkToken.defaultDeviceModel,
                build: build,
                identifier: keptSzlm.isEmpty ? nil : keptSzlm
            ),
            szlmID: keptSzlm
        ).normalized()
        protocolParameters = reset
        return reset
    }

    public func applyManualSzlmID(_ rawID: String) async {
        let trimmedID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }
        var updated = protocolParameters
        updated.szlmID = trimmedID
        updated = updated.normalized()
        protocolParameters = updated
        await CoolapkClient.shared.updateParameters(updated)
        await ImagePipeline.shared.updateUserAgent(updated.userAgent)
    }

    private func persistedSzlmReportSeed() -> String {
        let key = "settings.szlmReportSeed"
        if let existing = defaults.string(forKey: key),
           existing.count == 32,
           existing.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) {
            return existing
        }
        let created = SzlmDuidClient.createSeed()
        defaults.set(created, forKey: key)
        return created
    }

    public func acquireSzlmID() async throws -> String {
        if let next = szlmNextAllowedAt {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            throw SzlmDuidError("可再次获取时间：\(formatter.string(from: next))")
        }
        let now = Date()
        let threshold = now.addingTimeInterval(-86400)
        szlmAcquisitionAttempts = szlmAcquisitionAttempts.filter { $0 > threshold } + [now]

        let seed = persistedSzlmReportSeed()
        let sdk = Int(protocolParameters.sdkInt) ?? 35
        let androidVer = CoolapkToken.androidVersion(forSDKInt: sdk)
        let mfr = CoolapkToken.manufacturer(forBrand: protocolParameters.deviceBrand)
        let acquired: String
        do {
            acquired = try await SzlmDuidClient.acquire(
                seed: seed,
                manufacturer: mfr,
                model: protocolParameters.deviceModel,
                androidVersion: androidVer,
                sdkInt: sdk,
                userAgent: protocolParameters.userAgent
            )
        } catch is CancellationError {
            szlmAcquisitionAttempts.removeAll { $0 == now }
            throw CancellationError()
        } catch let urlError as URLError where
            urlError.code == .notConnectedToInternet
            || urlError.code == .networkConnectionLost
            || urlError.code == .dataNotAllowed
            || urlError.code == .cancelled {
            szlmAcquisitionAttempts.removeAll { $0 == now }
            throw urlError
        }
        let trimmedID = acquired.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw SzlmDuidError("数盟返回了空的设备标识，请重试")
        }
        szlmLastAcquiredAt = Date()
        var updated = protocolParameters
        updated.szlmID = trimmedID
        updated = updated.normalized()
        protocolParameters = updated
        await CoolapkClient.shared.updateParameters(updated)
        return trimmedID
    }
}
