import Foundation
import Testing
@testable import mtsk

/// PR-12b（H07）：HTTPTTS 音色选择交错基线，只锁现状、不改生产代码。
/// 覆盖：A→B→A（B 在途）、失败不阻塞后续、不同配置互不等待、同配置多实例串行。
@Suite("HTTP TTS concurrent selection baseline", .serialized)
struct HTTPTTSConcurrentSelectionBaselineTests {

    /// 可记录每次源级变量落盘、并能让第一次源级变量落盘停在闸门前的凭据存储。
    private final class GatedCredentialStore: SecureCredentialStoring, @unchecked Sendable {
        private let condition = NSCondition()
        private let base = TTSRefactorFixtures.InMemoryCredentialStore()
        private var sourceValues: [String] = []
        private var holdSuffix: String?
        private var holdEngagedFlag = false
        private var released = false

        func data(for account: String) -> Data? { base.data(for: account) }

        func save(_ data: Data, for account: String, accessibility: SecureCredentialAccessibility) -> Bool {
            condition.lock()
            if let suffix = holdSuffix, !holdEngagedFlag, account.hasSuffix(suffix) {
                holdEngagedFlag = true
                condition.broadcast()
                let deadline = Date().addingTimeInterval(10)
                while !released && Date() < deadline {
                    _ = condition.wait(until: deadline)
                }
            }
            _ = base.save(data, for: account, accessibility: accessibility)
            if account.hasSuffix(".sourceVariables") {
                sourceValues.append(String(data: data, encoding: .utf8) ?? "")
            }
            condition.broadcast()
            condition.unlock()
            return true
        }

        func remove(account: String) -> Bool { base.remove(account: account) }

        func armHold() {
            condition.lock()
            holdSuffix = ".sourceVariables"
            holdEngagedFlag = false
            released = false
            condition.unlock()
        }

        func releaseHold() {
            condition.lock(); released = true; condition.broadcast(); condition.unlock()
        }

        var holdEngaged: Bool {
            condition.lock(); defer { condition.unlock() }
            return holdEngagedFlag
        }

        var savedSourceValues: [String] {
            condition.lock(); defer { condition.unlock() }
            return sourceValues
        }
    }

