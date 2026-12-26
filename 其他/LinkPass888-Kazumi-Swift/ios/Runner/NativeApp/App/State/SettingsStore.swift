import CoreFoundation
import Foundation
import Observation
import SwiftUI

enum KazumiThemeMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum SuperResolutionMode: Int, CaseIterable, Identifiable, Sendable {
    case off = 1
    case efficiency = 2
    case quality = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: String(localized: "关闭")
        case .efficiency: String(localized: "效率档")
        case .quality: String(localized: "质量档")
        }
    }

    var shaderPaths: [String] {
        guard self != .off else { return [] }
        let names: [String] = self == .quality
            ? [
                "Anime4K_Clamp_Highlights",
                "Anime4K_Restore_CNN_VL_Compute"
            ]
            : [
                "Anime4K_Clamp_Highlights",
                "Anime4K_Restore_CNN_M_Compute",
                "Anime4K_Restore_CNN_S_Compute"
            ]
        return names.compactMap { name in
            Bundle.main.path(forResource: name, ofType: "glsl", inDirectory: "shaders")
                ?? Bundle.main.path(forResource: name, ofType: "glsl")
        }
    }

}

enum PlaybackSpeed {
    static let all: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    static func label(_ value: Double) -> String {
        String(format: "%.2fx", value)
    }

    static func buttonLabel(_ value: Double) -> String {
        abs(value - 1) < 0.001 ? String(localized: "倍速") : label(value)
    }

    static func nearest(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return all.min { abs($0 - value) < abs($1 - value) } ?? 1
    }
}

enum SettingsKey {
    static let keyPrefix = "kazumi.settings."
    static let themeMode = "themeMode"
    static let colorType = "colorType"
    static let themeColor = "themeColor"
    static let oledEnhance = "oledEnhance"
    static let selectedPluginIndex = "selectedPluginIndex"
    static let playerQuality = "playerQuality"
    static let hardwareDecoder = "hardwareDecoder"
    static let anime4kMode = "anime4kMode"
    static let autoPlayNext = "autoPlayNext"
    static let autoSkipOpEd = "autoSkipOpEd"
    static let playSpeed = "playSpeed"
    static let buttonSkipTime = "buttonSkipTime"
    static let doubleTapSkipTime = "doubleTapSkipTime"
    static let longPressSpeed = "longPressSpeed"
    static let playerAspectRatio = "playerAspectRatio"
    static let hapticFeedbackEnabled = "hapticFeedbackEnabled"
    static let showRating = "showRating"
    static let searchNSFWEnabled = "searchNSFWEnabled"
    static let timelineShowCount = "timelineShowCount"
    static let tabBarShrinkOnScroll = "tabBarShrinkOnScroll"
    static let playResume = "playResume"
    static let backgroundPlayback = "backgroundPlayback"
    static let backgroundAutoPiP = "backgroundAutoPiP"
    static let resumeOnForeground = "resumeOnForeground"
    static let brightnessVolumeGesture = "brightnessVolumeGesture"
    static let doubleTapSkipGestureEnabled = "doubleTapSkipGestureEnabled"
    static let longPressSpeedGestureEnabled = "longPressSpeedGestureEnabled"
    static let horizontalSeekGestureEnabled = "horizontalSeekGestureEnabled"
    static let doubleTapPlayPauseGestureEnabled = "doubleTapPlayPauseGestureEnabled"
    static let privateMode = "privateMode"
    static let lowMemoryPolicy = "lowMemoryPolicy"
    static let hardwareDecodeEnabled = "hardwareDecodeEnabled"
    static let hardwareDecodeMode = "hardwareDecodeMode"
    static let aniSkipLookup = "aniSkipLookup"
    static let screenshotKeywordsEnabled = "screenshotKeywordsEnabled"
    static let playerControllerLayerDisappearTime = "playerControllerLayerDisappearTime"
    static let danmakuEnabled = "danmakuEnabled"
    static let danmakuOpacity = "danmakuOpacity"
    static let danmakuFontSize = "danmakuFontSize"
    static let danmakuArea = "danmakuArea"
    static let danmakuDuration = "danmakuDuration"
    static let danmakuLineHeight = "danmakuLineHeight"
    static let danmakuFollowSpeed = "danmakuFollowSpeed"
    static let danmakuTop = "danmakuTop"
    static let danmakuBottom = "danmakuBottom"
    static let danmakuScroll = "danmakuScroll"
    static let danmakuMassive = "danmakuMassive"
    static let danmakuDeduplication = "danmakuDeduplication"
    static let danmakuBorder = "danmakuBorder"
    static let danmakuBorderSize = "danmakuBorderSize"
    static let danmakuColor = "danmakuColor"
    static let danmakuFontWeight = "danmakuFontWeight"
    static let danmakuBiliBiliSource = "danmakuBiliBiliSource"
    static let danmakuGamerSource = "danmakuGamerSource"
    static let danmakuDanDanSource = "danmakuDanDanSource"
    static let danmakuAPIURL = "danmakuAPIURL"
    static let danmakuAPIRequestHeaders = "danmakuAPIRequestHeaders"
    static let danmakuFilterRules = "danmakuFilterRules"
    static let danmakuSourcePriority = "danmakuSourcePriority"
    static let settingsBackupOmitCredentials = "settingsBackupOmitCredentials"
    static let webDAVURL = "webDAVURL"
    static let webDAVUser = "webDAVUser"
    static let webDAVPassword = "webDAVPassword"
    static let webDAVAutoSync = "webDAVAutoSync"
    static let webDAVDeviceID = "webDAVDeviceID"
    static let bangumiAccessToken = "bangumiAccessToken"
    static let bangumiUsername = "bangumiUsername"
    static let bangumiUserId = "bangumiUserId"
    static let bangumiSyncEnabled = "bangumiSyncEnabled"
    static let danmakuShieldSyncEnabled = "danmakuShieldSyncEnabled"
    static let bangumiSyncEnable = "bangumiSyncEnable"
    static let bangumiSyncPriority = "bangumiSyncPriority"
    static let bangumiImmediateSyncToastEnable = "bangumiImmediateSyncToastEnable"
    static let bangumiAutoMarkWatched = "bangumiAutoMarkWatched"
    static let bangumiProgressQueue = "bangumiProgressQueue"
    static let webDavEnable = "webDavEnable"
    static let webDavEnableHistory = "webDavEnableHistory"
    static let webDavEnableCollect = "webDavEnableCollect"
    static let webDavEnableDanmakuShield = "webDavEnableDanmakuShield"
    static let proxyEnabled = "proxyEnabled"
    static let proxyUrl = "proxyUrl"
    static let proxyConfigured = "proxyConfigured"
    static let proxyTestUrl = "proxyTestUrl"
    static let useSystemProxy = "useSystemProxy"
    static let rulesMirror = "rulesMirror"
    static let enableGitProxy = "enableGitProxy"
    static let imageAcceleration = "imageAcceleration"
    static let onboardingCompleted = "onboardingCompleted"
    static let onboardingAgreementVersion = "onboardingAgreementVersion"
    static let meteredNetworkLimit = "meteredNetworkLimit"
    static let updateNotificationEnabled = "updateNotificationEnabled"
    static let downloadParallelEpisodes = "downloadParallelEpisodes"
    static let downloadParallelSegments = "downloadParallelSegments"
    static let downloadDanmaku = "downloadDanmaku"
    static let defaultStartupPage = "defaultStartupPage"
    static let librarySort = "librarySort"
    static let enableBangumiProxy = "enableBangumiProxy"
    static let bangumiSubjectRoute = "bangumiSubjectRoute"
    static let bangumiTimelineRoute = "bangumiTimelineRoute"
    static let bangumiSearchRoute = "bangumiSearchRoute"
    static let autoUpdate = "autoUpdate"
    static let skippedAppUpdateVersion = "skippedAppUpdateVersion"
    static let checkPluginUpdateOnStartup = "checkPluginUpdateOnStartup"
    static let syncPlayEndPoint = "syncPlayEndPoint"
    static let syncPlayRoom = "syncPlayRoom"
    static let syncPlayPassword = "syncPlayPassword"
    static let syncPlayUsername = "syncPlayUsername"
    static let lastDLNAAddress = "lastDLNAAddress"
}

