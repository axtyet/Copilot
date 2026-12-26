import Foundation

extension SettingsStore {
    private static let legacyKeys: [String: String] = [
        SettingsKey.webDAVURL: "webDavURL",
        SettingsKey.webDAVUser: "webDavUsername",
        SettingsKey.webDAVPassword: "webDavPasswd",
        SettingsKey.webDAVAutoSync: SettingsKey.webDavEnable,
        SettingsKey.bangumiSyncEnabled: SettingsKey.bangumiSyncEnable,
        SettingsKey.danmakuEnabled: "danmakuEnabledByDefault",
        SettingsKey.playSpeed: "defaultPlaySpeed",
        SettingsKey.playResume: "playResume",
        SettingsKey.backgroundPlayback: "backgroundPlayback",
        SettingsKey.brightnessVolumeGesture: "brightnessVolumeGesture",
        SettingsKey.privateMode: "privateMode",
        SettingsKey.buttonSkipTime: "buttonSkipTime",
        SettingsKey.playerControllerLayerDisappearTime: "playerControllerLayerDisappearTime",
        SettingsKey.proxyEnabled: "proxyEnable",
        SettingsKey.proxyUrl: "proxyUrl",
        SettingsKey.proxyConfigured: "proxyConfigured",
        SettingsKey.proxyTestUrl: "proxyTestUrl",
        SettingsKey.updateNotificationEnabled: "bangumiUpdateNotifyEnable",
        SettingsKey.anime4kMode: "defaultSuperResolutionType",
        SettingsKey.danmakuShieldSyncEnabled: SettingsKey.webDavEnableDanmakuShield,
    ]

    private static func backupKey(_ localKey: String) -> String {
        legacyKeys[localKey] ?? localKey
    }


    private static let excludedKeys: Set<String> = [
        "historySyncDeviceId",
        "historySyncSequence",
        "historySyncSnapshotInitialized",
        "danmakuShieldSyncDeviceId",
        "danmakuShieldSyncState",
        "danmakuShieldSyncCorruptState",
        "bangumiProgressQueue",
        "bangumiUsername",
        "bangumiUserId",
        "proxyConfigured",
        SettingsKey.settingsBackupOmitCredentials,
        "downloadDirectory",
        "downloadDirectoryBookmark",
        "onboardingCompleted",
        "onboardingAgreementVersion",
        "shortcutDialogShown",
        SettingsKey.skippedAppUpdateVersion,
        SettingsKey.enableBangumiProxy,
    ]

    private static let excludedPrefixes = [
        "shortcut_",
        "danmakuSearchHistory_",
    ]

    private static func isExcludedKey(_ key: String) -> Bool {
        excludedKeys.contains(key) || excludedPrefixes.contains { key.hasPrefix($0) }
    }

