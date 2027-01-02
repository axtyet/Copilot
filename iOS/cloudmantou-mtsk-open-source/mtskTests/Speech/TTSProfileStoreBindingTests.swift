import Foundation
import Testing
@testable import mtsk

/// PR-27：配置层不再持有会话、不回落 `.shared`；由装配层绑定提交回调并立即应用当前完整快照。
@MainActor
struct TTSProfileStoreBindingTests {

    private struct FixtureFailure: Error {}

    @Test func storeDoesNotPublishUntilBoundAndBindingAppliesCurrentSnapshot() throws {
        guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-bind") else {
            throw FixtureFailure()
        }
        defer { temp.cleanup() }
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let consentStore = CloudTTSConsentStore(defaults: temp.defaults)
        let gate = TTSRefactorFixtures.makePremiumGate(unlocked: true, defaults: temp.defaults)
        temp.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp.defaults.set(true, forKey: "com.mtsk.tts.legacy_speech_migrated.v1")
        let store = TTSProfileStore(
            defaults: temp.defaults,
            premiumGateProvider: { gate },
            secureStore: credentials,
            consentStore: consentStore,
            officialServiceConfiguredProvider: { false }
        )

        var snapshots: [TTSProfileStore.SessionSyncSnapshot] = []
        let system = try #require(store.profiles.first { $0.kind == .system })
        // 未绑定时只改内部状态，不发布、不回落任何会话单例。
        store.selectProfile(system)
        #expect(snapshots.isEmpty)

        // 装配层绑定一次后立即应用当前完整快照（最终有效配置 + 可用列表 + 强制刷新标记）。
        store.bindSessionSync { snapshots.append($0) }
        #expect(snapshots.count == 1)
        #expect(snapshots[0].profile.id == system.id)
        #expect(snapshots[0].availableProfiles == store.profiles)
        #expect(snapshots[0].forceReconfigure == false)