@MainActor
@Observable
final class SettingsStore {
    private let defaults: UserDefaults

    var themeMode: KazumiThemeMode {
        didSet {
            persist(themeMode.rawValue, SettingsKey.themeMode)
        }
    }

    var themeColor: KazumiThemeColor {
        didSet {
            persist(themeColor.id, SettingsKey.themeColor)
            KazumiThemeColor.current = themeColor
        }
    }

    var oledEnhance: Bool {
        didSet {
            persist(oledEnhance, SettingsKey.oledEnhance)
            KazumiThemeColor.oledEnhance = oledEnhance
        }
    }

    var selectedPluginIndex: Int {
        didSet { persist(selectedPluginIndex, SettingsKey.selectedPluginIndex) }
    }

    var superResolutionMode: SuperResolutionMode {
        didSet {
            persist(superResolutionMode.rawValue, SettingsKey.anime4kMode)
            superResolutionOverride = nil
        }
    }

    private var superResolutionOverride: SuperResolutionMode? = nil

    var playbackSuperResolutionMode: SuperResolutionMode {
        get { superResolutionOverride ?? superResolutionMode }
        set { superResolutionOverride = newValue }
    }

    var defaultAspectRatio: PlayerAspectRatioMode {
        didSet { persist(defaultAspectRatio.rawValue, SettingsKey.playerAspectRatio) }
    }

    var hapticFeedbackEnabled: Bool {
        didSet { persist(hapticFeedbackEnabled, SettingsKey.hapticFeedbackEnabled) }
    }

    var showRating: Bool {
        didSet { persist(showRating, SettingsKey.showRating) }
    }

    var searchNSFWEnabled: Bool {
        didSet {
            persist(searchNSFWEnabled, SettingsKey.searchNSFWEnabled)
            BangumiAPI.searchIncludesNSFW = searchNSFWEnabled
        }
    }

    var timelineShowCount: Bool {
        didSet { persist(timelineShowCount, SettingsKey.timelineShowCount) }
    }

    var tabBarShrinkOnScroll: Bool {
        didSet { persist(tabBarShrinkOnScroll, SettingsKey.tabBarShrinkOnScroll) }
    }

    var aniSkipLookup: Bool {
        didSet { persist(aniSkipLookup, SettingsKey.aniSkipLookup) }
    }

    var screenshotKeywordsEnabled: Bool {
        didSet { persist(screenshotKeywordsEnabled, SettingsKey.screenshotKeywordsEnabled) }
    }

    var danmakuEnabled: Bool {
        didSet { persist(danmakuEnabled, SettingsKey.danmakuEnabled) }
    }

    var danmakuOpacity: Double {
        didSet { persist(danmakuOpacity, SettingsKey.danmakuOpacity) }
    }

    var danmakuFontSize: Double {
        didSet { persist(danmakuFontSize, SettingsKey.danmakuFontSize) }
    }

    var danmakuArea: Double {
        didSet { persist(danmakuArea, SettingsKey.danmakuArea) }
    }

