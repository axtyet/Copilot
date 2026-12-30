//
//  ReadAloudCoordinator.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation
import os

/// Immutable synthesis plan shared between request construction and cache-key calculation.
/// Guarantees that cache keys, in-flight deduplication, prefetching, LRU pinning, and wire requests
/// are always derived from the exact same resolved director instruction.
struct ReadAloudSynthesisPlan: Sendable, Equatable {
    let cacheKey: String
    let request: TTSSynthesisRequest
    let resolvedDirectorInstruction: SpeechResolvedDirectorInstruction?
}

actor ReadAloudCoordinator {
    static let maximumPrefetchedSegments = 6
    private let officialGateway: OfficialReaderSpeechGateway
    private let cache: TTSAudioCache
    /// 协调器诊断日志：只记录代际、计数与枚举，不记录正文、密钥或缓存键。
    private let logger = Logger(subsystem: "com.mtsk.readaloud", category: "tts.coordinator")

    /// 在途合成条目（硬化版）：ID 防 ABA（旧任务晚到的清理不得删除新条目），
    /// sessionGeneration 决定取消边界（只杀旧代际）。
    private struct InFlightEntry {
        let id: UUID
        var sessionGeneration: UInt64
        let task: Task<TTSSynthesisOutput, Error>
    }

    private struct PrefetchEntry {
        let id: UUID
        var sessionGeneration: UInt64
        let task: Task<Void, Never>
    }

    private var inFlight: [String: InFlightEntry] = [:]
    private var prefetchTasks: [String: PrefetchEntry] = [:]
    private let targetBufferDuration: TimeInterval
    private let durationInspector: @Sendable (TTSAudioArtifact) -> TimeInterval?
    private let providerFactory: @Sendable (TTSProviderProfile) -> any TTSProvider
    private let officialServiceConfiguredProvider: @Sendable () -> Bool
    private var rateTracker = SpeechRateBaselineTracker()
    private var suspiciousAudioCount: Int = 0
    private var anomalyFallbackCount: Int = 0
    /// 代际下限（硬化-2.1）：reset 推进后，低于此值的调用直接拒绝。
    /// 防止“已取消但迟到”的旧 generation 重新进入 loadAudio 创建新网络请求（省 BYOK 额度）。
    private var minimumAcceptedGeneration: UInt64 = 0

    init(
        cache: TTSAudioCache = .shared,
        officialGateway: OfficialReaderSpeechGateway = .shared,
        targetBufferDuration: TimeInterval = 30.0,
        durationInspector: @escaping @Sendable (TTSAudioArtifact) -> TimeInterval? = {
            SpeechAudioAnomalyDetector.measureDuration(of: $0)
        },
        providerFactory: @escaping @Sendable (TTSProviderProfile) -> any TTSProvider,
        officialServiceConfiguredProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.officialGateway = officialGateway
        self.cache = cache
        self.targetBufferDuration = targetBufferDuration
        self.durationInspector = durationInspector
        self.providerFactory = providerFactory
        self.officialServiceConfiguredProvider = officialServiceConfiguredProvider ?? {
            (officialGateway !== OfficialReaderSpeechGateway.shared) || OfficialReaderSpeechWebsite.isConfigured()
        }
    }

    // MARK: - Synthesis & Cache Coordination

    /// 与 `TTSAudioCache.computeCanonicalKey` 一致的指纹（含 kind/endpoint/model/voice/
    /// 语音包规则或模型摘要/语速/音调/情感/格式/正文，以及可选的正文清洗策略与最终导演指令指纹），天然区分 profile 与音色。
    static func canonicalKey(
        for profile: TTSProviderProfile,
        text: String,
        spokenTextVariant: String? = nil,
        directorInstruction: SpeechResolvedDirectorInstruction? = nil
    ) -> String {
        let modelKey: String
        if let fingerprint = profile.voicePackConfig?.contentFingerprint {
            modelKey = "\(profile.model)#\(fingerprint)"
        } else {
            modelKey = profile.model
        }
        return TTSAudioCache.computeCanonicalKey(
            kind: profile.kind,
            endpoint: profile.endpoint,
            model: modelKey,
            voice: profile.voice,
            speed: profile.synthesisOptions.speed,
            pitch: profile.synthesisOptions.pitch,
            emotion: profile.synthesisOptions.emotion,
            format: profile.synthesisOptions.format,
            text: text,
            spokenTextVariant: spokenTextVariant,
            directorVersion: directorInstruction?.version,
            directorInstructionHash: directorInstruction?.fingerprint
        )
    }

    /// 唯一合成计划入口：基于 Provider 能力与模型兼容性解析最终导演指令、正文清洗策略与固定模型，
    /// 同时产出不可变的缓存键与合成请求参数，杜绝缓存键与实际请求漂移。
    static func synthesisPlan(
        for segment: SpeechSegment,
        profile: TTSProviderProfile,
        provider: any TTSProvider
    ) -> ReadAloudSynthesisPlan {
        let spokenText = SpeechTextSegmenter.synthesisText(segment.text)
        let resolvedDirector: SpeechResolvedDirectorInstruction?
        if provider.capabilities.supportsDirectorContext,
           let context = segment.directorContext {
            resolvedDirector = provider.resolvedDirectorInstruction(
                for: context,
                text: spokenText,
                model: profile.model
            )
        } else {
            resolvedDirector = nil
        }

        let trimmedOriginal = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSpoken = provider.effectiveSpokenText(
            for: spokenText,
            model: profile.model,
            sanitizeAudioTagBrackets: segment.sanitizeAudioTagBrackets
        )
        let spokenTextVariant: String?
        if segment.sanitizeAudioTagBrackets, effectiveSpoken != trimmedOriginal {
            spokenTextVariant = "san1:\(SpeechResolvedDirectorInstruction.sha256Hex(effectiveSpoken))"
        } else {
            spokenTextVariant = nil
        }

        let cacheKey = canonicalKey(
            for: profile,
            text: spokenText,
            spokenTextVariant: spokenTextVariant,
            directorInstruction: resolvedDirector
        )

        let request = TTSSynthesisRequest(
            text: spokenText,
            voice: profile.voice,
            model: profile.model,
            speed: profile.synthesisOptions.speed,
            pitch: profile.synthesisOptions.pitch,
            emotion: profile.synthesisOptions.emotion,
            language: profile.synthesisOptions.language,
            format: profile.synthesisOptions.format,
            sampleRate: profile.synthesisOptions.sampleRate,
            profileID: profile.id,
            directorContext: resolvedDirector != nil ? segment.directorContext : nil,
            resolvedDirectorInstruction: resolvedDirector,
            sanitizeAudioTagBrackets: segment.sanitizeAudioTagBrackets
        )

        return ReadAloudSynthesisPlan(
            cacheKey: cacheKey,
            request: request,
            resolvedDirectorInstruction: resolvedDirector
        )
    }

    /// - Parameter sessionGeneration: 调用方（Session，主线程递增，全序）的代际。
    ///   正确性不依赖 Actor 消息到达顺序：reset 只取消更小的代际，新任务携带更大的代际永不被误杀。
    func loadAudio(
        for segment: SpeechSegment,
        profile: TTSProviderProfile,
        provider: any TTSProvider,
        sessionGeneration: UInt64
    ) async throws -> TTSSynthesisOutput {
        try await resolveAudio(
            for: segment,
            profile: profile,
            provider: provider,
            sessionGeneration: sessionGeneration,
            readCachedData: true
        )
    }

    /// 播放链路专用：命中磁盘缓存时不把音频全量读入内存 `Data`，直接返回 `fileURL`。
    func loadPlayableAudio(
        for segment: SpeechSegment,
        profile: TTSProviderProfile,
        provider: any TTSProvider,
        sessionGeneration: UInt64
    ) async throws -> TTSSynthesisOutput {
        try await resolveAudio(
            for: segment,
            profile: profile,
            provider: provider,
            sessionGeneration: sessionGeneration,
            readCachedData: false
        )
    }

    private func synthesisProfile(_ profile: TTSProviderProfile) async throws -> TTSProviderProfile {
        guard profile.isOfficial else { return profile }
        return try await officialGateway.configuration().synthesisProfile(profile)
    }

    private func resolveAudio(
        for segment: SpeechSegment,
        profile: TTSProviderProfile,
        provider: any TTSProvider,
        sessionGeneration: UInt64,
        readCachedData: Bool
    ) async throws -> TTSSynthesisOutput {
        // 代际下限：迟到的旧调用直接拒绝，不创建网络请求
        guard sessionGeneration >= minimumAcceptedGeneration else {
            logger.debug("generationRejected gen=\(sessionGeneration, privacy: .public) floor=\(self.minimumAcceptedGeneration, privacy: .public)")
            throw CancellationError()
        }

        // System speech needs no network and no disk caching.
        // 官方听书服务不可用时，若仍有官方 profile 透传至此，兜底回落系统语音，绝不请求不可用的官方网关。
        if profile.kind == .system || (profile.isOfficial && !officialServiceConfiguredProvider()) {
            let voiceIdentifier = (profile.kind == .system && !profile.voice.isEmpty) ? profile.voice : "zh-CN"
            return .system(
                text: SpeechTextSegmenter.synthesisText(segment.text),
                voiceIdentifier: voiceIdentifier,
                speed: profile.synthesisOptions.speed,
                pitch: profile.synthesisOptions.pitch ?? 1.0
            )
        }

        let synthesisProfile = try await self.synthesisProfile(profile)
        guard sessionGeneration >= minimumAcceptedGeneration else {
            logger.debug("generationRejectedAfterCatalog gen=\(sessionGeneration, privacy: .public) floor=\(self.minimumAcceptedGeneration, privacy: .public)")
            throw CancellationError()
        }
        let plan = Self.synthesisPlan(for: segment, profile: synthesisProfile, provider: provider)
        let cacheKey = plan.cacheKey

        // 1. Check local cache hit
        if let cachedURL = cache.cachedAudioURL(for: cacheKey, format: profile.synthesisOptions.format) {
            if readCachedData {
                if let data = try? Data(contentsOf: cachedURL), !data.isEmpty {
                    let artifact = TTSAudioArtifact(
                        audioData: data,
                        format: profile.synthesisOptions.format,
                        fileURL: cachedURL
                    )
                    logger.debug("cacheHit gen=\(sessionGeneration, privacy: .public) readData=true")
                    return .audio(artifact)
                }
            } else if let size = (try? cachedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize), size > 0 {
                let artifact = TTSAudioArtifact(
                    audioData: Data(),
                    format: profile.synthesisOptions.format,
                    fileURL: cachedURL
                )
                logger.debug("cacheHit gen=\(sessionGeneration, privacy: .public) readData=false")
                return .audio(artifact)
            }
        }

        // 2. Check in-flight deduplication（代际感知，硬化-2.1）：
        // 同代际共享；新代际取代旧条目（取消旧任务后自建）；旧调用迟到直接拒绝。
        // 否则新请求复用旧 Task，随后被迟到的 reset 连带取消，Session 卡 preparing。
        if let entry = inFlight[cacheKey] {
            if entry.sessionGeneration == sessionGeneration {
                logger.debug("inFlightReuse gen=\(sessionGeneration, privacy: .public)")
                return try await entry.task.value
            }
            if entry.sessionGeneration < sessionGeneration {
                entry.task.cancel()
                if inFlight[cacheKey]?.id == entry.id {
                    inFlight.removeValue(forKey: cacheKey)
                }
                logger.debug("inFlightSuperseded gen=\(sessionGeneration, privacy: .public)")
                // fall through：为当前代际创建新任务
            } else {
                logger.debug("inFlightStaleRejected gen=\(sessionGeneration, privacy: .public) entryGen=\(entry.sessionGeneration, privacy: .public)")
                throw CancellationError()
            }
        }

        // 3. Launch new synthesis task
        let entryID = UUID()
        let inspector = self.durationInspector
        let taskLogger = self.logger
        let baselineRate = self.rateTracker.observedCharsPerSecond
        let task = Task<TTSSynthesisOutput, Error> { [weak self] in
            defer {
                Task { [weak self] in
                    await self?.removeInFlight(key: cacheKey, entryID: entryID)
                }
            }

            let output = try await provider.synthesize(plan.request)
            try Task.checkCancellation()

            var resolvedOutput = output
            if case .audio(var artifact) = output {
                var effectiveCacheKey = cacheKey
                if let measuredDuration = inspector(artifact) {
                    let assessment = SpeechAudioAnomalyDetector.assess(
                        text: segment.text,
                        actualDuration: measuredDuration,
                        speed: profile.synthesisOptions.speed,
                        hadDirectorInstruction: plan.resolvedDirectorInstruction != nil,
                        historicalCharsPerSecond: baselineRate
                    )
                    switch assessment.level {
                    case .normal:
                        await self?.recordNormalSpeechRate(
                            text: segment.text,
                            duration: measuredDuration,
                            speed: profile.synthesisOptions.speed
                        )
                    case .suspicious:
                        await self?.recordSuspiciousAudio()
                    case .severeOutlier:
                        // Bounded automatic fallback (at most 1 retry) to native basic synthesis;
                        // never cache the severe outlier director audio.
                        taskLogger.warning("anomalyFallbackTriggered gen=\(sessionGeneration, privacy: .public)")
                        await self?.recordAnomalyFallback()
                        var basicSegment = segment
                        basicSegment.directorContext = nil
                        let basicPlan = Self.synthesisPlan(
                            for: basicSegment,
                            profile: synthesisProfile,
                            provider: provider
                        )
                        let fallbackOutput = try await provider.synthesize(basicPlan.request)
                        try Task.checkCancellation()
                        if case .audio(let fallbackArtifact) = fallbackOutput {
                            artifact = fallbackArtifact
                            effectiveCacheKey = basicPlan.cacheKey
                            resolvedOutput = fallbackOutput
                        }
                    }
                }

                // Caching is optional: a disk error must not discard successfully synthesized audio.
                let storedURL = try? self?.cache.store(data: artifact.audioData, format: artifact.format, for: effectiveCacheKey)
                if let storedURL {
                    let resolvedFormat = TTSAudioFormat.sniff(in: artifact.audioData)?.format ?? artifact.format
                    resolvedOutput = .audio(TTSAudioArtifact(
                        audioData: artifact.audioData,
                        format: resolvedFormat,
                        duration: artifact.duration,
                        fileURL: storedURL
                    ))
                }
            }

            try Task.checkCancellation()
            return resolvedOutput
        }

        inFlight[cacheKey] = InFlightEntry(id: entryID, sessionGeneration: sessionGeneration, task: task)
        logger.debug("inFlightStart gen=\(sessionGeneration, privacy: .public)")
        return try await task.value
    }

    func setPinnedKeys(_ keys: Set<String>) {
        cache.setPinnedKeys(keys)
    }

    func invalidateCachedFile(at url: URL) {
        cache.removeFile(at: url)
    }

    /// ABA 修复：只有 ID 匹配才删除，旧任务晚到的 defer 不得删除新条目。
    private func removeInFlight(key: String, entryID: UUID) {
        guard inFlight[key]?.id == entryID else { return }
        inFlight.removeValue(forKey: key)
    }

    // MARK: - Sliding Time-Window Prefetch (~30s buffer)

    func schedulePrefetch(
        segments: [SpeechSegment],
        from currentIndex: Int,
        profile: TTSProviderProfile,
        provider: any TTSProvider,
        sessionGeneration: UInt64,
        resolvedProfiles: [String: TTSProviderProfile]? = nil,
        resolvedProviders: [String: any TTSProvider]? = nil,
        onSegmentReady: (@Sendable (String, String, URL, UInt64) -> Void)? = nil
    ) async {
        guard profile.kind != .system || resolvedProfiles != nil else { return }
        // 迟到的旧代际预取直接拒绝（与 loadAudio floor 一致）
        guard sessionGeneration >= minimumAcceptedGeneration else {
            logger.debug("prefetchGenerationRejected gen=\(sessionGeneration, privacy: .public) floor=\(self.minimumAcceptedGeneration, privacy: .public)")
            return
        }

        let startIndex = currentIndex + 1
        guard startIndex < segments.count else { return }

        var accumulatedDuration: TimeInterval = 0.0

        // A paragraph of short sentences must not start a burst of simultaneous model requests.
        for idx in startIndex..<min(segments.count, startIndex + Self.maximumPrefetchedSegments) {
            let seg = segments[idx]
            if accumulatedDuration >= targetBufferDuration { break }
            accumulatedDuration += seg.estimatedDuration
            // Every prefetched segment uses the same immutable role profile as playback.
            if let resolvedProfiles, resolvedProfiles[seg.id] == nil { continue }
            let segProfile = resolvedProfiles?[seg.id] ?? profile
            guard segProfile.kind != .system else { continue }
            if segProfile.isOfficial && !officialServiceConfiguredProvider() { continue }
            let sameService = segProfile == profile || (segProfile.isOfficial && profile.isOfficial)
            let segProvider = resolvedProviders?[seg.id]
                ?? (sameService ? provider : providerFactory(segProfile))

            // 预取指纹复用统一合成计划：同一 segment 在不同 profile/音色/最终导演指令下
            // 互不阻塞、互不覆盖；条目绑定调用方代际，reset 只取消旧代际。
            guard let concrete = try? await synthesisProfile(segProfile) else { continue }
            guard sessionGeneration >= minimumAcceptedGeneration, !Task.isCancelled else { return }
            let plan = Self.synthesisPlan(for: seg, profile: concrete, provider: segProvider)
            let cacheKey = plan.cacheKey

            if let cachedURL = cache.cachedAudioURL(for: cacheKey, format: segProfile.synthesisOptions.format) {
                onSegmentReady?(seg.id, cacheKey, cachedURL, max(sessionGeneration, minimumAcceptedGeneration))
            } else {
                if let existing = prefetchTasks[cacheKey] {
                    if existing.sessionGeneration >= sessionGeneration {
                        if accumulatedDuration >= targetBufferDuration { break }
                        continue
                    }
                    existing.task.cancel()
                    prefetchTasks.removeValue(forKey: cacheKey)
                }
                let entryID = UUID()
                let task = Task { [weak self] in
                    guard let self else { return }
                    do {
                        guard let effectiveGeneration = await self.prefetchGeneration(for: cacheKey, entryID: entryID),
                              !Task.isCancelled else { return }
                        let output = try await self.loadPlayableAudio(
                            for: seg,
                            profile: segProfile,
                            provider: segProvider,
                            sessionGeneration: effectiveGeneration
                        )
                        // 条目 ID 校验：旧代际/已被取代的任务不上报；若被 resetGeneration 保留并升代，回传最新代际。
                        guard let currentGeneration = await self.prefetchGeneration(for: cacheKey, entryID: entryID) else { return }
                        if case .audio(let artifact) = output,
                           let fileURL = artifact.fileURL ?? self.cache.cachedAudioURL(for: cacheKey, format: artifact.format) {
                            onSegmentReady?(seg.id, cacheKey, fileURL, currentGeneration)
                        }
                    } catch {
                        // Prefetch failures fail silently; synthesis will retry when playback reaches this segment
                    }
                    await self.removePrefetchTask(key: cacheKey, entryID: entryID)
                }
                prefetchTasks[cacheKey] = PrefetchEntry(
                    id: entryID,
                    sessionGeneration: sessionGeneration,
                    task: task
                )
            }

            if accumulatedDuration >= targetBufferDuration {
                break
            }
        }
    }

    private func prefetchGeneration(for key: String, entryID: UUID) -> UInt64? {
        guard let entry = prefetchTasks[key], entry.id == entryID else { return nil }
        return entry.sessionGeneration
    }

    private func removePrefetchTask(key: String, entryID: UUID) {
        guard prefetchTasks[key]?.id == entryID else { return }
        prefetchTasks.removeValue(forKey: key)
    }

    /// 代际重置（硬化版）：推进下限，只取消 `sessionGeneration` 更小的条目；
    /// `preservingKeys` 中正在进行的同书后续预取任务直接升代保留，不中断下载。
    func resetGeneration(to sessionGeneration: UInt64, preservingKeys: Set<String> = []) {
        minimumAcceptedGeneration = max(minimumAcceptedGeneration, sessionGeneration)
        var preservedCount = 0
        var cancelledCount = 0
        for key in Array(inFlight.keys) {
            guard var entry = inFlight[key] else { continue }
            if preservingKeys.contains(key) {
                entry.sessionGeneration = max(entry.sessionGeneration, sessionGeneration)
                inFlight[key] = entry
                preservedCount += 1
            } else if entry.sessionGeneration < sessionGeneration {
                entry.task.cancel()
                inFlight.removeValue(forKey: key)
                cancelledCount += 1
            }
        }
        for key in Array(prefetchTasks.keys) {
            guard var entry = prefetchTasks[key] else { continue }
            if preservingKeys.contains(key) {
                entry.sessionGeneration = max(entry.sessionGeneration, sessionGeneration)
                prefetchTasks[key] = entry
                preservedCount += 1
            } else if entry.sessionGeneration < sessionGeneration {
                entry.task.cancel()
                prefetchTasks.removeValue(forKey: key)
                cancelledCount += 1
            }
        }
        logger.debug("resetGeneration gen=\(sessionGeneration, privacy: .public) preserved=\(preservedCount, privacy: .public) cancelled=\(cancelledCount, privacy: .public)")
    }

    func cancelAllPrefetches() {
        for entry in prefetchTasks.values {
            entry.task.cancel()
        }
        prefetchTasks.removeAll()
    }

    private func recordNormalSpeechRate(text: String, duration: TimeInterval, speed: Double) {
        rateTracker.recordNormalClip(text: text, duration: duration, speed: speed)
    }

    private func recordSuspiciousAudio() {
        suspiciousAudioCount += 1
    }

    private func recordAnomalyFallback() {
        anomalyFallbackCount += 1
        logger.warning("anomalyFallback count=\(self.anomalyFallbackCount, privacy: .public)")
    }

    // MARK: - Test Hooks

    /// 测试用：当前跟踪的在途合成数。
    func debugInFlightCount() -> Int {
        inFlight.count
    }

    /// 测试用：当前跟踪的预取任务数。
    func debugPrefetchCount() -> Int {
        prefetchTasks.count
    }

    /// 测试用：音频时长异常统计（可疑告警数、回退基础模式重试数）。
    func debugAnomalyStats() -> (suspicious: Int, fallbacks: Int) {
        (suspiciousAudioCount, anomalyFallbackCount)
    }

#if DEBUG
    // MARK: - 测试观测点（仅 Debug 编译，不参与生产逻辑）

    /// 测试用：在途预取任务的可等待完成句柄。
    /// 由 actor 内部按当前任务快照生成，测试通过 `waitForCompletion()` 等待任务收尾，
    /// 无需反射私有存储，也不依赖字段名或内存表示。
    struct DebugPrefetchCompletionHandle: Sendable {
        private let task: Task<Void, Never>

        fileprivate init(task: Task<Void, Never>) {
            self.task = task
        }

        /// 等待该预取任务完全结束（含取消后的收尾与就绪回调派发）；
        /// 再让出一次主线程执行权，确保任务结束前已排入主线程队列的就绪回调先执行完。
        func waitForCompletion() async {
            await task.value
            await MainActor.run {}
        }
    }

    /// 测试用：当前在途预取任务的完成句柄快照（actor 隔离访问）。
    func debugPrefetchCompletionHandles() -> [DebugPrefetchCompletionHandle] {
        prefetchTasks.values.map { DebugPrefetchCompletionHandle(task: $0.task) }
    }
#endif
}