        // 绑定后每次变更仍只走这一条发布路径（选非官方内置预设：官方模型未配置时会按守卫早退）。
        let openAI = try #require(store.profiles.first { $0.kind == .openAICompatible && !$0.isOfficial })
        store.selectProfile(openAI)
        #expect(snapshots.count == 2)
        #expect(snapshots[1].profile.id == openAI.id)
        #expect(snapshots[1].availableProfiles == store.profiles)
        #expect(snapshots[0].profile.id != snapshots[1].profile.id)
    }

    @Test func pendingMigratedPlaybackRateIsDeliveredOnceWithInitialSnapshot() throws {
        guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-rate") else {
            throw FixtureFailure()
        }
        defer { temp.cleanup() }
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let consentStore = CloudTTSConsentStore(defaults: temp.defaults)
        temp.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp.defaults.set(0.60, forKey: "tr_speechRate")
        let store = TTSProfileStore(
            defaults: temp.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials,
            consentStore: consentStore,
            officialServiceConfiguredProvider: { false }
        )
        let expected = Float(ListeningSpeed.nearestPreset(to: 0.60 / 0.45))
        #expect(temp.defaults.float(forKey: TTSRefactorFixtures.playbackRateDefaultsKey) == expected)

        var snapshots: [TTSProfileStore.SessionSyncSnapshot] = []
        store.bindSessionSync { snapshots.append($0) }
        let first = try #require(snapshots.first)
        #expect(first.migratedPlaybackRate == expected)
        #expect(first.migratedPlaybackRateOverridesExisting == false)

        // 迁移倍速随首次快照交付一次，后续提交不再重复携带。
        let system = try #require(store.profiles.first { $0.kind == .system })
        store.selectProfile(system)
        let second = try #require(snapshots.last)
        #expect(snapshots.count == 2)
        #expect(second.migratedPlaybackRate == nil)
        #expect(second.migratedPlaybackRateOverridesExisting == false)
    }

    private func makeSession(
        temp: TTSRefactorFixtures.TemporaryUserDefaults,
        credentials: any SecureCredentialStoring,
        consentStore: CloudTTSConsentStore
    ) throws -> (ReadAloudSessionStore, TTSRefactorFixtures.TemporaryAudioCache) {
        let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
        let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)
        let session = ReadAloudSessionStore(
            playbackController: RecordingPlaybackController(),
            playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
            officialGateway: OfficialReaderSpeechGateway(
                loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
                loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                send: { _ in throw URLError(.badURL) }
            ),
            audioCache: cache.cache,
            quotaStore: quota,
            premiumGateProvider: { nil },
            directorFeatureFlagProvider: { .disabled },
            providerFactory: { _ in ControlledTTSProvider() },
            officialServiceConfiguredProvider: { false },
            profilesProvider: { [TTSProviderProfile.defaultSystem] },
            secureStore: credentials,
            consentStore: consentStore,
            activeProfileProvider: { .defaultSystem },
            enablePrefetchProvider: { false },
            selectGlobalProfileHandler: { _ in },
            userDefaults: temp.defaults
        )
        return (session, cache)
    }

    @Test func boundRealSessionAppliesStartupMigratedRateOnlyWhenCurrentRateIsNormal() throws {
        let rateKey = TTSRefactorFixtures.playbackRateDefaultsKey
        let standardBefore = UserDefaults.standard.object(forKey: rateKey) as? NSNumber
        let expected = Float(ListeningSpeed.nearestPreset(to: 0.60 / 0.45))

        // 1) 纯旧键冷启动（不写新版 rateKey）：会话缺键读到默认 1.0，建 store 后迁移旧 tr_speechRate 并经绑定推进至约 1.25×。
        let temp1 = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-startup-legacy-only"))
        defer { temp1.cleanup() }
        let credentials1 = TTSRefactorFixtures.InMemoryCredentialStore()
        let consent1 = CloudTTSConsentStore(defaults: temp1.defaults)
        temp1.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp1.defaults.set(0.60, forKey: "tr_speechRate")
        #expect(temp1.defaults.object(forKey: rateKey) == nil)
        let (session1, cache1) = try makeSession(temp: temp1, credentials: credentials1, consentStore: consent1)
        defer { session1.stop(); cache1.cleanup() }
        #expect(session1.playbackRate == 1.0)
        let store1 = TTSProfileStore(
            defaults: temp1.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials1,
            consentStore: consent1,
            officialServiceConfiguredProvider: { false }
        )
        store1.bindSessionSync { [weak session1] snapshot in session1?.applyProfileSnapshot(snapshot) }
        #expect(session1.playbackRate == expected)
        #expect(temp1.defaults.float(forKey: rateKey) == expected)

        // 2) 显式新版 1.0× 与旧键共存冷启动：新版键优先，不生成迁移倍速，绑定后保持 1.0×。
        let tempExplicitNormal = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-startup-explicit-normal"))
        defer { tempExplicitNormal.cleanup() }
        tempExplicitNormal.defaults.set(Float(1.0), forKey: rateKey)
        let credentialsExplicit = TTSRefactorFixtures.InMemoryCredentialStore()
        let consentExplicit = CloudTTSConsentStore(defaults: tempExplicitNormal.defaults)
        tempExplicitNormal.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        tempExplicitNormal.defaults.set(0.60, forKey: "tr_speechRate")
        let (sessionExplicit, cacheExplicit) = try makeSession(
            temp: tempExplicitNormal,
            credentials: credentialsExplicit,
            consentStore: consentExplicit
        )
        defer { sessionExplicit.stop(); cacheExplicit.cleanup() }
        #expect(sessionExplicit.playbackRate == 1.0)
        let storeExplicit = TTSProfileStore(
            defaults: tempExplicitNormal.defaults,
            premiumGateProvider: { nil },
            secureStore: credentialsExplicit,
            consentStore: consentExplicit,
            officialServiceConfiguredProvider: { false }
        )
        storeExplicit.bindSessionSync { [weak sessionExplicit] snapshot in sessionExplicit?.applyProfileSnapshot(snapshot) }
        #expect(sessionExplicit.playbackRate == 1.0)
        #expect(tempExplicitNormal.defaults.float(forKey: rateKey) == 1.0)

        // 3) 显式新版 1.75× 与旧键共存冷启动：新版键优先，绑定后保持 1.75×。
        let temp2 = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-startup-nondefault"))
        defer { temp2.cleanup() }
        temp2.defaults.set(Float(1.75), forKey: rateKey)
        let credentials2 = TTSRefactorFixtures.InMemoryCredentialStore()
        let consent2 = CloudTTSConsentStore(defaults: temp2.defaults)
        temp2.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp2.defaults.set(0.60, forKey: "tr_speechRate")
        let (session2, cache2) = try makeSession(temp: temp2, credentials: credentials2, consentStore: consent2)
        defer { session2.stop(); cache2.cleanup() }
        #expect(session2.playbackRate == 1.75)
        let store2 = TTSProfileStore(
            defaults: temp2.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials2,
            consentStore: consent2,
            officialServiceConfiguredProvider: { false }
        )
        store2.bindSessionSync { [weak session2] snapshot in session2?.applyProfileSnapshot(snapshot) }
        #expect(session2.playbackRate == 1.75)
        #expect(temp2.defaults.float(forKey: rateKey) == 1.75)

        // 4) 会话层非默认倍速守卫：即使冷启动 store 携带待交付迁移倍速，绑定前会话已切为 1.75× 时也不覆盖。
        let temp3 = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-startup-session-guard"))
        defer { temp3.cleanup() }
        let credentials3 = TTSRefactorFixtures.InMemoryCredentialStore()
        let consent3 = CloudTTSConsentStore(defaults: temp3.defaults)
        temp3.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp3.defaults.set(0.60, forKey: "tr_speechRate")
        let (session3, cache3) = try makeSession(temp: temp3, credentials: credentials3, consentStore: consent3)
        defer { session3.stop(); cache3.cleanup() }
        let store3 = TTSProfileStore(
            defaults: temp3.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials3,
            consentStore: consent3,
            officialServiceConfiguredProvider: { false }
        )
        session3.setPlaybackRate(1.75)
        store3.bindSessionSync { [weak session3] snapshot in session3?.applyProfileSnapshot(snapshot) }
        #expect(session3.playbackRate == 1.75)
        #expect((UserDefaults.standard.object(forKey: rateKey) as? NSNumber) == standardBefore)
    }

    @Test func boundRealSessionRestoreOverridesRateOnceAndDoesNotReapply() throws {
        let rateKey = TTSRefactorFixtures.playbackRateDefaultsKey
        let standardBefore = UserDefaults.standard.object(forKey: rateKey) as? NSNumber
        let temp = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr27-restore"))
        defer { temp.cleanup() }
        temp.defaults.set(Float(1.5), forKey: rateKey)
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let consent = CloudTTSConsentStore(defaults: temp.defaults)
        temp.defaults.set(true, forKey: "com.mtsk.tts.system_voice_migrated.v1")
        temp.defaults.set(true, forKey: "com.mtsk.tts.legacy_speech_migrated.v1")
        let store = TTSProfileStore(
            defaults: temp.defaults,
            premiumGateProvider: { nil },
            secureStore: credentials,
            consentStore: consent,
            officialServiceConfiguredProvider: { false }
        )
        let (session, cache) = try makeSession(temp: temp, credentials: credentials, consentStore: consent)
        defer { session.stop(); cache.cleanup() }
        store.bindSessionSync { [weak session] snapshot in session?.applyProfileSnapshot(snapshot) }
        #expect(session.playbackRate == 1.5)

        // 备份恢复：按原策略无条件覆盖已有倍速，且只交付一次。
        temp.defaults.set(0.60, forKey: "tr_speechRate")
        store.restoreLegacySpeechSettings(keys: ["tr_speechRate"])
        let expected = Float(ListeningSpeed.nearestPreset(to: 0.60 / 0.45))
        #expect(session.playbackRate == expected)

        session.setPlaybackRate(1.0)
        let system = try #require(store.profiles.first { $0.kind == .system })
        store.selectProfile(system)
        #expect(session.playbackRate == 1.0)
        #expect((UserDefaults.standard.object(forKey: rateKey) as? NSNumber) == standardBefore)
    }
}