    var danmakuDuration: Double {
        didSet { persist(danmakuDuration, SettingsKey.danmakuDuration) }
    }

    var danmakuLineHeight: Double {
        didSet { persist(danmakuLineHeight, SettingsKey.danmakuLineHeight) }
    }

    var danmakuFollowSpeed: Bool {
        didSet { persist(danmakuFollowSpeed, SettingsKey.danmakuFollowSpeed) }
    }

    var danmakuTop: Bool {
        didSet { persist(danmakuTop, SettingsKey.danmakuTop) }
    }

    var danmakuBottom: Bool {
        didSet { persist(danmakuBottom, SettingsKey.danmakuBottom) }
    }

    var danmakuScroll: Bool {
        didSet { persist(danmakuScroll, SettingsKey.danmakuScroll) }
    }

    var danmakuMassive: Bool {
        didSet { persist(danmakuMassive, SettingsKey.danmakuMassive) }
    }

    var danmakuDeduplication: Bool {
        didSet { persist(danmakuDeduplication, SettingsKey.danmakuDeduplication) }
    }

    var danmakuBorder: Bool {
        didSet { persist(danmakuBorder, SettingsKey.danmakuBorder) }
    }

    var danmakuBorderSize: Double {
        didSet { persist(danmakuBorderSize, SettingsKey.danmakuBorderSize) }
    }

    var danmakuColor: Bool {
        didSet { persist(danmakuColor, SettingsKey.danmakuColor) }
    }

    var danmakuFontWeight: Int {
        didSet { persist(danmakuFontWeight, SettingsKey.danmakuFontWeight) }
    }

    var danmakuBiliBiliSource: Bool {
        didSet { persist(danmakuBiliBiliSource, SettingsKey.danmakuBiliBiliSource) }
    }

    var danmakuGamerSource: Bool {
        didSet { persist(danmakuGamerSource, SettingsKey.danmakuGamerSource) }
    }

    var danmakuDanDanSource: Bool {
        didSet { persist(danmakuDanDanSource, SettingsKey.danmakuDanDanSource) }
    }

    var danmakuAPIURL: String {
        didSet {
            persist(danmakuAPIURL, SettingsKey.danmakuAPIURL)
            syncDanDanConfiguration()
        }
    }

    var danmakuAPIRequestHeaders: String {
        didSet {
            persist(danmakuAPIRequestHeaders, SettingsKey.danmakuAPIRequestHeaders)
            syncDanDanConfiguration()
        }
    }