    private static let consumedKeys: Set<String> = {
        var keys: Set<String> = [
            SettingsKey.themeMode,
            SettingsKey.themeColor,
            SettingsKey.oledEnhance,
            SettingsKey.autoPlayNext,
            SettingsKey.autoSkipOpEd,
            SettingsKey.screenshotKeywordsEnabled,
            SettingsKey.playResume,
            SettingsKey.backgroundPlayback,
            SettingsKey.backgroundAutoPiP,
            SettingsKey.resumeOnForeground,
            SettingsKey.brightnessVolumeGesture,
            SettingsKey.doubleTapSkipGestureEnabled,
            SettingsKey.longPressSpeedGestureEnabled,
            SettingsKey.horizontalSeekGestureEnabled,
            SettingsKey.doubleTapPlayPauseGestureEnabled,
            SettingsKey.privateMode,
            SettingsKey.buttonSkipTime,
            SettingsKey.doubleTapSkipTime,
            SettingsKey.longPressSpeed,
            SettingsKey.playerAspectRatio,
            SettingsKey.hapticFeedbackEnabled,
            SettingsKey.showRating,
            SettingsKey.searchNSFWEnabled,
            SettingsKey.tabBarShrinkOnScroll,
            SettingsKey.playerControllerLayerDisappearTime,
            SettingsKey.danmakuOpacity,
            SettingsKey.danmakuFontSize,
            SettingsKey.danmakuArea,
            SettingsKey.danmakuDuration,
            SettingsKey.danmakuLineHeight,
            SettingsKey.danmakuFollowSpeed,
            SettingsKey.danmakuTop,
            SettingsKey.danmakuBottom,
            SettingsKey.danmakuScroll,
            SettingsKey.danmakuMassive,
            SettingsKey.danmakuDeduplication,
            SettingsKey.danmakuBorder,
            SettingsKey.danmakuBorderSize,
            SettingsKey.danmakuColor,
            SettingsKey.danmakuFontWeight,
            SettingsKey.danmakuBiliBiliSource,
            SettingsKey.danmakuGamerSource,
            SettingsKey.danmakuDanDanSource,
            SettingsKey.hardwareDecodeEnabled,
            SettingsKey.hardwareDecodeMode,
            SettingsKey.lowMemoryPolicy,
            SettingsKey.aniSkipLookup,
            SettingsKey.danmakuAPIURL,
            SettingsKey.danmakuAPIRequestHeaders,
            SettingsKey.downloadParallelEpisodes,
            SettingsKey.downloadDanmaku,
            SettingsKey.defaultStartupPage,
            SettingsKey.enableBangumiProxy,
            SettingsKey.bangumiSubjectRoute,
            SettingsKey.bangumiTimelineRoute,
            SettingsKey.bangumiSearchRoute,
            SettingsKey.rulesMirror,
            SettingsKey.useSystemProxy,
            SettingsKey.imageAcceleration,
            SettingsKey.selectedPluginIndex,
            SettingsKey.autoUpdate,
            SettingsKey.checkPluginUpdateOnStartup,
            SettingsKey.meteredNetworkLimit,
            SettingsKey.updateNotificationEnabled,
            SettingsKey.bangumiAccessToken,
            SettingsKey.bangumiUsername,
            SettingsKey.proxyUrl,
            SettingsKey.proxyConfigured,
            SettingsKey.proxyTestUrl,
            SettingsKey.bangumiSyncEnable,
            SettingsKey.bangumiSyncPriority,
            SettingsKey.bangumiImmediateSyncToastEnable,
            SettingsKey.bangumiAutoMarkWatched,
            SettingsKey.webDavEnable,
            SettingsKey.webDavEnableHistory,
            SettingsKey.webDavEnableCollect,
            SettingsKey.webDavEnableDanmakuShield,
            SettingsKey.lastDLNAAddress,
            SettingsKey.syncPlayEndPoint,
            SettingsKey.syncPlayRoom,
            SettingsKey.syncPlayPassword,
            SettingsKey.syncPlayUsername,
        ]
        for (local, legacy) in legacyKeys {
            keys.insert(local)
            keys.insert(legacy)
        }
        return keys
    }()