    private final class AsyncGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released {
                    lock.unlock(); continuation.resume()
                } else {
                    continuations.append(continuation); lock.unlock()
                }
            }
        }

        func release() {
            let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                guard !released else { return [] }
                released = true
                let list = continuations
                continuations = []
                return list
            }
            for continuation in pending { continuation.resume() }
        }
    }

    private struct TestEnvironment {
        let tempDefaults: TTSRefactorFixtures.TemporaryUserDefaults
        let store: GatedCredentialStore
        let cookieManager: CookieManager

        func cleanup() { tempDefaults.cleanup() }
    }

    private static let loginScript = """
    var _V = ["评书先生", "说书人"];
    function pick(n) { source.put('preset', n); }
    function p1() { pick(_V[0]); }
    function p2() { pick(_V[1]); }
    """

    private static func makeRule(id: Int64, name: String, script: String = loginScript) throws -> LegadoHTTPTTSRule {
        let rows: [[String: Any]] = [
            ["name": "🎙 评书先生", "type": "button", "action": "p1()"],
            ["name": "🎙 说书人", "type": "button", "action": "p2()"]
        ]
        let json = try JSONSerialization.data(withJSONObject: rows)
        return LegadoHTTPTTSRule(
            id: id,
            name: name,
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: script,
            loginUi: try #require(String(data: json, encoding: .utf8))
        )
    }

    private static func makeProfile(rule: LegadoHTTPTTSRule) -> TTSProviderProfile {
        TTSProviderProfile(
            name: rule.name,
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: "评书先生",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(origin: .legadoHTTPTTS, httpRule: rule, availableVoices: [])
        )
    }

    private func makeEnvironment() throws -> TestEnvironment {
        let temp = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-concurrency-selection"))
        let store = GatedCredentialStore()
        return TestEnvironment(
            tempDefaults: temp,
            store: store,
            cookieManager: CookieManager(userDefaults: temp.defaults, secureStore: store)
        )
    }

    private func makeProvider(profile: TTSProviderProfile, env: TestEnvironment) -> HTTPTTSProvider {
        HTTPTTSProvider(profile: profile, secureStore: env.store, cookieManager: env.cookieManager, environment: .current)
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping @Sendable () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    private func savedPresets(_ env: TestEnvironment) -> [String] {
        env.store.savedSourceValues.compactMap { raw -> String? in
            guard let data = raw.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                return nil
            }
            return decoded["preset"]
        }
    }

    @Test func rapidSelectionAToBToAWithBInFlightLandsOnA() async throws {
        let env = try makeEnvironment()
        defer { env.store.releaseHold(); env.cleanup() }
        let profile = Self.makeProfile(rule: try Self.makeRule(id: 981, name: "交错选择包"))
        let provider = makeProvider(profile: profile, env: env)
        let coordinator = LoginUIVoiceSelectionCoordinator.shared
        try await provider.selectLoginUIVoice("评书先生")
        env.store.armHold()
        let toB = Task { try await provider.selectLoginUIVoiceSerialized("说书人") }
        let held = await waitUntil {
            env.store.holdEngaged && coordinator.debugEnqueuedCount(profileID: profile.id) >= 1
        }
        #expect(held)
        // B 已执行 action、尚未落盘：持久化仍是 A；此时再选回 A 不能被去重丢掉。
        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
        let beforeA = coordinator.debugEnqueuedCount(profileID: profile.id)
        let backToA = Task { try await provider.selectLoginUIVoiceSerialized("评书先生") }
        // 先确认 A 已登记入队，再放行 B，避免 A 被调度到 B 完成之后。
        #expect(await waitUntil { coordinator.debugEnqueuedCount(profileID: profile.id) > beforeA })
        env.store.releaseHold()
        _ = try await (toB.value, backToA.value)

        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
        #expect(Array(savedPresets(env).suffix(2)) == ["说书人", "评书先生"])
    }

    @Test func failedSelectionDoesNotBlockFollowingSelection() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        let broken = Self.loginScript.replacingOccurrences(
            of: "function p2() { pick(_V[1]); }",
            with: "function p2() { throw new Error('switch failed'); }"
        )
        let profile = Self.makeProfile(rule: try Self.makeRule(id: 982, name: "失败后继续包", script: broken))
        let provider = makeProvider(profile: profile, env: env)
        let coordinator = LoginUIVoiceSelectionCoordinator.shared
        try await provider.selectLoginUIVoiceSerialized("评书先生")

        let beforeFailing = coordinator.debugEnqueuedCount(profileID: profile.id)
        let failing = Task { try await provider.selectLoginUIVoiceSerialized("说书人") }
        #expect(await waitUntil { coordinator.debugEnqueuedCount(profileID: profile.id) > beforeFailing })
        let beforeFollowing = coordinator.debugEnqueuedCount(profileID: profile.id)
        let following = Task { try await provider.selectLoginUIVoiceSerialized("评书先生") }
        #expect(await waitUntil { coordinator.debugEnqueuedCount(profileID: profile.id) > beforeFollowing })
        await #expect(throws: (any Error).self) { _ = try await failing.value }
        _ = try await following.value

        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
        #expect(provider.selectedLoginUIVoiceID() == "评书先生")
    }

    @Test func differentProfilesSelectWithoutWaitingForEachOther() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        let profileA = Self.makeProfile(rule: try Self.makeRule(id: 983, name: "配置A"))
        let profileB = Self.makeProfile(rule: try Self.makeRule(id: 984, name: "配置B"))
        let providerA = makeProvider(profile: profileA, env: env)
        let providerB = makeProvider(profile: profileB, env: env)

        let gate = AsyncGate()
        defer { gate.release() }
        let coordinator = LoginUIVoiceSelectionCoordinator.shared
        let beforeA = coordinator.debugEnqueuedCount(profileID: profileA.id)
        let blocker = coordinator.enqueue(profileID: profileA.id) { await gate.wait() }
        let selectA = Task { try await providerA.selectLoginUIVoiceSerialized("说书人") }
        let selectB = Task { try await providerB.selectLoginUIVoiceSerialized("说书人") }

        // 先确认 A 的选择已排在闸门后面（否则“B 不等待”可能只是 A 还没提交）。
        #expect(await waitUntil { coordinator.debugEnqueuedCount(profileID: profileA.id) == beforeA + 2 })
        // 配置 A 被闸门挡住时，配置 B 应能独立完成并落盘。
        let bFinished = await waitUntil { providerB.currentSourceVariables()["preset"] == "说书人" }
        #expect(bFinished)
        #expect(providerA.currentSourceVariables()["preset"] == nil)

        gate.release()
        _ = try await blocker.value
        _ = try await selectA.value
        _ = try await selectB.value
        #expect(providerA.currentSourceVariables()["preset"] == "说书人")
    }

    @Test func twoInstancesOfSameProfileSerializeSelections() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        let profile = Self.makeProfile(rule: try Self.makeRule(id: 985, name: "同配置实例包"))
        let first = makeProvider(profile: profile, env: env)
        let second = makeProvider(profile: profile, env: env)

        let gate = AsyncGate()
        defer { gate.release() }
        let coordinator = LoginUIVoiceSelectionCoordinator.shared
        let beforeBlocker = coordinator.debugEnqueuedCount(profileID: profile.id)
        let blocker = coordinator.enqueue(profileID: profile.id) { await gate.wait() }
        let select = Task { try await second.selectLoginUIVoiceSerialized("说书人") }
        // 先确认第二个实例的选择已进入队列，再验证闸门未放行前不落盘。
        #expect(await waitUntil { coordinator.debugEnqueuedCount(profileID: profile.id) == beforeBlocker + 2 })
        #expect(first.currentSourceVariables()["preset"] == nil)

        gate.release()
        _ = try await blocker.value
        _ = try await select.value
        #expect(first.currentSourceVariables()["preset"] == "说书人")
        #expect(second.selectedLoginUIVoiceID() == "说书人")
    }

    /// 负例对照：绕过协调器直接选择（不排队）时，在途的 B 会在之后落盘覆盖 A。
    /// 正例必须先确认 A 已登记入队再放行 B，否则调度运气可能让正例假通过。
    @Test func unqueuedSelectionDuringInFlightSelectionIsOverwritten() async throws {
        let env = try makeEnvironment()
        defer { env.store.releaseHold(); env.cleanup() }
        let provider = makeProvider(
            profile: Self.makeProfile(rule: try Self.makeRule(id: 986, name: "不排队负例包")),
            env: env
        )
        try await provider.selectLoginUIVoice("评书先生")
        env.store.armHold()
        let toB = Task { try await provider.selectLoginUIVoiceSerialized("说书人") }
        #expect(await waitUntil { env.store.holdEngaged })
        try await provider.selectLoginUIVoice("评书先生")
        env.store.releaseHold()
        _ = try await toB.value
        #expect(provider.currentSourceVariables()["preset"] == "说书人")
        #expect(Array(savedPresets(env).suffix(2)) == ["评书先生", "说书人"])
    }
}