    var hasCustomDanmakuAPI: Bool {
        !danmakuAPIURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !danmakuAPIRequestHeaders.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var settingsBackupOmitCredentials: Bool {
        didSet {
            persist(settingsBackupOmitCredentials, SettingsKey.settingsBackupOmitCredentials)
        }
    }

    var autoPlayNext: Bool {
        didSet { persist(autoPlayNext, SettingsKey.autoPlayNext) }
    }

    var autoSkipOpEd: Bool {
        didSet { persist(autoSkipOpEd, SettingsKey.autoSkipOpEd) }
    }

    var playSpeed: Double {
        didSet { persist(playSpeed, SettingsKey.playSpeed) }
    }

    var playResume: Bool {
        didSet { persist(playResume, SettingsKey.playResume) }
    }

    var backgroundPlayback: Bool {
        didSet { persist(backgroundPlayback, SettingsKey.backgroundPlayback) }
    }

    var backgroundAutoPiP: Bool {
        didSet {
            persist(backgroundAutoPiP, SettingsKey.backgroundAutoPiP)
        }
    }

    var resumeOnForeground: Bool {
        didSet { persist(resumeOnForeground, SettingsKey.resumeOnForeground) }
    }

    var brightnessVolumeGesture: Bool {
        didSet { persist(brightnessVolumeGesture, SettingsKey.brightnessVolumeGesture) }
    }

    var doubleTapSkipGestureEnabled: Bool {
        didSet { persist(doubleTapSkipGestureEnabled, SettingsKey.doubleTapSkipGestureEnabled) }
    }

    var longPressSpeedGestureEnabled: Bool {
        didSet { persist(longPressSpeedGestureEnabled, SettingsKey.longPressSpeedGestureEnabled) }
    }

    var horizontalSeekGestureEnabled: Bool {
        didSet { persist(horizontalSeekGestureEnabled, SettingsKey.horizontalSeekGestureEnabled) }
    }

    var doubleTapPlayPauseGestureEnabled: Bool {
        didSet { persist(doubleTapPlayPauseGestureEnabled, SettingsKey.doubleTapPlayPauseGestureEnabled) }
    }

    var privateMode: Bool {
        didSet { persist(privateMode, SettingsKey.privateMode) }
    }

    var hardwareDecodeEnabled: Bool {
        didSet { persist(hardwareDecodeEnabled, SettingsKey.hardwareDecodeEnabled) }
    }

    var hardwareDecodeMode: HardwareDecodeMode {
        didSet { persist(hardwareDecodeMode.rawValue, SettingsKey.hardwareDecodeMode) }
    }

    var lowMemoryMode: LowMemoryMode {
        didSet { persist(lowMemoryMode.rawValue, SettingsKey.lowMemoryPolicy) }
    }

    var buttonSkipTime: Int {
        didSet { persist(buttonSkipTime, SettingsKey.buttonSkipTime) }
    }

    static let skipSecondTiers = [10, 15, 30, 45, 60, 75, 90]

    static func nearestSkipSecond(_ seconds: Int) -> Int {
        skipSecondTiers.min { abs($0 - seconds) < abs($1 - seconds) } ?? 15
    }

    var doubleTapSkipTime: Int {
        didSet { persist(doubleTapSkipTime, SettingsKey.doubleTapSkipTime) }
    }

    var longPressSpeed: Double {
        didSet { persist(longPressSpeed, SettingsKey.longPressSpeed) }
    }

    var playerControllerLayerDisappearTime: Int {
        didSet {
            persist(playerControllerLayerDisappearTime, SettingsKey.playerControllerLayerDisappearTime)
        }
    }

    var bangumiSyncEnabled: Bool {
        didSet {
            persist(bangumiSyncEnabled, SettingsKey.bangumiSyncEnabled)
            bangumiSyncEnable = bangumiSyncEnabled
        }
    }

    var danmakuShieldSyncEnabled: Bool {
        didSet {
            persist(danmakuShieldSyncEnabled, SettingsKey.danmakuShieldSyncEnabled)
            webDavEnableDanmakuShield = danmakuShieldSyncEnabled
        }
    }

    var bangumiSyncEnable: Bool {
        didSet { persist(bangumiSyncEnable, SettingsKey.bangumiSyncEnable) }
    }

    var bangumiSyncPriority: Int {
        didSet { persist(bangumiSyncPriority, SettingsKey.bangumiSyncPriority) }
    }

    var bangumiImmediateSyncToastEnable: Bool {
        didSet { persist(bangumiImmediateSyncToastEnable, SettingsKey.bangumiImmediateSyncToastEnable) }
    }

    var bangumiAutoMarkWatched: Bool {
        didSet { persist(bangumiAutoMarkWatched, SettingsKey.bangumiAutoMarkWatched) }
    }

    var bangumiAccessToken: String {
        didSet {
            persist(bangumiAccessToken, SettingsKey.bangumiAccessToken)
            BangumiAPI.accessToken = bangumiAccessToken
            if bangumiAccessToken != oldValue, !bangumiUserId.isEmpty {
                bangumiUserId = ""
            }
        }
    }

    var bangumiUsername: String {
        didSet { persist(bangumiUsername, SettingsKey.bangumiUsername) }
    }

    var bangumiUserId: String {
        didSet { persist(bangumiUserId, SettingsKey.bangumiUserId) }
    }

    var webDAVURL: String {
        didSet { persist(webDAVURL, SettingsKey.webDAVURL) }
    }

    var webDAVUser: String {
        didSet { persist(webDAVUser, SettingsKey.webDAVUser) }
    }

    var webDAVPassword: String {
        didSet { persist(webDAVPassword, SettingsKey.webDAVPassword) }
    }

    var webDAVDeviceID: String {
        get {
            if storedWebDAVDeviceID.isEmpty {
                storedWebDAVDeviceID = UUID().uuidString
                    .replacingOccurrences(of: "-", with: "")
                    .lowercased()
            }
            return storedWebDAVDeviceID
        }
        set { storedWebDAVDeviceID = newValue }
    }

    private var storedWebDAVDeviceID: String {
        didSet { persist(storedWebDAVDeviceID, SettingsKey.webDAVDeviceID) }
    }

    var webDAVAutoSync: Bool {
        didSet {
            persist(webDAVAutoSync, SettingsKey.webDAVAutoSync)
            webDavEnable = webDAVAutoSync
        }
    }

    var webDavEnable: Bool {
        didSet { persist(webDavEnable, SettingsKey.webDavEnable) }
    }

    var webDavEnableHistory: Bool {
        didSet { persist(webDavEnableHistory, SettingsKey.webDavEnableHistory) }
    }

    var webDavEnableCollect: Bool {
        didSet { persist(webDavEnableCollect, SettingsKey.webDavEnableCollect) }
    }

    var webDavEnableDanmakuShield: Bool {
        didSet { persist(webDavEnableDanmakuShield, SettingsKey.webDavEnableDanmakuShield) }
    }

    var proxyEnabled: Bool {
        didSet {
            persist(proxyEnabled, SettingsKey.proxyEnabled)
            syncNetworkProxyPolicy()
        }
    }

    var proxyUrl: String {
        didSet {
            persist(proxyUrl, SettingsKey.proxyUrl)
            syncNetworkProxyPolicy()
        }
    }

    var proxyConfigured: Bool {
        didSet { persist(proxyConfigured, SettingsKey.proxyConfigured) }
    }

    var proxyTestUrl: String {
        didSet { persist(proxyTestUrl, SettingsKey.proxyTestUrl) }
    }

    var playerProxyURL: String? {
        guard proxyEnabled else { return nil }
        return ProxyURL.formatted(proxyUrl)
    }

    private func syncNetworkProxyPolicy() {
        KazumiNetworkPolicy.proxyURL = proxyEnabled ? proxyUrl : ""
    }

    var useSystemProxy: Bool {
        didSet { persist(useSystemProxy, SettingsKey.useSystemProxy) }
    }

    var rulesMirror: String {
        didSet {
            persist(rulesMirror, SettingsKey.rulesMirror)
            let selected = RulesMirror(rawValue: rulesMirror) ?? .ghProxy
            RulesRepoClient.mirror.withLock { $0 = selected }
        }
    }

    var imageAcceleration: String {
        didSet {
            persist(imageAcceleration, SettingsKey.imageAcceleration)
            KazumiNetworkPolicy.imageAcceleration = ImageAcceleration(rawValue: imageAcceleration) ?? .direct
        }
    }

    var meteredNetworkLimit: Bool {
        didSet { persist(meteredNetworkLimit, SettingsKey.meteredNetworkLimit) }
    }

    var onboardingCompleted: Bool {
        didSet { persist(onboardingCompleted, SettingsKey.onboardingCompleted) }
    }

    var onboardingAgreementVersion: Int {
        didSet { persist(onboardingAgreementVersion, SettingsKey.onboardingAgreementVersion) }
    }

    var updateNotificationEnabled: Bool {
        didSet { persist(updateNotificationEnabled, SettingsKey.updateNotificationEnabled) }
    }

    var downloadParallelEpisodes: Int {
        didSet { persist(downloadParallelEpisodes, SettingsKey.downloadParallelEpisodes) }
    }

    var downloadParallelSegments: Int {
        didSet { persist(downloadParallelSegments, SettingsKey.downloadParallelSegments) }
    }

    var downloadDanmaku: Bool {
        didSet { persist(downloadDanmaku, SettingsKey.downloadDanmaku) }
    }

    var defaultStartupPage: String {
        didSet { persist(defaultStartupPage, SettingsKey.defaultStartupPage) }
    }

    var librarySort: String {
        didSet { persist(librarySort, SettingsKey.librarySort) }
    }

    var bangumiSubjectRoute: BangumiRoute {
        didSet {
            persist(bangumiSubjectRoute.rawValue, SettingsKey.bangumiSubjectRoute)
            syncBangumiRoutes()
        }
    }

    var bangumiTimelineRoute: BangumiRoute {
        didSet {
            persist(bangumiTimelineRoute.rawValue, SettingsKey.bangumiTimelineRoute)
            syncBangumiRoutes()
        }
    }

    var bangumiSearchRoute: BangumiRoute {
        didSet {
            persist(bangumiSearchRoute.rawValue, SettingsKey.bangumiSearchRoute)
            syncBangumiRoutes()
        }
    }

    private func syncBangumiRoutes() {
        BangumiAcceleration.routes = BangumiAccelerationRoutes(
            subject: bangumiSubjectRoute,
            timeline: bangumiTimelineRoute,
            search: bangumiSearchRoute
        )
    }

    var autoUpdateCheck: Bool {
        didSet { persist(autoUpdateCheck, SettingsKey.autoUpdate) }
    }

    var skippedAppUpdateVersion: String {
        didSet { persist(skippedAppUpdateVersion, SettingsKey.skippedAppUpdateVersion) }
    }

    var checkPluginUpdateOnStartup: Bool {
        didSet { persist(checkPluginUpdateOnStartup, SettingsKey.checkPluginUpdateOnStartup) }
    }

    var syncPlayEndPoint: String {
        didSet { persist(syncPlayEndPoint, SettingsKey.syncPlayEndPoint) }
    }

    var syncPlayRoom: String {
        didSet { persist(syncPlayRoom, SettingsKey.syncPlayRoom) }
    }

    var syncPlayPassword: String {
        didSet { persist(syncPlayPassword, SettingsKey.syncPlayPassword) }
    }

    var syncPlayUsername: String {
        didSet { persist(syncPlayUsername, SettingsKey.syncPlayUsername) }
    }

    var lastDLNAAddress: String {
        didSet { persist(lastDLNAAddress, SettingsKey.lastDLNAAddress) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateLegacySetting(defaults, from: SettingsKey.bangumiSyncEnabled, to: SettingsKey.bangumiSyncEnable)
        Self.migrateLegacySetting(defaults, from: SettingsKey.webDAVAutoSync, to: SettingsKey.webDavEnable)
        Self.migrateLegacySetting(
            defaults,
            from: SettingsKey.danmakuShieldSyncEnabled,
            to: SettingsKey.webDavEnableDanmakuShield
        )
        let storedThemeMode = defaults.object(
            forKey: SettingsKey.keyPrefix + SettingsKey.themeMode
        ) as? String
        let resolvedThemeMode = storedThemeMode
            .flatMap { KazumiThemeMode(rawValue: $0) } ?? .system
        themeMode = resolvedThemeMode
        let storedThemeColor = defaults.object(forKey: SettingsKey.keyPrefix + SettingsKey.themeColor) as? String
        let resolvedThemeColor = KazumiThemeColor.named(storedThemeColor ?? KazumiThemeColor.standard.id)
        themeColor = resolvedThemeColor
        let resolvedOLEDEnhance = Self.read(defaults, SettingsKey.oledEnhance, false)
        oledEnhance = resolvedOLEDEnhance
        KazumiThemeColor.current = resolvedThemeColor
        KazumiThemeColor.oledEnhance = resolvedOLEDEnhance
        selectedPluginIndex = Self.read(defaults, SettingsKey.selectedPluginIndex, 0)
        superResolutionMode = SuperResolutionMode(
            rawValue: Self.read(defaults, SettingsKey.anime4kMode, 1)
        ) ?? .off
        defaultAspectRatio = PlayerAspectRatioMode(
            rawValue: Self.read(defaults, SettingsKey.playerAspectRatio, "automatic")
        ) ?? .automatic
        hapticFeedbackEnabled = Self.read(defaults, SettingsKey.hapticFeedbackEnabled, true)
        showRating = Self.read(defaults, SettingsKey.showRating, true)
        searchNSFWEnabled = Self.read(defaults, SettingsKey.searchNSFWEnabled, false)
        timelineShowCount = Self.read(defaults, SettingsKey.timelineShowCount, false)
        tabBarShrinkOnScroll = Self.read(defaults, SettingsKey.tabBarShrinkOnScroll, true)
        aniSkipLookup = Self.read(defaults, SettingsKey.aniSkipLookup, true)
        screenshotKeywordsEnabled = Self.read(defaults, SettingsKey.screenshotKeywordsEnabled, true)
        danmakuEnabled = Self.read(defaults, SettingsKey.danmakuEnabled, true)
        danmakuOpacity = Self.read(defaults, SettingsKey.danmakuOpacity, 1.0)
        danmakuFontSize = Self.read(defaults, SettingsKey.danmakuFontSize, 20.0)
        danmakuArea = Self.read(defaults, SettingsKey.danmakuArea, 0.5)
        danmakuDuration = min(16, max(2, Self.read(defaults, SettingsKey.danmakuDuration, 8.0)))
        danmakuLineHeight = min(3, max(0, Self.read(defaults, SettingsKey.danmakuLineHeight, 1.6)))
        danmakuFollowSpeed = Self.read(defaults, SettingsKey.danmakuFollowSpeed, true)
        danmakuTop = Self.read(defaults, SettingsKey.danmakuTop, true)
        danmakuBottom = Self.read(defaults, SettingsKey.danmakuBottom, false)
        danmakuScroll = Self.read(defaults, SettingsKey.danmakuScroll, true)
        danmakuMassive = Self.read(defaults, SettingsKey.danmakuMassive, false)
        danmakuDeduplication = Self.read(defaults, SettingsKey.danmakuDeduplication, false)
        danmakuBorder = Self.read(defaults, SettingsKey.danmakuBorder, true)
        danmakuBorderSize = min(3, max(0.1, Self.read(defaults, SettingsKey.danmakuBorderSize, 1.5)))
        danmakuColor = Self.read(defaults, SettingsKey.danmakuColor, true)
        danmakuFontWeight = min(9, max(1, Self.read(defaults, SettingsKey.danmakuFontWeight, 4)))
        danmakuBiliBiliSource = Self.read(defaults, SettingsKey.danmakuBiliBiliSource, true)
        danmakuGamerSource = Self.read(defaults, SettingsKey.danmakuGamerSource, true)
        danmakuDanDanSource = Self.read(defaults, SettingsKey.danmakuDanDanSource, true)
        danmakuAPIURL = Self.read(defaults, SettingsKey.danmakuAPIURL, "")
        danmakuAPIRequestHeaders = Self.read(
            defaults,
            SettingsKey.danmakuAPIRequestHeaders,
            ""
        )
        settingsBackupOmitCredentials = Self.read(
            defaults,
            SettingsKey.settingsBackupOmitCredentials,
            false
        )
        autoPlayNext = Self.read(defaults, SettingsKey.autoPlayNext, true)
        autoSkipOpEd = Self.read(defaults, SettingsKey.autoSkipOpEd, false)
        playSpeed = PlaybackSpeed.nearest(Self.read(defaults, SettingsKey.playSpeed, 1.0))
        playResume = Self.read(defaults, SettingsKey.playResume, true)
        backgroundPlayback = Self.read(defaults, SettingsKey.backgroundPlayback, false)
        let resolvedAutoPiP = Self.read(defaults, SettingsKey.backgroundAutoPiP, false)
        backgroundAutoPiP = resolvedAutoPiP
        resumeOnForeground = Self.read(defaults, SettingsKey.resumeOnForeground, true)
        brightnessVolumeGesture = Self.read(defaults, SettingsKey.brightnessVolumeGesture, true)
        doubleTapSkipGestureEnabled = Self.read(defaults, SettingsKey.doubleTapSkipGestureEnabled, true)
        longPressSpeedGestureEnabled = Self.read(defaults, SettingsKey.longPressSpeedGestureEnabled, true)
        horizontalSeekGestureEnabled = Self.read(defaults, SettingsKey.horizontalSeekGestureEnabled, true)
        doubleTapPlayPauseGestureEnabled = Self.read(defaults, SettingsKey.doubleTapPlayPauseGestureEnabled, true)
        privateMode = Self.read(defaults, SettingsKey.privateMode, false)
        hardwareDecodeEnabled = Self.read(defaults, SettingsKey.hardwareDecodeEnabled, true)
        let savedHWDecMode = HardwareDecodeMode(
            rawValue: Self.read(defaults, SettingsKey.hardwareDecodeMode, HardwareDecodeMode.videotoolbox.rawValue)
        ) ?? .videotoolbox
        hardwareDecodeMode = savedHWDecMode
        lowMemoryMode = LowMemoryMode(
            rawValue: Self.read(defaults, SettingsKey.lowMemoryPolicy, LowMemoryMode.auto.rawValue)
        ) ?? .auto
        buttonSkipTime = max(1, Self.read(defaults, SettingsKey.buttonSkipTime, 80))
        doubleTapSkipTime = Self.nearestSkipSecond(
            max(1, Self.read(defaults, SettingsKey.doubleTapSkipTime, 15))
        )
        longPressSpeed = PlaybackSpeed.nearest(Self.read(defaults, SettingsKey.longPressSpeed, 2.0))
        playerControllerLayerDisappearTime = min(
            10_000,
            max(1_000, Self.read(defaults, SettingsKey.playerControllerLayerDisappearTime, 4000))
        )
        bangumiSyncEnabled = Self.read(defaults, SettingsKey.bangumiSyncEnabled, false)
        danmakuShieldSyncEnabled = Self.read(defaults, SettingsKey.danmakuShieldSyncEnabled, false)
        bangumiSyncEnable = Self.read(defaults, SettingsKey.bangumiSyncEnable, false)
        bangumiSyncPriority = Self.read(defaults, SettingsKey.bangumiSyncPriority, BangumiSyncPriority.bangumiFirst.rawValue)
        bangumiImmediateSyncToastEnable = Self.read(
            defaults,
            SettingsKey.bangumiImmediateSyncToastEnable,
            true
        )
        bangumiAutoMarkWatched = Self.read(defaults, SettingsKey.bangumiAutoMarkWatched, false)
        bangumiAccessToken = Self.read(defaults, SettingsKey.bangumiAccessToken, "")
        bangumiUsername = Self.read(defaults, SettingsKey.bangumiUsername, "")
        bangumiUserId = Self.read(defaults, SettingsKey.bangumiUserId, "")
        webDAVURL = Self.read(defaults, SettingsKey.webDAVURL, "")
        webDAVUser = Self.read(defaults, SettingsKey.webDAVUser, "")
        webDAVPassword = Self.read(defaults, SettingsKey.webDAVPassword, "")
        webDAVAutoSync = Self.read(defaults, SettingsKey.webDAVAutoSync, false)
        storedWebDAVDeviceID = Self.read(defaults, SettingsKey.webDAVDeviceID, "")
        webDavEnable = Self.read(defaults, SettingsKey.webDavEnable, false)
        webDavEnableHistory = Self.read(defaults, SettingsKey.webDavEnableHistory, false)
        webDavEnableCollect = Self.read(defaults, SettingsKey.webDavEnableCollect, false)
        webDavEnableDanmakuShield = Self.read(defaults, SettingsKey.webDavEnableDanmakuShield, false)
        proxyEnabled = Self.read(defaults, SettingsKey.proxyEnabled, false)
        useSystemProxy = Self.read(defaults, SettingsKey.useSystemProxy, false)
        proxyUrl = Self.read(defaults, SettingsKey.proxyUrl, "")
        proxyConfigured = Self.read(defaults, SettingsKey.proxyConfigured, false)
        proxyTestUrl = Self.read(defaults, SettingsKey.proxyTestUrl, "")
        if let storedMirror: String = Self.read(defaults, SettingsKey.rulesMirror, ""),
           !storedMirror.isEmpty,
           RulesMirror(rawValue: storedMirror) != nil {
            rulesMirror = storedMirror
        } else if let legacyFlag: Bool = Self.read(defaults, SettingsKey.enableGitProxy, nil) {
            rulesMirror = (legacyFlag ? RulesMirror.ghProxy : RulesMirror.direct).rawValue
        } else {
            rulesMirror = RulesMirror.ghProxy.rawValue
        }
        onboardingCompleted = Self.read(defaults, SettingsKey.onboardingCompleted, false)
        onboardingAgreementVersion = Self.read(defaults, SettingsKey.onboardingAgreementVersion, 0)
        imageAcceleration = Self.read(defaults, SettingsKey.imageAcceleration, ImageAcceleration.mirror.rawValue)
        meteredNetworkLimit = Self.read(defaults, SettingsKey.meteredNetworkLimit, false)
        updateNotificationEnabled = Self.read(defaults, SettingsKey.updateNotificationEnabled, false)
        downloadParallelEpisodes = Self.read(defaults, SettingsKey.downloadParallelEpisodes, 2)
        downloadParallelSegments = min(
            10,
            max(1, Self.read(defaults, SettingsKey.downloadParallelSegments, 3))
        )
        downloadDanmaku = Self.read(defaults, SettingsKey.downloadDanmaku, true)
        defaultStartupPage = Self.read(defaults, SettingsKey.defaultStartupPage, "/tab/popular/")
        librarySort = Self.read(defaults, SettingsKey.librarySort, "updateTime")
        let legacyRoutes = BangumiAccelerationRoutes.migrated(
            legacyMirrorEnabled: Self.read(defaults, SettingsKey.enableBangumiProxy, true)
        )
        bangumiSubjectRoute = Self.readRoute(
            defaults, SettingsKey.bangumiSubjectRoute,
            service: .subject, fallback: legacyRoutes.subject
        )
        bangumiTimelineRoute = Self.readRoute(
            defaults, SettingsKey.bangumiTimelineRoute,
            service: .timeline, fallback: legacyRoutes.timeline
        )
        bangumiSearchRoute = Self.readRoute(
            defaults, SettingsKey.bangumiSearchRoute,
            service: .search, fallback: legacyRoutes.search
        )
        autoUpdateCheck = Self.read(defaults, SettingsKey.autoUpdate, true)
        skippedAppUpdateVersion = Self.read(defaults, SettingsKey.skippedAppUpdateVersion, "")
        checkPluginUpdateOnStartup = Self.read(defaults, SettingsKey.checkPluginUpdateOnStartup, true)
        syncPlayEndPoint = Self.read(defaults, SettingsKey.syncPlayEndPoint, "publicserver.syncplay.pl:8999")
        syncPlayRoom = Self.read(defaults, SettingsKey.syncPlayRoom, "")
        syncPlayPassword = Self.read(defaults, SettingsKey.syncPlayPassword, "")
        syncPlayUsername = Self.read(defaults, SettingsKey.syncPlayUsername, "")
        lastDLNAAddress = Self.read(defaults, SettingsKey.lastDLNAAddress, "")
        syncBangumiRoutes()
        let selectedMirror = RulesMirror(rawValue: rulesMirror) ?? .ghProxy
        RulesRepoClient.mirror.withLock { $0 = selectedMirror }
        KazumiNetworkPolicy.imageAcceleration =
            ImageAcceleration(rawValue: imageAcceleration) ?? .direct
        syncNetworkProxyPolicy()
        syncDanDanConfiguration()
        BangumiAPI.accessToken = bangumiAccessToken
        BangumiAPI.searchIncludesNSFW = searchNSFWEnabled
    }

    func resetPlayerSettings() {
        autoPlayNext = true
        playResume = true
        backgroundPlayback = false
        backgroundAutoPiP = false
        resumeOnForeground = true
        brightnessVolumeGesture = true
        doubleTapSkipGestureEnabled = true
        longPressSpeedGestureEnabled = true
        horizontalSeekGestureEnabled = true
        doubleTapPlayPauseGestureEnabled = true
        privateMode = false
        hardwareDecodeEnabled = true
        hardwareDecodeMode = .videotoolbox
        lowMemoryMode = .auto
        playSpeed = 1.0
        buttonSkipTime = 80
        doubleTapSkipTime = 15
        longPressSpeed = 2.0
        playerControllerLayerDisappearTime = 4000
        superResolutionMode = .off
        defaultAspectRatio = .automatic
        screenshotKeywordsEnabled = true
    }

    func resetDanmakuSettings() {
        danmakuEnabled = true
        danmakuFontSize = 20
        danmakuOpacity = 1.0
        danmakuArea = 0.5
        danmakuDuration = 8
        danmakuLineHeight = 1.6
        danmakuFollowSpeed = true
        danmakuTop = true
        danmakuBottom = false
        danmakuScroll = true
        danmakuMassive = false
        danmakuDeduplication = false
        danmakuBorder = true
        danmakuBorderSize = 1.5
        danmakuColor = true
        danmakuFontWeight = 4
        danmakuBiliBiliSource = true
        danmakuGamerSource = true
        danmakuDanDanSource = true
    }

    private func persist(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: SettingsKey.keyPrefix + key)
    }

    private func syncDanDanConfiguration() {
        DanDanRuntimeConfiguration.apply(
            baseURL: danmakuAPIURL,
            requestHeaders: (try? DanDanRequestHeaders.parse(danmakuAPIRequestHeaders)) ?? [:]
        )
    }

    // MARK: - 原始快照（设置备份用）

    var bangumiProgressQueue: String {
        get { defaults.string(forKey: SettingsKey.keyPrefix + SettingsKey.bangumiProgressQueue) ?? "" }
        set { defaults.set(newValue, forKey: SettingsKey.keyPrefix + SettingsKey.bangumiProgressQueue) }
    }

    private var danmakuFilterRulesRevision: Int = 0
    @ObservationIgnored private var cachedDanmakuFilterRulesText: String?
    @ObservationIgnored private var cachedDanmakuFilterRules: [String] = []

    var danmakuFilterRulesText: String {
        get {
            _ = danmakuFilterRulesRevision
            return defaults.string(forKey: SettingsKey.keyPrefix + SettingsKey.danmakuFilterRules) ?? ""
        }
        set {
            defaults.set(newValue, forKey: SettingsKey.keyPrefix + SettingsKey.danmakuFilterRules)
            cachedDanmakuFilterRulesText = nil
            danmakuFilterRulesRevision &+= 1
            NotificationCenter.default.post(name: .kazumiDanmakuRulesChanged, object: nil)
        }
    }

    var danmakuFilterRules: [String] {
        let text = danmakuFilterRulesText
        if cachedDanmakuFilterRulesText == text {
            return cachedDanmakuFilterRules
        }
        let parsed = text
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        cachedDanmakuFilterRulesText = text
        cachedDanmakuFilterRules = parsed
        return parsed
    }

    func rawSettingsSnapshot() -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            guard key.hasPrefix(SettingsKey.keyPrefix) else { continue }
            let name = String(key.dropFirst(SettingsKey.keyPrefix.count))
            guard let json = Self.jsonValue(fromStored: value) else { continue }
            result[name] = json
        }
        return result
    }

    @discardableResult
    func persistRawSetting(_ value: JSONValue, forKey key: String) -> Bool {
        guard let stored = Self.storedValue(from: value) else { return false }
        defaults.set(stored, forKey: SettingsKey.keyPrefix + key)
        if key == SettingsKey.danmakuFilterRules {
            cachedDanmakuFilterRulesText = nil
            danmakuFilterRulesRevision &+= 1
        }
        return true
    }

    private static func jsonValue(fromStored value: Any) -> JSONValue? {
        switch value {
        case let string as String:
            return .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let doubleValue = number.doubleValue
            if doubleValue == doubleValue.rounded(),
               doubleValue <= Double(Int.max),
               doubleValue >= Double(Int.min) {
                return .int(number.intValue)
            }
            return .double(doubleValue)
        case let array as [Any]:
            var strings: [String] = []
            for item in array {
                guard let text = item as? String else { return nil }
                strings.append(text)
            }
            return .array(strings.map(JSONValue.string))
        default:
            return nil
        }
    }

    private static func storedValue(from value: JSONValue) -> Any? {
        switch value {
        case .null, .object:
            return nil
        case .bool(let flag):
            return flag
        case .int(let number):
            return number
        case .double(let number):
            return number
        case .string(let text):
            return text
        case .array(let items):
            let strings: [String] = items.compactMap { item in
                if case .string(let text) = item { return text }
                return nil
            }
            guard strings.count == items.count else { return nil }
            return strings
        }
    }

    private static func read<Value>(_ defaults: UserDefaults, _ key: String, _ fallback: Value) -> Value {
        defaults.object(forKey: SettingsKey.keyPrefix + key) as? Value ?? fallback
    }

    private static func readRoute(
        _ defaults: UserDefaults,
        _ key: String,
        service: BangumiServiceClass,
        fallback: BangumiRoute
    ) -> BangumiRoute {
        guard let raw: String = read(defaults, key, ""),
              let route = BangumiRoute(rawValue: raw),
              service.routes.contains(route)
        else { return fallback }
        return route
    }

    private static func migrateLegacySetting(
        _ defaults: UserDefaults,
        from oldKey: String,
        to newKey: String
    ) {
        let newFullKey = SettingsKey.keyPrefix + newKey
        guard defaults.object(forKey: newFullKey) == nil,
              let legacyValue = defaults.object(forKey: SettingsKey.keyPrefix + oldKey) else {
            return
        }
        defaults.set(legacyValue, forKey: newFullKey)
    }
}