    private func propertySnapshot(omitCredentials: Bool) -> [(String, JSONValue)] {
        var pairs: [(String, JSONValue)] = [
            (SettingsKey.themeMode, .string(themeMode.rawValue)),
            (SettingsKey.themeColor, .string(Self.backupThemeColorValue(themeColor))),
            (SettingsKey.oledEnhance, .bool(oledEnhance)),
            (SettingsKey.autoPlayNext, .bool(autoPlayNext)),
            (SettingsKey.autoSkipOpEd, .bool(autoSkipOpEd)),
            (SettingsKey.screenshotKeywordsEnabled, .bool(screenshotKeywordsEnabled)),
            (SettingsKey.anime4kMode, .int(superResolutionMode.rawValue)),
            (SettingsKey.playSpeed, .double(playSpeed)),
            (SettingsKey.playResume, .bool(playResume)),
            (SettingsKey.backgroundPlayback, .bool(backgroundPlayback)),
            (SettingsKey.backgroundAutoPiP, .bool(backgroundAutoPiP)),
            (SettingsKey.resumeOnForeground, .bool(resumeOnForeground)),
            (SettingsKey.brightnessVolumeGesture, .bool(brightnessVolumeGesture)),
            (SettingsKey.doubleTapSkipGestureEnabled, .bool(doubleTapSkipGestureEnabled)),
            (SettingsKey.longPressSpeedGestureEnabled, .bool(longPressSpeedGestureEnabled)),
            (SettingsKey.horizontalSeekGestureEnabled, .bool(horizontalSeekGestureEnabled)),
            (SettingsKey.doubleTapPlayPauseGestureEnabled, .bool(doubleTapPlayPauseGestureEnabled)),
            (SettingsKey.privateMode, .bool(privateMode)),
            (SettingsKey.buttonSkipTime, .int(buttonSkipTime)),
            (SettingsKey.doubleTapSkipTime, .int(doubleTapSkipTime)),
            (SettingsKey.longPressSpeed, .double(longPressSpeed)),
            (SettingsKey.playerAspectRatio, .string(defaultAspectRatio.rawValue)),
            (SettingsKey.hapticFeedbackEnabled, .bool(hapticFeedbackEnabled)),
            (SettingsKey.showRating, .bool(showRating)),
            (SettingsKey.searchNSFWEnabled, .bool(searchNSFWEnabled)),
            (SettingsKey.tabBarShrinkOnScroll, .bool(tabBarShrinkOnScroll)),
            (SettingsKey.playerControllerLayerDisappearTime, .int(playerControllerLayerDisappearTime)),
            (SettingsKey.danmakuEnabled, .bool(danmakuEnabled)),
            (SettingsKey.danmakuOpacity, .double(danmakuOpacity)),
            (SettingsKey.danmakuFontSize, .double(danmakuFontSize)),
            (SettingsKey.danmakuArea, .double(danmakuArea)),
            (SettingsKey.downloadParallelEpisodes, .int(downloadParallelEpisodes)),
            (SettingsKey.downloadDanmaku, .bool(downloadDanmaku)),
            (SettingsKey.defaultStartupPage, .string(defaultStartupPage)),
            (SettingsKey.bangumiSubjectRoute, .string(bangumiSubjectRoute.rawValue)),
            (SettingsKey.bangumiTimelineRoute, .string(bangumiTimelineRoute.rawValue)),
            (SettingsKey.bangumiSearchRoute, .string(bangumiSearchRoute.rawValue)),
            (SettingsKey.meteredNetworkLimit, .bool(meteredNetworkLimit)),
            (SettingsKey.updateNotificationEnabled, .bool(updateNotificationEnabled)),
            (SettingsKey.selectedPluginIndex, .int(selectedPluginIndex)),
            (SettingsKey.autoUpdate, .bool(autoUpdateCheck)),
            (SettingsKey.checkPluginUpdateOnStartup, .bool(checkPluginUpdateOnStartup)),
            (SettingsKey.bangumiSyncEnable, .bool(bangumiSyncEnable)),
            (SettingsKey.bangumiSyncPriority, .int(bangumiSyncPriority)),
            (SettingsKey.bangumiImmediateSyncToastEnable, .bool(bangumiImmediateSyncToastEnable)),
            (SettingsKey.bangumiAutoMarkWatched, .bool(bangumiAutoMarkWatched)),
            (SettingsKey.webDavEnable, .bool(webDavEnable)),
            (SettingsKey.webDavEnableHistory, .bool(webDavEnableHistory)),
            (SettingsKey.webDavEnableCollect, .bool(webDavEnableCollect)),
            (SettingsKey.webDavEnableDanmakuShield, .bool(webDavEnableDanmakuShield)),
            (SettingsKey.proxyEnabled, .bool(proxyEnabled)),
            (SettingsKey.lastDLNAAddress, .string(lastDLNAAddress)),
            (SettingsKey.syncPlayEndPoint, .string(syncPlayEndPoint)),
            (SettingsKey.syncPlayRoom, .string(syncPlayRoom)),
            (SettingsKey.syncPlayUsername, .string(syncPlayUsername)),
        ]
        if !omitCredentials {
            pairs += [
                (SettingsKey.syncPlayPassword, .string(syncPlayPassword)),
                (SettingsKey.webDAVURL, .string(webDAVURL)),
                (SettingsKey.webDAVUser, .string(webDAVUser)),
                (SettingsKey.webDAVPassword, .string(webDAVPassword)),
                (SettingsKey.bangumiAccessToken, .string(bangumiAccessToken)),
                (SettingsKey.bangumiUsername, .string(bangumiUsername)),
                (SettingsKey.proxyUrl, .string(proxyUrl)),
                (SettingsKey.proxyTestUrl, .string(proxyTestUrl)),
                (SettingsKey.danmakuAPIURL, .string(danmakuAPIURL)),
                (
                    SettingsKey.danmakuAPIRequestHeaders,
                    .string(danmakuAPIRequestHeaders)
                ),
            ]
        }
        return pairs
    }

