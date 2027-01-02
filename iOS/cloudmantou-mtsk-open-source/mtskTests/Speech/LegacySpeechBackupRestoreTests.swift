import Foundation
import Testing
@testable import mtsk

@MainActor
struct LegacySpeechBackupRestoreTests {
    @Test func restoresLegacySettingsAfterProfileStoreHasLoaded() throws {
        let suite = "legacy-tts-restore-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TTSProfileStore(defaults: defaults, premiumGateProvider: { nil })
        #expect(defaults.bool(forKey: "com.mtsk.tts.legacy_speech_migrated.v1"))
        defaults.set(1.0, forKey: "com.mtsk.readaloud.playback_rate")

        let backup: [BackupSettingRecord] = [
            .init(key: "tr_speechPitch", kind: .double, value: "1.5"),
            .init(key: "tr_speechRate", kind: .double, value: "0.60"),
            .init(key: "tr_speechVoiceIdentifier", kind: .string, value: "fixture-voice"),
            .init(key: "tr_speechEngine", kind: .int, value: "1"),
            .init(key: "tr_speechHTTPEndpoint", kind: .string, value: "https://speech.example.test/new")
        ]
        try MeViewModel.applyBackupSettings(backup, userDefaults: defaults, speechProfileStore: store)
        #expect(store.activeProfile.endpoint == "https://speech.example.test/new")
        #expect(store.activeProfile.synthesisOptions.pitch == 1.5)
        #expect(store.profiles.first(where: { $0.kind == .system })?.voice == "fixture-voice")
        #expect(defaults.float(forKey: "com.mtsk.readaloud.playback_rate") == Float(ListeningSpeed.nearestPreset(to: 0.60 / 0.45)))
        let firstID = store.activeProfileID
        let firstCount = store.profiles.count

        try MeViewModel.applyBackupSettings(backup, userDefaults: defaults, speechProfileStore: store)
        #expect(store.activeProfileID == firstID)
        #expect(store.profiles.count == firstCount)

        let differentEndpoint: [BackupSettingRecord] = [
            .init(key: "tr_speechEngine", kind: .int, value: "1"),
            .init(key: "tr_speechHTTPEndpoint", kind: .string, value: "https://other.example.test/speech")
        ]
        try MeViewModel.applyBackupSettings(differentEndpoint, userDefaults: defaults, speechProfileStore: store)
        #expect(store.activeProfileID != firstID)
        #expect(store.activeProfile.keychainAccount(for: "loginHeader") !=
            store.profiles.first(where: { $0.id == firstID })?.keychainAccount(for: "loginHeader"))
        #expect(store.profiles.first(where: { $0.id == firstID })?.endpoint == "https://speech.example.test/new")
    }

    @Test func upgradesUnmodifiedLegacyTemplatesIdempotentlyWithoutTouchingEditsOrThirdPartyRules() throws {
        let legacyGetScript = """
        @js:
        var endpoint = "https://tts.example.test/legacy";
        var voice = "voiceA";
        var rate = Math.min(0.65, Math.max(0.25, 0.45 * (speakSpeed / 10)));
        var pitch = 1.00;
        var ratePercent = Math.trunc((rate - 0.45) * 200);
        var pitchPercent = Math.trunc((pitch - 1.0) * 100);
        function fill(tpl, textVal, voiceVal) {
          return tpl.split("{{text}}").join(textVal)
            .split("{{rate}}").join(String(rate))
            .split("{{pitch}}").join(String(pitch))
            .split("{{ratePercent}}").join(String(ratePercent))
            .split("{{pitchPercent}}").join(String(pitchPercent))
            .split("{{voice}}").join(voiceVal);
        }
        var url = fill(endpoint, encodeURIComponent(String(speakText)), encodeURIComponent(voice));
        var sep = url.indexOf("?") >= 0 ? "&" : "?";
        url = url + sep + "text=" + encodeURIComponent(String(speakText)) + "&rate=" + encodeURIComponent(String(rate)) + "&pitch=" + encodeURIComponent(String(pitch)) + (voice ? "&voice=" + encodeURIComponent(voice) : "");
        url;
        """
        let upgradedGet = try #require(TTSProfileStore.upgradedLegacyHTTPURLIfUnmodified(legacyGetScript))
        #expect(!upgradedGet.contains("var voice ="))
        #expect(LegadoHTTPTTSRule(id: 1, name: "GET", url: upgradedGet).supportsVoiceSelection)

        let legacyPostScript = """
        @js:
        var endpoint = "https://tts.example.test/post";
        var voice = "voiceA";
        var rate = Math.min(0.65, Math.max(0.25, 0.45 * (speakSpeed / 10)));
        var pitch = 1.20;
        var ratePercent = Math.trunc((rate - 0.45) * 200);
        var pitchPercent = Math.trunc((pitch - 1.0) * 100);
        function fill(tpl, textVal, voiceVal) {
          return tpl.split("{{text}}").join(textVal)
            .split("{{rate}}").join(String(rate))
            .split("{{pitch}}").join(String(pitch))
            .split("{{ratePercent}}").join(String(ratePercent))
            .split("{{pitchPercent}}").join(String(pitchPercent))
            .split("{{voice}}").join(voiceVal);
        }
        var url = fill(endpoint, encodeURIComponent(String(speakText)), encodeURIComponent(voice));
        function escXml(s) {
          return String(s).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&apos;");
        }
        function escJson(s) {
          var j = JSON.stringify(String(s));
          return j.slice(1, j.length - 1);
        }
        var rawBody = "{\\"text\\":\\"{{text}}\\",\\"voice\\":\\"{{voice}}\\"}";
        var useXml = false;
        var body = fill(rawBody, useXml ? escXml(speakText) : escJson(speakText), useXml ? escXml(voice) : escJson(voice));
        url + "," + JSON.stringify({ method: "POST", body: body });
        """
        let upgradedPost = try #require(TTSProfileStore.upgradedLegacyHTTPURLIfUnmodified(legacyPostScript))
        #expect(!upgradedPost.contains("var voice ="))
        #expect(LegadoHTTPTTSRule(id: 2, name: "POST", url: upgradedPost).supportsVoiceSelection)

        // 用户手动修改过的脚本（哪怕只增加一行注释）不得被升级覆盖
        #expect(TTSProfileStore.upgradedLegacyHTTPURLIfUnmodified(legacyGetScript + "\n// user edit") == nil)
        // 已升级的新脚本再次调用返回 nil（幂等）
        #expect(TTSProfileStore.upgradedLegacyHTTPURLIfUnmodified(upgradedGet) == nil)
        #expect(TTSProfileStore.upgradedLegacyHTTPURLIfUnmodified(upgradedPost) == nil)

        // 模拟老用户已迁移标记为 true 启动升级
        let suite = "legacy-tts-upgrade-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "com.mtsk.tts.legacy_speech_migrated.v1")

        let legacyID = UUID(uuidString: "10000000-0000-0000-0000-000000000099")!
        let thirdPartyID = UUID(uuidString: "20000000-0000-0000-0000-000000000001")!
        let initialProfiles = [
            TTSProviderProfile(
                id: legacyID,
                name: "旧版自定义 HTTP",
                kind: .httpTTS,
                endpoint: "https://tts.example.test/legacy",
                voice: "voiceA",
                synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3, sampleRate: 24000),
                voicePackConfig: TTSVoicePackConfig(
                    origin: .legadoHTTPTTS,
                    externalID: "legacy-custom-http-tts",
                    httpRule: LegadoHTTPTTSRule(id: 1, name: "旧版", url: legacyGetScript),
                    availableVoices: [
                        TTSVoiceOption(id: "voiceA", name: "音色A"),
                        TTSVoiceOption(id: "voiceB", name: "音色B")
                    ]
                )
            ),
            TTSProviderProfile(
                id: thirdPartyID,
                name: "第三方固定规则",
                kind: .httpTTS,
                endpoint: "https://third.example.test/tts",
                voice: "fixed",
                synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3, sampleRate: 24000),
                voicePackConfig: TTSVoicePackConfig(
                    origin: .legadoHTTPTTS,
                    externalID: "third-party-fixed",
                    httpRule: LegadoHTTPTTSRule(id: 99, name: "第三方", url: legacyGetScript),
                    availableVoices: [TTSVoiceOption(id: "voiceA", name: "A")]
                )
            )
        ]
        defaults.set(try JSONEncoder().encode(initialProfiles), forKey: "com.mtsk.tts.profiles.v2")
        defaults.set(legacyID.uuidString, forKey: "com.mtsk.tts.active_profile_id.v2")

        let firstLaunch = TTSProfileStore(defaults: defaults, premiumGateProvider: { nil })
        #expect(defaults.bool(forKey: "com.mtsk.tts.legacy_speech_migrated.v1"))
        #expect(firstLaunch.activeProfileID == legacyID)
        let upgradedLegacy = try #require(firstLaunch.profiles.first(where: { $0.id == legacyID }))
        #expect(upgradedLegacy.voice == "voiceA")
        #expect(upgradedLegacy.voicePackConfig?.availableVoices.count == 2)
        #expect(upgradedLegacy.voicePackConfig?.httpRule?.supportsVoiceSelection == true)
        // 第三方规则保持原样
        let untouchedThirdParty = try #require(firstLaunch.profiles.first(where: { $0.id == thirdPartyID }))
        #expect(untouchedThirdParty.voicePackConfig?.httpRule?.url == legacyGetScript)

        // 连续启动两次无重复配置
        let countAfterFirst = firstLaunch.profiles.count
        let secondLaunch = TTSProfileStore(defaults: defaults, premiumGateProvider: { nil })
        #expect(secondLaunch.profiles.count == countAfterFirst)
        #expect(secondLaunch.activeProfileID == legacyID)
    }

    @Test func backupRestorePrefersExplicitV2PlaybackRateAndRefreshesLiveTTSPreferences() throws {
        let suite = "v2-tts-backup-restore-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = TTSProfileStore(defaults: defaults, premiumGateProvider: { nil })
        #expect(store.enablePrefetch == true)
        #expect(store.maxCacheSizeBytes == 1024 * 1024 * 1024)

        let backup: [BackupSettingRecord] = [
            .init(key: "tr_speechRate", kind: .double, value: "0.60"),
            .init(key: "tr_speechPitch", kind: .double, value: "1.5"),
            .init(key: "com.mtsk.readaloud.playback_rate", kind: .double, value: "1.0"),
            .init(key: "com.mtsk.tts.enable_prefetch.v1", kind: .bool, value: "false"),
            .init(key: "com.mtsk.tts.max_cache_size.v1", kind: .int, value: String(256 * 1024 * 1024))
        ]
        try MeViewModel.applyBackupSettings(backup, userDefaults: defaults, speechProfileStore: store)
        // 新旧倍速并存时，即使显式新版为 1.0× 也不被旧 tr_speechRate 覆盖，且其他旧键（如 tr_speechPitch）仍正常恢复。
        #expect(defaults.float(forKey: "com.mtsk.readaloud.playback_rate") == 1.0)
        #expect(store.profiles.first(where: { $0.kind == .system })?.synthesisOptions.pitch == 1.5)
        #expect(store.enablePrefetch == false)
        #expect(store.maxCacheSizeBytes == 256 * 1024 * 1024)
    }

    @Test func configTransferApplyRevertAndResetKeepLiveTTSStoresInSyncWithoutRepersistingDefaults() throws {
        let temp = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "v2-tts-config-transfer"))
        defer { temp.cleanup() }
        let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { cache.cleanup() }
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let consent = CloudTTSConsentStore(defaults: temp.defaults)
        let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)

        let store = TTSProfileStore(
            defaults: temp.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials,
            consentStore: consent,
            officialServiceConfiguredProvider: { false }
        )
        let session = ReadAloudSessionStore(
            playbackController: RecordingPlaybackController(),
            playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
            audioCache: cache.cache,
            quotaStore: quota,
            premiumGateProvider: { nil },
            directorFeatureFlagProvider: { .disabled },
            providerFactory: { _ in ControlledTTSProvider() },
            officialServiceConfiguredProvider: { false },
            profilesProvider: { [weak store] in store?.profiles ?? [.defaultSystem] },
            secureStore: credentials,
            consentStore: consent,
            activeProfileProvider: { [weak store] in store?.activeProfile ?? .defaultSystem },
            enablePrefetchProvider: { [weak store] in store?.enablePrefetch ?? true },
            selectGlobalProfileHandler: { [weak store] in store?.selectProfile($0, publishSessionSync: false) },
            userDefaults: temp.defaults
        )
        defer { session.stop() }
        #expect(session.playbackRate == 1.0)
        #expect(store.enablePrefetch == true)

        let package = ConfigTransferPackage(entries: [
            ConfigTransferEntry(switchKey: "com.mtsk.readaloud.playback_rate", value: .double(1.75)),
            ConfigTransferEntry(switchKey: "com.mtsk.tts.enable_prefetch.v1", value: .bool(false)),
            ConfigTransferEntry(switchKey: "com.mtsk.tts.max_cache_size.v1", value: .int(256 * 1024 * 1024))
        ])
        let applied = try ConfigTransferService.apply(package, to: temp.defaults)
        #expect(applied.writtenCount == 3)
        #expect(session.playbackRate == 1.75)
        #expect(store.enablePrefetch == false)
        #expect(store.maxCacheSizeBytes == 256 * 1024 * 1024)

        // 撤销导入：存活实例回到导入前默认值，且不向磁盘反写已移除的键。
        ConfigTransferService.revert(undoSnapshot: applied.undoSnapshot, in: temp.defaults)
        #expect(session.playbackRate == 1.0)
        #expect(store.enablePrefetch == true)
        #expect(store.maxCacheSizeBytes == 1024 * 1024 * 1024)
        #expect(temp.defaults.object(forKey: "com.mtsk.readaloud.playback_rate") == nil)
        #expect(temp.defaults.object(forKey: "com.mtsk.tts.enable_prefetch.v1") == nil)
        #expect(temp.defaults.object(forKey: "com.mtsk.tts.max_cache_size.v1") == nil)

        // 再次写入自定义值后执行「恢复默认」：存活实例即时回退且磁盘保持缺键。
        _ = try ConfigTransferService.apply(package, to: temp.defaults)
        #expect(session.playbackRate == 1.75)
        _ = ConfigTransferService.resetToDefaults(in: temp.defaults)
        #expect(session.playbackRate == 1.0)
        #expect(store.enablePrefetch == true)
        #expect(store.maxCacheSizeBytes == 1024 * 1024 * 1024)
        #expect(temp.defaults.object(forKey: "com.mtsk.readaloud.playback_rate") == nil)
        #expect(temp.defaults.object(forKey: "com.mtsk.tts.enable_prefetch.v1") == nil)
        #expect(temp.defaults.object(forKey: "com.mtsk.tts.max_cache_size.v1") == nil)
    }
}