    private static func backupThemeColorValue(_ theme: KazumiThemeColor) -> String {
        theme.id == KazumiThemeColor.standard.id
            ? "default"
            : String(format: "%08x", theme.seed)
    }

    func backupSnapshot(omitCredentials: Bool) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for (localKey, value) in rawSettingsSnapshot() {
            let key = Self.backupKey(localKey)
            guard !Self.isExcludedKey(key) else { continue }
            if omitCredentials, SettingsBackup.credentialKeys.contains(key) { continue }
            result[key] = value
        }
        for (localKey, value) in propertySnapshot(omitCredentials: omitCredentials) {
            let key = Self.backupKey(localKey)
            guard !Self.isExcludedKey(key) else { continue }
            result[key] = value
        }
        return result
    }

    private func restoredRoute(
        _ raw: String?,
        service: BangumiServiceClass
    ) -> BangumiRoute? {
        guard let raw, let route = BangumiRoute(rawValue: raw),
              service.routes.contains(route)
        else { return nil }
        return route
    }

    @discardableResult
    func applyBackup(_ settings: [String: JSONValue]) -> Int {
        func value(_ localKey: String) -> JSONValue? {
            if let legacy = Self.legacyKeys[localKey], let value = settings[legacy] {
                return value
            }
            return settings[localKey]
        }

        var restored = 0
        if let raw = value(SettingsKey.themeMode)?.stringValue,
           let mode = KazumiThemeMode(rawValue: raw) {
            themeMode = mode
            restored += 1
        }
        if let raw = value(SettingsKey.themeColor)?.stringValue, !raw.isEmpty {
            themeColor = KazumiThemeColor.named(raw)
            restored += 1
        }
        if let flag = value(SettingsKey.oledEnhance)?.boolValue {
            oledEnhance = flag
            restored += 1
        }
        if let flag = value(SettingsKey.autoPlayNext)?.boolValue {
            autoPlayNext = flag
            restored += 1
        }
        if let flag = value(SettingsKey.autoSkipOpEd)?.boolValue {
            autoSkipOpEd = flag
            restored += 1
        }
        if let flag = value(SettingsKey.screenshotKeywordsEnabled)?.boolValue {
            screenshotKeywordsEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuEnabled)?.boolValue {
            danmakuEnabled = flag
            restored += 1
        }
        if let number = value(SettingsKey.danmakuOpacity)?.doubleValue {
            danmakuOpacity = number
            restored += 1
        }
        if let number = value(SettingsKey.danmakuFontSize)?.doubleValue {
            danmakuFontSize = number
            restored += 1
        }
        if let number = value(SettingsKey.danmakuArea)?.doubleValue {
            danmakuArea = number
            restored += 1
        }
        if let number = value(SettingsKey.danmakuDuration)?.doubleValue {
            danmakuDuration = number
            restored += 1
        }
        if let number = value(SettingsKey.danmakuLineHeight)?.doubleValue {
            danmakuLineHeight = number
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuFollowSpeed)?.boolValue {
            danmakuFollowSpeed = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuTop)?.boolValue {
            danmakuTop = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuBottom)?.boolValue {
            danmakuBottom = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuScroll)?.boolValue {
            danmakuScroll = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuMassive)?.boolValue {
            danmakuMassive = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuDeduplication)?.boolValue {
            danmakuDeduplication = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuBorder)?.boolValue {
            danmakuBorder = flag
            restored += 1
        }
        if let number = value(SettingsKey.danmakuBorderSize)?.doubleValue {
            danmakuBorderSize = number
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuColor)?.boolValue {
            danmakuColor = flag
            restored += 1
        }
        if let number = value(SettingsKey.danmakuFontWeight)?.intValue {
            danmakuFontWeight = number
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuBiliBiliSource)?.boolValue {
            danmakuBiliBiliSource = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuGamerSource)?.boolValue {
            danmakuGamerSource = flag
            restored += 1
        }
        if let flag = value(SettingsKey.danmakuDanDanSource)?.boolValue {
            danmakuDanDanSource = flag
            restored += 1
        }
        if let flag = value(SettingsKey.hardwareDecodeEnabled)?.boolValue {
            hardwareDecodeEnabled = flag
            restored += 1
        }
        if let raw = value(SettingsKey.hardwareDecodeMode)?.stringValue,
           let mode = HardwareDecodeMode(rawValue: raw) {
            hardwareDecodeMode = mode
            restored += 1
        }
        if let raw = value(SettingsKey.lowMemoryPolicy)?.stringValue,
           let mode = LowMemoryMode(rawValue: raw) {
            lowMemoryMode = mode
            restored += 1
        }
        if let flag = value(SettingsKey.aniSkipLookup)?.boolValue {
            aniSkipLookup = flag
            restored += 1
        }
        if let number = value(SettingsKey.playSpeed)?.doubleValue {
            playSpeed = number
            restored += 1
        }
        if let flag = value(SettingsKey.playResume)?.boolValue {
            playResume = flag
            restored += 1
        }
        if let flag = value(SettingsKey.backgroundPlayback)?.boolValue {
            backgroundPlayback = flag
            restored += 1
        }
        if let flag = value(SettingsKey.backgroundAutoPiP)?.boolValue {
            backgroundAutoPiP = flag
            restored += 1
        }
        if let flag = value(SettingsKey.resumeOnForeground)?.boolValue {
            resumeOnForeground = flag
            restored += 1
        }
        if let flag = value(SettingsKey.brightnessVolumeGesture)?.boolValue {
            brightnessVolumeGesture = flag
            restored += 1
        }
        if let flag = value(SettingsKey.doubleTapSkipGestureEnabled)?.boolValue {
            doubleTapSkipGestureEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.longPressSpeedGestureEnabled)?.boolValue {
            longPressSpeedGestureEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.horizontalSeekGestureEnabled)?.boolValue {
            horizontalSeekGestureEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.doubleTapPlayPauseGestureEnabled)?.boolValue {
            doubleTapPlayPauseGestureEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.privateMode)?.boolValue {
            privateMode = flag
            restored += 1
        }
        if let number = value(SettingsKey.buttonSkipTime)?.intValue {
            buttonSkipTime = max(1, number)
            restored += 1
        }
        if let number = value(SettingsKey.doubleTapSkipTime)?.intValue {
            doubleTapSkipTime = max(1, number)
            restored += 1
        }
        if let number = value(SettingsKey.longPressSpeed)?.doubleValue {
            longPressSpeed = PlaybackSpeed.nearest(number)
            restored += 1
        }
        if let raw = value(SettingsKey.playerAspectRatio)?.stringValue,
           let mode = PlayerAspectRatioMode(rawValue: raw) {
            defaultAspectRatio = mode
            restored += 1
        }
        if let flag = value(SettingsKey.hapticFeedbackEnabled)?.boolValue {
            hapticFeedbackEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.showRating)?.boolValue {
            showRating = flag
            restored += 1
        }
        if let flag = value(SettingsKey.searchNSFWEnabled)?.boolValue {
            searchNSFWEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.tabBarShrinkOnScroll)?.boolValue {
            tabBarShrinkOnScroll = flag
            restored += 1
        }
        if let number = value(SettingsKey.playerControllerLayerDisappearTime)?.intValue {
            playerControllerLayerDisappearTime = min(10_000, max(1_000, number))
            restored += 1
        }
        if let raw = value(SettingsKey.anime4kMode)?.intValue,
           let mode = SuperResolutionMode(rawValue: raw) {
            superResolutionMode = mode
            restored += 1
        }
        if let number = value(SettingsKey.downloadParallelEpisodes)?.intValue {
            downloadParallelEpisodes = min(8, max(1, number))
            restored += 1
        }
        if let flag = value(SettingsKey.downloadDanmaku)?.boolValue {
            downloadDanmaku = flag
            restored += 1
        }
        if let text = value(SettingsKey.defaultStartupPage)?.stringValue, !text.isEmpty {
            defaultStartupPage = text
            restored += 1
        }
        let restoredSubject = restoredRoute(
            value(SettingsKey.bangumiSubjectRoute)?.stringValue, service: .subject
        )
        let restoredTimeline = restoredRoute(
            value(SettingsKey.bangumiTimelineRoute)?.stringValue, service: .timeline
        )
        let restoredSearch = restoredRoute(
            value(SettingsKey.bangumiSearchRoute)?.stringValue, service: .search
        )
        if restoredSubject != nil || restoredTimeline != nil || restoredSearch != nil {
            if let restoredSubject { bangumiSubjectRoute = restoredSubject }
            if let restoredTimeline { bangumiTimelineRoute = restoredTimeline }
            if let restoredSearch { bangumiSearchRoute = restoredSearch }
            restored += 1
        } else if let flag = value(SettingsKey.enableBangumiProxy)?.boolValue {
            let migrated = BangumiAccelerationRoutes.migrated(legacyMirrorEnabled: flag)
            bangumiSubjectRoute = migrated.subject
            bangumiTimelineRoute = migrated.timeline
            bangumiSearchRoute = migrated.search
            restored += 1
        }
        if let text = value(SettingsKey.rulesMirror)?.stringValue,
           RulesMirror(rawValue: text) != nil {
            rulesMirror = text
            restored += 1
        } else if let flag = value(SettingsKey.enableGitProxy)?.boolValue {
            rulesMirror = (flag ? RulesMirror.ghProxy : RulesMirror.direct).rawValue
            restored += 1
        }
        if let flag = value(SettingsKey.useSystemProxy)?.boolValue {
            useSystemProxy = flag
            restored += 1
        }
        if let text = value(SettingsKey.imageAcceleration)?.stringValue,
           ImageAcceleration(rawValue: text) != nil {
            imageAcceleration = text
            restored += 1
        }
        if let number = value(SettingsKey.selectedPluginIndex)?.intValue {
            selectedPluginIndex = max(0, number)
            restored += 1
        }
        if let flag = value(SettingsKey.autoUpdate)?.boolValue {
            autoUpdateCheck = flag
            restored += 1
        }
        if let flag = value(SettingsKey.checkPluginUpdateOnStartup)?.boolValue {
            checkPluginUpdateOnStartup = flag
            restored += 1
        }
        if let flag = value(SettingsKey.meteredNetworkLimit)?.boolValue {
            meteredNetworkLimit = flag
            restored += 1
        }
        if let flag = value(SettingsKey.updateNotificationEnabled)?.boolValue {
            updateNotificationEnabled = flag
            restored += 1
        }
        if let text = value(SettingsKey.webDAVURL)?.stringValue {
            webDAVURL = text
            restored += 1
        }
        if let text = value(SettingsKey.webDAVUser)?.stringValue {
            webDAVUser = text
            restored += 1
        }
        if let text = value(SettingsKey.webDAVPassword)?.stringValue {
            webDAVPassword = text
            restored += 1
        }
        if let flag = value(SettingsKey.webDavEnable)?.boolValue {
            webDavEnable = flag
            webDAVAutoSync = flag
            restored += 1
        }
        if let text = value(SettingsKey.bangumiAccessToken)?.stringValue {
            bangumiAccessToken = text
            restored += 1
        }
        if !Self.isExcludedKey(SettingsKey.bangumiUsername),
           let text = value(SettingsKey.bangumiUsername)?.stringValue {
            bangumiUsername = text
            restored += 1
        }
        if let flag = value(SettingsKey.bangumiSyncEnable)?.boolValue {
            bangumiSyncEnable = flag
            bangumiSyncEnabled = flag
            restored += 1
        }
        if let number = value(SettingsKey.bangumiSyncPriority)?.intValue {
            bangumiSyncPriority = number
            restored += 1
        }
        if let flag = value(SettingsKey.bangumiImmediateSyncToastEnable)?.boolValue {
            bangumiImmediateSyncToastEnable = flag
            restored += 1
        }
        if let flag = value(SettingsKey.bangumiAutoMarkWatched)?.boolValue {
            bangumiAutoMarkWatched = flag
            restored += 1
        }
        if let flag = value(SettingsKey.webDavEnableHistory)?.boolValue {
            webDavEnableHistory = flag
            restored += 1
        }
        if let flag = value(SettingsKey.webDavEnableCollect)?.boolValue {
            webDavEnableCollect = flag
            restored += 1
        }
        if let flag = value(SettingsKey.webDavEnableDanmakuShield)?.boolValue {
            webDavEnableDanmakuShield = flag
            danmakuShieldSyncEnabled = flag
            restored += 1
        }
        if let flag = value(SettingsKey.proxyEnabled)?.boolValue {
            proxyEnabled = flag
            restored += 1
        }
        if let text = value(SettingsKey.proxyUrl)?.stringValue {
            proxyUrl = text
            restored += 1
        }
        if !Self.isExcludedKey(SettingsKey.proxyConfigured),
           let flag = value(SettingsKey.proxyConfigured)?.boolValue {
            proxyConfigured = flag
            restored += 1
        }
        if let text = value(SettingsKey.proxyTestUrl)?.stringValue {
            proxyTestUrl = text
            restored += 1
        }
        if let text = value(SettingsKey.danmakuAPIURL)?.stringValue {
            danmakuAPIURL = text
            restored += 1
        }
        if let text = value(SettingsKey.danmakuAPIRequestHeaders)?.stringValue {
            danmakuAPIRequestHeaders = text
            restored += 1
        }
        if let text = value(SettingsKey.lastDLNAAddress)?.stringValue {
            lastDLNAAddress = text
            restored += 1
        }
        if let text = value(SettingsKey.syncPlayEndPoint)?.stringValue {
            syncPlayEndPoint = text
            restored += 1
        }
        if let text = value(SettingsKey.syncPlayRoom)?.stringValue {
            syncPlayRoom = text
            restored += 1
        }
        if let text = value(SettingsKey.syncPlayPassword)?.stringValue {
            syncPlayPassword = text
            restored += 1
        }
        if let text = value(SettingsKey.syncPlayUsername)?.stringValue {
            syncPlayUsername = text
            restored += 1
        }
        for (key, rawValue) in settings where !Self.consumedKeys.contains(key) {
            guard !Self.isExcludedKey(key) else { continue }
            guard persistRawSetting(rawValue, forKey: key) else { continue }
            restored += 1
        }
        return restored
    }
}
