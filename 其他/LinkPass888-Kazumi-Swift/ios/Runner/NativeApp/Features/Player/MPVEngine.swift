import AVKit
import Foundation
import ImageIO
import Libmpv
import UIKit

@MainActor
protocol PlayerClockProvider: AnyObject {
    var currentPlaybackTime: Double { get }
    var isPlayingNow: Bool { get }
    var isStalledNow: Bool { get }
    var hasStartedPlayback: Bool { get }
}
struct PlaybackInfo: Sendable, Equatable {
    var videoCodec: String? = nil
    var resolution: String? = nil
    var frameRate: String? = nil
    var videoBitrate: String? = nil
    var audioCodec: String? = nil
    var audioChannels: String? = nil
    var sampleRate: String? = nil
    var container: String? = nil
}

enum MPVLoadPhase: Sendable {
    case idle
    case opening
    case awaitingFirstFrame
    case playing
}

struct MPVPlaybackRequest: Equatable {
    let url: URL
    let referer: String?
    let userAgent: String?
    let cookie: String?

    enum Change: Equatable {
        case unchanged
        case headersOnly
        case urlChanged
    }

    func change(from previous: MPVPlaybackRequest?) -> Change {
        guard let previous else { return .urlChanged }
        guard previous != self else { return .unchanged }
        return previous.url == url ? .headersOnly : .urlChanged
    }
}

struct PiPCapturedFrame: Sendable {
    let frame: MPVRawFrame
    let mediaTime: Double
    let paused: Bool
}

struct MPVSnapshot: Sendable {
    var time: Double
    var duration: Double
    var isPaused: Bool
    var isIdle: Bool
    var hasVideo: Bool
    var ended: Bool
    var loadError: String?
    var videoWidth: Double = 0
    var videoHeight: Double = 0
    var downloadSpeed: Double = 0
    var isSeeking: Bool = false
    var loadID: UInt64 = 0
    var freshVideoParams: Bool = false
    var loadPhase: MPVLoadPhase = .idle
}

@MainActor
final class MPVEngine {
    private static let baseLavfOptions = "extension_picky=0,allowed_extensions=ALL"

    private(set) var handle: OpaquePointer?
    private var kernelGeneration: UInt64 = 0
    private var pump: MPVEventPump?
    private weak var metalView: MPVMetalView?

    var playerScene: UIWindowScene? {
        metalView?.window?.windowScene
    }

    var onSnapshot: ((MPVSnapshot) -> Void)?
    var onFirstFrame: (() -> Void)?
    var onLog: ((String) -> Void)?

    var hardwareDecodeEnabled = true
    var hardwareDecodeMode: HardwareDecodeMode = .videotoolbox
    var backgroundAutoPiPEnabled = false

    private var effectiveHardwareDecode = "no"
    private var pipFrameMissSince: Date?
    private var pipFrameSourceLogged = false
    private var pictureInPictureFrameFeedActive = false
    private var pipWindowGeneration: UInt64 = 0
    private var eventPumpGeneration: UInt64 = 0
    private var pipWindowFirstCommandID: UInt64 = 1
    private static let pipCommandMarker: UInt64 = 1 << 63
    private var pipRawShotSubmissions: [UInt64: (generation: UInt64, submittedAt: Double, timedOut: Bool)] = [:]
    private var pipBGRACommandIDs: Set<UInt64> = []
    private var pipUsesLegacyScreenshotRaw = false
    private var pipStatistics = (
        submit: 0, reply: 0, success: 0, nilReply: 0, timeout: 0, late: 0,
        submitFailed: 0, evictedTimeout: 0, evictedLate: 0, timedReplies: 0,
        latencySum: 0.0, latencyMax: 0.0, eventSum: 0.0, eventMax: 0.0,
        copySum: 0.0, copyMax: 0.0, mainActorSum: 0.0, mainActorMax: 0.0
    )

    func setPictureInPictureFrameFeedActive(_ active: Bool) {
        guard active != pictureInPictureFrameFeedActive else { return }
        pictureInPictureFrameFeedActive = active
        if active {
            pipWindowGeneration &+= 1
            pipWindowFirstCommandID = nextCommandID
            pipRawShotSubmissions.removeAll(keepingCapacity: true)
            pipStatistics = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        }
        pump?.setPictureInPictureFrameFeedActive(active, generation: pipWindowGeneration)
        if !active {
            reportPictureInPictureStatistics(final: true)
            pipRawShotSubmissions.removeAll(keepingCapacity: true)
            pipBGRACommandIDs.removeAll(keepingCapacity: true)
        }
    }

    private func reportPictureInPictureStatistics(final: Bool) {
        let stats = pipStatistics
        let count = Double(max(1, stats.timedReplies))
        let pending = pipRawShotSubmissions.values.filter { !$0.timedOut }.count
        func milliseconds(_ value: Double) -> String { String(format: "%.2f", value * 1000) }
        log("画中画取帧统计 \(final ? "最终" : "5s累计") window=\(pipWindowGeneration) submit=\(stats.submit) reply=\(stats.reply) success=\(stats.success) nilReply=\(stats.nilReply) timeout=\(stats.timeout) lateReply=\(stats.late) submitFailed=\(stats.submitFailed) pending=\(pending) evictedTimeout=\(stats.evictedTimeout) evictedLate=\(stats.evictedLate)")
        log("画中画回执耗时 window=\(pipWindowGeneration) timedReplies=\(stats.timedReplies) submit->MainActor平均/最大ms=\(milliseconds(stats.latencySum / count))/\(milliseconds(stats.latencyMax)) submit->event平均/最大ms=\(milliseconds(stats.eventSum / count))/\(milliseconds(stats.eventMax)) copy平均/最大ms=\(milliseconds(stats.copySum / count))/\(milliseconds(stats.copyMax)) copy->MainActor平均/最大ms=\(milliseconds(stats.mainActorSum / count))/\(milliseconds(stats.mainActorMax))")
    }

    private var cacheBytes = PlaybackCachePolicy.fullBytes

    func applyCacheSize(_ bytes: Int) {
        guard bytes != cacheBytes else { return }
        cacheBytes = bytes
        guard let mpv = handle else { return }
        let value = String(bytes)
        let backValue = String(PlaybackCachePolicy.backBytes(forForwardBytes: bytes))
        mpv_set_property_string(mpv, "demuxer-max-bytes", value)
        mpv_set_property_string(mpv, "demuxer-max-back-bytes", backValue)
        mpv_set_property_string(mpv, "demuxer-readahead-secs", readAheadSeconds(for: bytes))
        mpv_set_property_string(mpv, "cache-secs", cacheSeconds())
    }

    private func readAheadSeconds(for bytes: Int) -> String {
        guard bytes > PlaybackCachePolicy.lowMemoryBytes else { return "1" }
        return reportedFirstFrame ? "5" : "1"
    }

    private func cacheSeconds() -> String {
        reportedFirstFrame ? "36000" : "1"
    }

    private func promoteCacheAfterFirstFrame() {
        setOptionForPlayback("cache-secs", "36000")
        guard cacheBytes > PlaybackCachePolicy.lowMemoryBytes else { return }
        setOptionForPlayback("demuxer-readahead-secs", "5")
    }

    private var lastSnapshot = MPVSnapshot(
        time: 0, duration: 0, isPaused: true, isIdle: true, hasVideo: false, ended: false
    )
    private var reportedFirstFrame = false
    private var awaitingFreshLoadVideo = false
    private var loadIDSeed: UInt64 = 0
    private var pendingFreshLoadID: UInt64 = 0
    private var firstFrameLoadID: UInt64 = 0
    private var currentSource: MPVPlaybackRequest?
    private var loadGeneration: UInt64 = 0
    private var proxyURL: String?

    private var pendingCommands: [UInt64: CommandRequest] = [:]
    private var rawShotWaiters: [UInt64: CheckedContinuation<MPVRawFrame?, Never>] = [:]
    private var nextCommandID: UInt64 = 1
    private static let screenshotTimeoutSeconds: Double = 10

    // MARK: - 生命周期

    func start(in view: MPVMetalView) {
        guard handle == nil else { return }
        metalView = view
        view.updateDrawableSize()

        guard let mpv = mpv_create() else {
            log("mpv_create 失败")
            return
        }
        handle = mpv
        kernelGeneration &+= 1

        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(view.metalLayer).toOpaque()))
        let widStatus = mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid)
        guard widStatus >= 0 else {
            log("绑定 CAMetalLayer 失败：\(String(cString: mpv_error_string(widStatus)))")
            mpv_terminate_destroy(mpv)
            handle = nil
            metalView = nil
            return
        }

        setOption("vo", "gpu-next")
        setOption("gpu-api", "vulkan")
        setOption("gpu-context", "moltenvk")
        setOption("fbo-format", "rgba16hf")
        let requiresCopyForPiP = AVPictureInPictureController.isPictureInPictureSupported()
            && backgroundAutoPiPEnabled
        let requestedHWDec = Self.hwdec(enabled: hardwareDecodeEnabled, mode: hardwareDecodeMode)
        effectiveHardwareDecode = Self.effectiveHWDec(
            requested: requestedHWDec,
            pictureInPictureEnabled: requiresCopyForPiP
        )
        let usesCopyHWDec = effectiveHardwareDecode == HardwareDecodeMode.videotoolboxCopy.rawValue
        setOption("vd-lavc-dr", usesCopyHWDec ? "no" : "yes")
        setOption("hwdec", effectiveHardwareDecode)
        log("硬解选择（内核创建时固定）：requested=\(requestedHWDec) effective=\(effectiveHardwareDecode) autoPiP=\(backgroundAutoPiPEnabled)")
        setOption("hwdec-codecs", "all")

        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let shaderCache = caches.appendingPathComponent("mpv-shader-cache", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: shaderCache,
                withIntermediateDirectories: true
            )
            setOption("gpu-shader-cache-dir", shaderCache.path)
        }

        setOption("input-default-bindings", "no")
        setOption("input-vo-keyboard", "no")
        setOption("terminal", "no")
        setOption("osd-level", "0")
        setOption("keep-open", "yes")
        setOption("idle", "yes")
        setOption("audio-display", "no")
        setOption("audio-exclusive", "yes")
        setOption("audio-channels", "auto-safe")
        setOption("scale", "spline36")
        setOption("cscale", "spline36")
        setOption("dscale", "mitchell")
        setOption("subs-fallback", "yes")
        setOption("deband", "no")
        setOption("dither-depth", "no")
        setOption("screenshot-sw", "yes")
        setOption("demuxer-max-bytes", String(cacheBytes))
        setOption("demuxer-max-back-bytes", String(PlaybackCachePolicy.backBytes(forForwardBytes: cacheBytes)))
        setOption("cache-secs", cacheSeconds())
        setOption("demuxer-readahead-secs", readAheadSeconds(for: cacheBytes))
        setOption("network-timeout", "10")
        setOption("demuxer-lavf-o", Self.baseLavfOptions)
        setOption(
            "stream-lavf-o",
            "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=7"
        )

        let initStatus = mpv_initialize(mpv)
        guard initStatus >= 0 else {
            log("mpv_initialize 失败：\(String(cString: mpv_error_string(initStatus)))")
            mpv_terminate_destroy(mpv)
            handle = nil
            metalView = nil
            return
        }
        log("硬解实际值（内核创建后）：requested=\(requestedHWDec) effective=\(effectiveHardwareDecode) actual=\(stringProperty("hwdec-current") ?? "未知")")

        let logLevel = "warn"
        let logStatus = mpv_request_log_messages(mpv, logLevel)
        if logStatus >= 0 {
            log("内核日志订阅成功：级别=\(logLevel) rc=\(logStatus)")
        } else {
            log("内核日志订阅失败：级别=\(logLevel) rc=\(logStatus)（\(String(cString: mpv_error_string(logStatus)))）")
        }
        let clientVersion = mpv_client_api_version()
        log("内核版本 \(stringProperty("mpv-version") ?? "未知") / 客户端 API \(clientVersion >> 16).\(clientVersion & 0xffff)")

        setupEvents(mpv)
    }

    private func setupEvents(_ mpv: OpaquePointer) {
        eventPumpGeneration &+= 1
        let generation = eventPumpGeneration
        let pump = MPVEventPump(mpv: mpv) { [weak self] snapshot in
            Task { @MainActor in
                guard let self, self.eventPumpGeneration == generation else { return }
                self.apply(snapshot)
            }
        } log: { [weak self] message in
            Task { @MainActor in self?.emitSanitizedLog(message) }
        } onCommandReply: { [weak self] id, error, rawFrame, eventAt, copiedAt, window in
            Task { @MainActor in
                guard let self, self.eventPumpGeneration == generation else { return }
                self.recordPictureInPictureReply(
                    id: id, frame: error >= 0 ? rawFrame : nil,
                    eventAt: eventAt, copiedAt: copiedAt, window: window
                )
                self.finishCommand(id: id, error: error)
                self.finishRawShot(
                    id: id,
                    frame: error >= 0 ? rawFrame : nil,
                    error: error
                )
            }
        } onPictureInPictureStatistics: { [weak self] window in
            Task { @MainActor in
                guard let self, self.eventPumpGeneration == generation,
                      self.pictureInPictureFrameFeedActive,
                      self.pipWindowGeneration == window else { return }
                self.reportPictureInPictureStatistics(final: false)
            }
        }
        self.pump = pump
        pump.start()
        if pictureInPictureFrameFeedActive {
            pump.setPictureInPictureFrameFeedActive(true, generation: pipWindowGeneration)
        }
    }

    private func apply(_ snapshot: MPVSnapshot) {
        var snapshot = snapshot
        if currentSource?.url.isFileURL == true {
            snapshot.downloadSpeed = 0
        }
        lastSnapshot = snapshot
        if awaitingFreshLoadVideo,
           pendingFreshLoadID != 0,
           snapshot.loadID >= pendingFreshLoadID || snapshot.freshVideoParams {
            awaitingFreshLoadVideo = false
            pendingFreshLoadID = 0
        }
        onSnapshot?(snapshot)
        if snapshot.freshVideoParams,
           snapshot.loadID != firstFrameLoadID,
           !awaitingFreshLoadVideo {
            firstFrameLoadID = snapshot.loadID
            reportedFirstFrame = true
            pump?.markFirstFrameRendered()
            promoteCacheAfterFirstFrame()
            onFirstFrame?()
        }
    }

    // MARK: - 播放

    func load(_ request: MPVPlaybackRequest) {
        guard handle != nil else { return }
        loadGeneration &+= 1
        if proxyURL == nil,
           let scheme = request.url.scheme?.lowercased(), scheme == "http" || scheme == "https",
           request.url.pathExtension.lowercased() == "m3u8" {
            let generation = loadGeneration
            Task { [weak self] in
                let resolved: MPVPlaybackRequest
                do {
                    let file = try await HLSPlaylist.prefetch(
                        url: request.url,
                        referer: request.referer,
                        userAgent: request.userAgent,
                        cookie: request.cookie
                    )
                    resolved = MPVPlaybackRequest(
                        url: file, referer: request.referer,
                        userAgent: request.userAgent, cookie: request.cookie
                    )
                    KazumiLogBuffer.player("清单已预取落盘（防 brotli/zstd 压缩清单）")
                } catch {
                    resolved = request
                    KazumiLogBuffer.player("清单预取失败，回退直连：\(error.localizedDescription)")
                }
                guard let self, self.loadGeneration == generation, self.handle != nil else { return }
                self.startLoad(resolved)
            }
            return
        }
        startLoad(request)
    }

    private func startLoad(_ request: MPVPlaybackRequest) {
        currentSource = request
        isLocalFile = request.url.isFileURL && !HLSPlaylist.isSniffedFile(request.url)
        applySourceHeaders(request)
        let lavfOptions = if HLSPlaylist.isSniffedFile(request.url) {
            "\(Self.baseLavfOptions),protocol_whitelist=\"file,http,https,tcp,tls,httpproxy,crypto,data\""
        } else {
            Self.baseLavfOptions
        }
        setOptionForPlayback("options/demuxer-lavf-o", lavfOptions)
        beginLoad(at: nil, isRecovery: false)
    }

    func load(url: URL, referer: String?, userAgent: String?, cookie: String? = nil) {
        load(MPVPlaybackRequest(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie
        ))
    }

    private func applySourceHeaders(_ request: MPVPlaybackRequest, logStart: Bool = true) {
        setOptionForPlayback("user-agent", request.userAgent ?? "")
        setOptionForPlayback("referrer", request.referer ?? "")
        if let cookie = request.cookie, !cookie.isEmpty {
            setOptionForPlayback("http-header-fields", "Cookie: \(cookie)")
        } else {
            setOptionForPlayback("http-header-fields", "")
        }
        let cookieCount = (request.cookie ?? "").split(separator: ";")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        guard logStart else { return }
        KazumiLogBuffer.shared.append(
            "内核起播 host=\(request.url.host() ?? "-") cookie=\(cookieCount)个 referer=\(request.referer == nil ? "无" : "有") ua=\(request.userAgent == nil ? "无" : "有")",
            category: .player
        )
    }

    func updatePlaybackRequest(_ request: MPVPlaybackRequest) {
        guard handle != nil else { return }
        if let current = currentSource, HLSPlaylist.isSniffedFile(current.url) {
            currentSource = MPVPlaybackRequest(
                url: current.url, referer: request.referer,
                userAgent: request.userAgent, cookie: request.cookie
            )
        } else {
            currentSource = request
        }
        applySourceHeaders(request, logStart: false)
    }

    var hasLoadedSource: Bool { handle != nil && currentSource != nil }

    @discardableResult
    private func beginLoad(at seconds: Double?, isRecovery: Bool) -> Bool {
        guard let source = currentSource, handle != nil else { return false }
        loadIDSeed &+= 1
        let loadID = loadIDSeed
        pendingFreshLoadID = loadID
        awaitingFreshLoadVideo = true
        firstFrameLoadID = 0
        reportedFirstFrame = false
        pump?.beginLoad(loadID: loadID, playbackStart: seconds)
        setOptionForPlayback("cache-secs", "1")
        setOptionForPlayback("demuxer-readahead-secs", "1")
        setFlag("pause", false)
        var args: [String?] = [source.url.absoluteString, "replace"]
        if let seconds, seconds.isFinite, seconds > 0 {
            args.append(contentsOf: ["-1", "start=\(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds))"])
        }
        let accepted = submitAsyncCommand("loadfile", args, timeout: nil) { [weak self] status in
            guard status < 0 else { return }
            self?.rollbackLoad(loadID: loadID, status: status)
        }
        guard accepted else { return false }
        KazumiLogBuffer.player(
            isRecovery
                ? "网络卡住：已原地重连并从 \(Int(seconds ?? 0)) 秒恢复"
                : "内核 loadfile 已下发"
        )
        return true
    }

    private func rollbackLoad(loadID: UInt64, status: Int32) {
        pump?.cancelPendingLoad(loadID: loadID)
        if pendingFreshLoadID == loadID {
            pendingFreshLoadID = 0
            awaitingFreshLoadVideo = false
        }
        log("loadfile 回执失败 loadID=\(loadID)：\(String(cString: mpv_error_string(status)))")
    }

    @discardableResult
    func recoverFromStall(at time: Double) -> Bool {
        guard let source = currentSource, handle != nil,
              !source.url.isFileURL || HLSPlaylist.isSniffedFile(source.url) else { return false }
        applySourceHeaders(source)
        return beginLoad(at: time, isRecovery: true)
    }

    func play() {
        setFlag("pause", false)
    }

    func pause() {
        setFlag("pause", true)
    }

    static func hwdec(enabled: Bool, mode: HardwareDecodeMode) -> String {
        #if targetEnvironment(simulator)
        return "no"
        #else
        return enabled ? mode.rawValue : "no"
        #endif
    }

    private static func effectiveHWDec(requested: String, pictureInPictureEnabled: Bool) -> String {
        #if targetEnvironment(simulator)
        return "no"
        #else
        guard pictureInPictureEnabled, requested != "no" else { return requested }
        return HardwareDecodeMode.videotoolboxCopy.rawValue
        #endif
    }

    private(set) var renderingLocked = false

    func setRenderingLocked(_ locked: Bool) {
        guard locked != renderingLocked else { return }
        renderingLocked = locked
        setOptionForPlayback("options/vo", locked ? "null" : "gpu-next")
        log(locked ? "画面：停止内嵌 Metal 输出" : "画面：恢复内嵌 Metal 输出")
        if !locked {
            requestRender()
        }
    }

    func requestRender() {
        guard !renderingLocked else { return }
        metalView?.setNeedsLayout()
        metalView?.updateDrawableSize()
        reconfigureVideoOutputForSurfaceResize()
    }

    private var usesFallbackVideoOutputList = false

    func reconfigureVideoOutputForSurfaceResize() {
        guard handle != nil, lastSnapshot.hasVideo, reportedFirstFrame, !renderingLocked else { return }
        usesFallbackVideoOutputList.toggle()
        setOptionForPlayback(
            "options/vo",
            usesFallbackVideoOutputList ? "gpu-next,null" : "gpu-next"
        )
    }

    func setSpeed(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        guard let handle else { return }
        var value = Double(rate)
        mpv_set_property(handle, "speed", MPV_FORMAT_DOUBLE, &value)
    }

    func setVolume(_ normalized: Double) {
        guard normalized.isFinite, let handle else { return }
        var value = min(max(normalized, 0), 1) * 100.0
        mpv_set_property(handle, "volume", MPV_FORMAT_DOUBLE, &value)
    }

    func setMuted(_ muted: Bool) {
        setFlag("mute", muted)
    }

    func seek(to time: Double) {
        guard time.isFinite, time >= 0 else { return }
        submitAsyncCommand(
            "seek",
            [String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), time), "absolute+exact"]
        ) { [weak self] status in
            guard let self else { return }
            guard status >= 0 else {
                self.log("seek 失败 code=\(status) t=\(time)")
                return
            }
            guard let landed = self.currentTimePosition else { return }
            let delta = landed - time
            guard abs(delta) > 0.05 else { return }
            self.log(
                "seek 落点偏了 目标=\(String(format: "%.3f", time)) "
                    + "实际=\(String(format: "%.3f", landed)) "
                    + "差=\(String(format: "%.3f", delta))"
            )
        }
    }

    var currentTimePosition: Double? {
        guard let handle else { return nil }
        var value = Double(0)
        guard mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &value) >= 0 else { return nil }
        return value.isFinite ? value : nil
    }

    private(set) var isLocalFile = false

    var playableTime: Double {
        guard let handle else { return 0 }
        var value = Double(0)
        guard mpv_get_property(handle, "demuxer-cache-time", MPV_FORMAT_DOUBLE, &value) >= 0 else {
            return 0
        }
        return value.isFinite ? value : 0
    }

    // MARK: - 视频信息

    func playbackInfo() -> PlaybackInfo {
        guard handle != nil else { return PlaybackInfo() }
        var info = PlaybackInfo()
        info.videoCodec = stringProperty("video-codec")
        if let width = stringProperty("width").flatMap({ Int($0) }),
           let height = stringProperty("height").flatMap({ Int($0) }) {
            info.resolution = "\(width)×\(height)"
        }
        info.frameRate = stringProperty("container-fps").flatMap(Self.formatFrameRate)
        info.videoBitrate = stringProperty("video-bitrate").flatMap(Self.formatBitrate)
        info.audioCodec = stringProperty("audio-codec-name")
        info.audioChannels = stringProperty("audio-params/channel-count")
        info.sampleRate = stringProperty("audio-params/samplerate").flatMap(Self.formatSampleRate)
        info.container = stringProperty("file-format")
        return info
    }

    func appliedShaderCount() -> Int {
        guard let handle else { return 0 }
        var node = mpv_node()
        guard mpv_get_property(handle, "glsl-shaders", MPV_FORMAT_NODE, &node) >= 0 else { return 0 }
        defer { mpv_free_node_contents(&node) }
        if node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list {
            return Int(list.pointee.num)
        }
        if node.format == MPV_FORMAT_STRING, let text = node.u.string {
            return String(cString: text).split(separator: ",").filter { !$0.isEmpty }.count
        }
        return 0
    }

    private func stringProperty(_ name: String) -> String? {
        guard let handle else { return nil }
        var raw: UnsafeMutablePointer<CChar>?
        guard mpv_get_property(handle, name, MPV_FORMAT_STRING, &raw) >= 0, let raw else {
            return nil
        }
        defer { mpv_free(raw) }
        let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func formatFrameRate(_ text: String) -> String? {
        guard let fps = Double(text), fps > 0 else { return nil }
        var value = String(format: "%.3f", fps)
        if value.contains(".") {
            while value.hasSuffix("0") { value.removeLast() }
            if value.hasSuffix(".") { value.removeLast() }
        }
        return "\(value) fps"
    }

    private static func formatBitrate(_ text: String) -> String? {
        guard let bps = Double(text), bps > 0 else { return nil }
        return String(format: "%.0f kbps", bps / 1000)
    }

    private static func formatSampleRate(_ text: String) -> String? {
        guard let rate = Double(text), rate > 0 else { return nil }
        let khz = rate / 1000
        let value = rate.truncatingRemainder(dividingBy: 1000) == 0
            ? String(format: "%.0f", khz)
            : String(format: "%.1f", khz)
        return "\(value) kHz"
    }

    // MARK: - 超分着色器

    func setShaders(_ paths: [String]) {
        guard let handle else { return }
        let strings = paths.compactMap { strdup($0) }
        defer { for pointer in strings { free(pointer) } }
        var values = strings.map { pointer -> mpv_node in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = pointer
            return node
        }
        var status: Int32 = -1
        values.withUnsafeMutableBufferPointer { buffer in
            var list = mpv_node_list(
                num: Int32(buffer.count),
                values: buffer.baseAddress,
                keys: nil
            )
            withUnsafeMutablePointer(to: &list) { listStorage in
                var node = mpv_node()
                node.format = MPV_FORMAT_NODE_ARRAY
                node.u.list = listStorage
                status = mpv_set_property_async(handle, 0, "glsl-shaders", MPV_FORMAT_NODE, &node)
            }
        }
        if status < 0 {
            log("异步设置 glsl-shaders 失败：\(String(cString: mpv_error_string(status)))")
        }
    }

    // MARK: - 截图

    func captureFrameToFile() async -> (url: URL?, note: String) {
        let raw = await captureRawFrame()
        if let url = raw.url { return (url, raw.note) }
        log(raw.note)

        let viaVO = await captureFrameViaVO()
        if let url = viaVO.url { return (url, viaVO.note) }
        log(viaVO.note)

        #if !targetEnvironment(simulator)
        let isPassthrough = effectiveHardwareDecode == HardwareDecodeMode.videotoolbox.rawValue
            || stringProperty("hwdec-current") == HardwareDecodeMode.videotoolbox.rawValue
        if isPassthrough {
            let viaCopy = await captureRawFrame(usingCopyDecoder: true)
            if let url = viaCopy.url { return (url, viaCopy.note) }
            log(viaCopy.note)
            return (nil, "\(raw.note)；\(viaVO.note)；\(viaCopy.note)")
        }
        #endif

        return (nil, "\(raw.note)；\(viaVO.note)")
    }

    private func captureRawFrame(
        usingCopyDecoder: Bool = false
    ) async -> (url: URL?, note: String) {
        let started = Date()
        let restoreDR = effectiveHardwareDecode == HardwareDecodeMode.videotoolboxCopy.rawValue ? "no" : "yes"
        if usingCopyDecoder {
            setOptionForPlayback("vd-lavc-dr", "no")
            setOptionForPlayback("hwdec", HardwareDecodeMode.videotoolboxCopy.rawValue)
            _ = await waitForDecoder("videotoolbox-copy", timeout: 2)
        }
        defer {
            if usingCopyDecoder {
                setOptionForPlayback("hwdec", effectiveHardwareDecode)
                setOptionForPlayback("vd-lavc-dr", restoreDR)
            }
        }
        var shot = await rawScreenshot()
        if shot.frame == nil, usingCopyDecoder {
            try? await Task.sleep(for: .milliseconds(120))
            shot = await rawScreenshot()
        }
        guard let frame = shot.frame else {
            return (nil, "取帧失败：screenshot-raw 没回帧")
        }
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("kazumi-shot-\(UUID().uuidString).png")
        let writeError: String? = await Self.writeScreenshot(frame: frame, to: path)
        if let writeError {
            return (nil, writeError)
        }
        let sourceText = lastSnapshot.videoWidth > 0 && lastSnapshot.videoHeight > 0
            ? "，片源 \(Int(lastSnapshot.videoWidth))×\(Int(lastSnapshot.videoHeight))"
            : ""
        let pathText = usingCopyDecoder ? "临时拷贝解码" : "原始帧"
        let note = "截图成功（\(pathText)）：\(frame.width)×\(frame.height)\(sourceText)，\(frame.format)，\(Int(Date().timeIntervalSince(started) * 1000)) 毫秒"
        log(note)
        return (path, note)
    }

    private func waitForDecoder(_ expected: String, timeout: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if stringProperty("hwdec-current")?.hasPrefix(expected) == true {
                return true
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func rawScreenshot(
        timeout: Double = 20,
        pictureInPicture: Bool = false
    ) async -> (frame: MPVRawFrame?, capturedMediaTime: Double, paused: Bool) {
        guard let handle else { return (nil, .nan, true) }
        let countPictureInPicture = pictureInPicture && pictureInPictureFrameFeedActive
        let timing = pictureInPicture ? pictureInPictureTiming() : nil
        let id = countPictureInPicture ? (nextCommandID | Self.pipCommandMarker) : nextCommandID
        nextCommandID += 1

        let commandName = strdup("screenshot-raw")!
        let modeName = strdup("video")!
        let requestsBGRA = pictureInPicture && !pipUsesLegacyScreenshotRaw
        let formatName = requestsBGRA ? strdup("bgra") : nil
        var strings: [UnsafeMutablePointer<CChar>] = [commandName, modeName]
        if let formatName { strings.append(formatName) }
        defer { for item in strings { free(item) } }
        var values = strings.map { pointer -> mpv_node in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = pointer
            return node
        }

        let frame = await withCheckedContinuation { (continuation: CheckedContinuation<MPVRawFrame?, Never>) in
            rawShotWaiters[id] = continuation
            if requestsBGRA { pipBGRACommandIDs.insert(id) }
            var status: Int32 = -1
            if countPictureInPicture {
                pipStatistics.submit += 1
                pipRawShotSubmissions[id] = (pipWindowGeneration, ProcessInfo.processInfo.systemUptime, false)
            }
            values.withUnsafeMutableBufferPointer { buffer in
                var list = mpv_node_list(
                    num: Int32(buffer.count),
                    values: buffer.baseAddress,
                    keys: nil
                )
                withUnsafeMutablePointer(to: &list) { listStorage in
                    var args = mpv_node()
                    args.format = MPV_FORMAT_NODE_ARRAY
                    args.u.list = listStorage
                    status = mpv_command_node_async(handle, id, &args)
                }
            }
            if status < 0 {
                if pipRawShotSubmissions.removeValue(forKey: id) != nil {
                    pipStatistics.submitFailed += 1
                }
                log("取帧命令下发失败：\(String(cString: mpv_error_string(status)))")
                finishRawShot(id: id, frame: nil, error: status)
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if rawShotWaiters[id] != nil, var submission = pipRawShotSubmissions[id],
                   pictureInPictureFrameFeedActive, submission.generation == pipWindowGeneration {
                    pipStatistics.timeout += 1
                    submission.timedOut = true
                    pipRawShotSubmissions[id] = submission
                    let expired = pipRawShotSubmissions.filter { $0.value.timedOut }
                    if expired.count > 64, let oldest = expired.keys.min() {
                        pipRawShotSubmissions.removeValue(forKey: oldest)
                        pipStatistics.evictedTimeout += 1
                    }
                }
                pipBGRACommandIDs.remove(id)
                finishRawShot(id: id, frame: nil)
            }
        }
        return (frame, timing?.time ?? .nan, timing?.paused ?? true)
    }

    nonisolated static func shouldContinuePictureInPictureCapture(
        hasHandle: Bool, entryGeneration: UInt64, currentGeneration: UInt64
    ) -> Bool {
        hasHandle && entryGeneration == currentGeneration
    }

    private func isPictureInPictureEngineAlive(_ generation: UInt64) -> Bool {
        Self.shouldContinuePictureInPictureCapture(
            hasHandle: handle != nil,
            entryGeneration: generation,
            currentGeneration: kernelGeneration
        )
    }

    func captureRawFrameForPictureInPicture() async -> PiPCapturedFrame? {
        let generation = kernelGeneration
        guard isPictureInPictureEngineAlive(generation) else {
            pipFrameMissSince = nil
            return nil
        }
        let triedBGRA = !pipUsesLegacyScreenshotRaw
        var result = await rawScreenshot(timeout: 0.25, pictureInPicture: true)
        guard isPictureInPictureEngineAlive(generation) else {
            pipFrameMissSince = nil
            return nil
        }
        if result.frame == nil, triedBGRA, pipUsesLegacyScreenshotRaw {
            result = await rawScreenshot(timeout: 0.25, pictureInPicture: true)
            guard isPictureInPictureEngineAlive(generation) else {
                pipFrameMissSince = nil
                return nil
            }
        }
        guard let frame = result.frame else {
            if pipFrameMissSince == nil { pipFrameMissSince = Date() }
            if !pipFrameSourceLogged,
               let since = pipFrameMissSince,
               Date().timeIntervalSince(since) >= 2 {
                pipFrameSourceLogged = true
                let actual = stringProperty("hwdec-current") ?? "未知"
                log("画中画: BEFORE 帧源不稳：连续 2 秒取不到 screenshot-raw 帧（hwdec-current=\(actual)）")
                log("画中画: AFTER 帧源收口：内核创建时已固定 copy 解码 + vd-lavc-dr=no，取帧超时 0.25 秒，喂帧不串行等回执")
            }
            return nil
        }
        pipFrameMissSince = nil
        return PiPCapturedFrame(frame: frame, mediaTime: result.capturedMediaTime, paused: result.paused)
    }

    func pictureInPictureTiming() -> (time: Double, paused: Bool) {
        guard let handle else { return (0, true) }
        var time = Double(0)
        mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &time)
        var paused: Int32 = 0
        mpv_get_property(handle, "pause", MPV_FORMAT_FLAG, &paused)
        return (time.isFinite ? max(0, time) : 0, paused > 0)
    }

    private func captureFrameViaVO() async -> (url: URL?, note: String) {
        let started = Date()
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("kazumi-shot-\(UUID().uuidString).png")

        setOptionForPlayback("screenshot-sw", "no")
        defer { setOptionForPlayback("screenshot-sw", "yes") }
        let result = await runAsyncCommand("screenshot-to-file", [path.path, "video"])
        guard result >= 0 else {
            let note = "截图失败：mpv 出图没成（video 标志，错误码 \(result)），共 \(Int(Date().timeIntervalSince(started) * 1000)) 毫秒"
            log(note)
            return (nil, note)
        }

        guard FileManager.default.fileExists(atPath: path.path) else {
            let note = "截图失败：命令成了但文件没落盘（\(path.path)）"
            log(note)
            return (nil, note)
        }
        let size = Self.pixelSize(of: path)
        let sizeText = size.map { "\(Int($0.width))×\(Int($0.height))" } ?? "尺寸读不到"
        let sourceText = lastSnapshot.videoWidth > 0 && lastSnapshot.videoHeight > 0
            ? "，片源 \(Int(lastSnapshot.videoWidth))×\(Int(lastSnapshot.videoHeight))"
            : ""
        let note = "截图成功：\(sizeText)\(sourceText)，\(Int(Date().timeIntervalSince(started) * 1000)) 毫秒"
        log(note)
        return (path, note)
    }

    private static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        guard
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    func captureFrame() async -> (image: UIImage?, note: String) {
        let (url, note) = await captureFrameToFile()
        guard let url, let data = try? Data(contentsOf: url) else {
            return (nil, note)
        }
        let image = UIImage(data: data)
        try? FileManager.default.removeItem(at: url)
        return (image, note)
    }

    nonisolated static func pngData(from image: CGImage) -> Data? {
        UIImage(cgImage: image).pngData()
    }

    nonisolated private static func writeScreenshot(frame: MPVRawFrame, to path: URL) async -> String? {
        guard let image = frame.makeCGImage() else {
            return "取帧失败：像素格式认不得（\(frame.format)，\(frame.width)×\(frame.height)）"
        }
        guard let data = Self.pngData(from: image) else {
            return "取帧失败：PNG 编不出来"
        }
        do {
            try data.write(to: path)
            return nil
        } catch {
            return "取帧失败：临时文件写不出去"
        }
    }

    // MARK: - 收尾

    private nonisolated static let teardownQueue = DispatchQueue(
        label: "kazumi.mpv.teardown",
        qos: .utility
    )

    func stop() {
        let wasPiPFeedActive = pictureInPictureFrameFeedActive
        pictureInPictureFrameFeedActive = false
        if wasPiPFeedActive {
            reportPictureInPictureStatistics(final: true)
            pipRawShotSubmissions.removeAll(keepingCapacity: true)
        }
        kernelGeneration &+= 1
        eventPumpGeneration &+= 1
        loadGeneration &+= 1
        let detachedPump = pump
        pump = nil
        let detachedHandle = handle.map(SendableMPVHandle.init)
        handle = nil
        metalView = nil
        failPendingCommands(-1)
        pipBGRACommandIDs.removeAll(keepingCapacity: true)
        pipFrameMissSince = nil
        pipFrameSourceLogged = false

        if let detachedPump {
            detachedPump.stopAsync {
                guard let detachedHandle else { return }
                Self.teardownQueue.async {
                    mpv_terminate_destroy(detachedHandle.pointer)
                }
            }
        } else if let detachedHandle {
            Self.teardownQueue.async {
                mpv_terminate_destroy(detachedHandle.pointer)
            }
        }
    }

    // MARK: - 小工具

    private func log(_ message: String) {
        emitSanitizedLog(MPVDiagnostics.sanitize(message))
    }

    private func emitSanitizedLog(_ safe: String) {
        if !safe.isEmpty { onLog?(safe) }
    }

    func setProxy(_ url: String?) {
        proxyURL = url
        guard let handle else { return }
        let value = url ?? ""
        let status = mpv_set_property_string(handle, "http-proxy", value)
        if status < 0 {
            log("设属性 http-proxy 失败：\(String(cString: mpv_error_string(status)))")
            return
        }
        log(url == nil ? "代理：不走代理" : "代理：走 \(url!)")
    }

    func setOptionForPlayback(_ name: String, _ value: String) {
        guard let handle else { return }
        let status = mpv_set_property_string(handle, name, value)
        if status < 0 {
            log("设属性 \(name) 失败：\(String(cString: mpv_error_string(status)))")
        }
    }

    private func setOption(_ name: String, _ value: String) {
        guard let handle else { return }
        let status = mpv_set_option_string(handle, name, value)
        if status < 0 {
            log("设选项 \(name) 失败：\(String(cString: mpv_error_string(status)))")
        }
    }

    private func setFlag(_ name: String, _ flag: Bool) {
        guard let handle else { return }
        var value: Int32 = flag ? 1 : 0
        mpv_set_property(handle, name, MPV_FORMAT_FLAG, &value)
    }

    func runAsyncCommand(_ name: String, _ args: [String?] = []) async -> Int32 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            _ = submitAsyncCommand(name, args) { status in
                continuation.resume(returning: status)
            }
        }
    }

    @discardableResult
    private func submitAsyncCommand(
        _ name: String,
        _ args: [String?] = [],
        timeout: Double? = 20,
        completion: @escaping (Int32) -> Void
    ) -> Bool {
        guard let handle else {
            completion(-1)
            return false
        }
        let id = nextCommandID
        nextCommandID += 1
        var strings: [UnsafeMutablePointer<CChar>] = []
        for item in [name] + args.compactMap({ $0 }) {
            strings.append(strdup(item))
        }
        pendingCommands[id] = CommandRequest(
            waiter: CommandWaiter(completion),
            strings: strings
        )
        var pointers: [UnsafePointer<CChar>?] = strings.map { UnsafePointer($0) }
        pointers.append(nil)
        let status = mpv_command_async(handle, id, &pointers)
        if status < 0 {
            log("命令 \(name) 异步下发失败：\(String(cString: mpv_error_string(status)))")
            finishCommand(id: id, error: status)
            return false
        }
        if let timeout {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                finishCommand(id: id, error: -2)
            }
        }
        return true
    }

    private func finishCommand(id: UInt64, error: Int32) {
        guard let request = pendingCommands.removeValue(forKey: id) else { return }
        for pointer in request.strings { free(pointer) }
        request.waiter.resume(error)
    }

    private func recordPictureInPictureReply(
        id: UInt64, frame: MPVRawFrame?, eventAt: Double, copiedAt: Double, window: UInt64
    ) {
        guard pictureInPictureFrameFeedActive, window == pipWindowGeneration,
              (id & Self.pipCommandMarker) != 0,
              (id & ~Self.pipCommandMarker) >= pipWindowFirstCommandID else { return }
        pipStatistics.reply += 1
        guard let submission = pipRawShotSubmissions.removeValue(forKey: id) else {
            pipStatistics.late += 1
            pipStatistics.evictedLate += 1
            return
        }
        guard submission.generation == pipWindowGeneration else { return }
        pipStatistics.timedReplies += 1
        let receivedAt = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, receivedAt - submission.submittedAt)
        let eventElapsed = max(0, eventAt - submission.submittedAt)
        let copyElapsed = max(0, copiedAt - eventAt)
        let mainActorElapsed = max(0, receivedAt - copiedAt)
        pipStatistics.latencySum += elapsed
        pipStatistics.latencyMax = max(pipStatistics.latencyMax, elapsed)
        pipStatistics.eventSum += eventElapsed
        pipStatistics.eventMax = max(pipStatistics.eventMax, eventElapsed)
        pipStatistics.copySum += copyElapsed
        pipStatistics.copyMax = max(pipStatistics.copyMax, copyElapsed)
        pipStatistics.mainActorSum += mainActorElapsed
        pipStatistics.mainActorMax = max(pipStatistics.mainActorMax, mainActorElapsed)
        if submission.timedOut {
            pipStatistics.late += 1
        } else if frame != nil {
            pipStatistics.success += 1
        } else {
            pipStatistics.nilReply += 1
        }
    }

    private func finishRawShot(id: UInt64, frame: MPVRawFrame?, error: Int32? = nil) {
        if pipBGRACommandIDs.remove(id) != nil, let error, error < 0 {
            if !pipUsesLegacyScreenshotRaw {
                pipUsesLegacyScreenshotRaw = true
                log("画中画 screenshot-raw 不支持 BGRA 参数，已退回默认 bgr0")
            }
        }
        guard let waiter = rawShotWaiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: frame)
    }

    private func failPendingCommands(_ error: Int32) {
        let requests = pendingCommands
        pendingCommands.removeAll()
        for request in requests.values {
            for pointer in request.strings { free(pointer) }
            request.waiter.resume(error)
        }
        let shots = rawShotWaiters
        rawShotWaiters.removeAll()
        for waiter in shots.values {
            waiter.resume(returning: nil)
        }
    }

    @discardableResult
    private func command(_ name: String, _ args: [String?] = []) -> Bool {
        guard let handle else { return false }
        var strings: [String?] = [name]
        strings.append(contentsOf: args)
        strings.append(nil)
        var cargs = strings.map { $0.flatMap { UnsafePointer<CChar>(strdup($0)) } }
        defer {
            for pointer in cargs where pointer != nil {
                free(UnsafeMutablePointer(mutating: pointer!))
            }
        }
        let status = mpv_command(handle, &cargs)
        if status < 0 {
            log("命令 \(name) 失败：\(String(cString: mpv_error_string(status)))")
            return false
        }
        return true
    }
}

private final class CommandWaiter {
    private var completion: ((Int32) -> Void)?

    init(_ completion: @escaping (Int32) -> Void) {
        self.completion = completion
    }

    func resume(_ error: Int32) {
        let action = completion
        completion = nil
        action?(error)
    }
}

private struct CommandRequest {
    let waiter: CommandWaiter
    let strings: [UnsafeMutablePointer<CChar>]
}

private struct SendableMPVHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

final class MPVEventPump: @unchecked Sendable {
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private let mpv: OpaquePointer
    private let queue = DispatchQueue(label: "kazumi.mpv.events", qos: .userInteractive)
    private let onSnapshot: @Sendable (MPVSnapshot) -> Void
    private let onLog: @Sendable (String) -> Void
    private let onCommandReply: @Sendable (UInt64, Int32, MPVRawFrame?, Double, Double, UInt64) -> Void
    private let onPictureInPictureStatistics: @Sendable (UInt64) -> Void
    private var running = false
    private var ticker: DispatchSourceTimer?
    private var pictureInPictureFrameFeedActive = false
    private var pipWindowGeneration: UInt64 = 0
    private var lastSnapshotAt = 0.0
    private var pipLastSummaryAt = 0.0
    private var pipLastPollAt: Double?
    private var pipDrainStatistics = (
        callback: 0, poll: 0, intervals: 0,
        intervalSum: 0.0, intervalMin: Double.infinity, intervalMax: 0.0
    )
    private var referenceErrorCodec: String?
    private var referenceErrorFirstSeen: Set<String> = []
    private var referenceErrorRepeats: [String: Int] = [:]
    private var referenceErrorRepeatReportAt = 0.0
    private var lastError: String?
    private var lastCoreErrorText: String?
    private var diagnostics = MPVDiagnostics()
    private var loggedVideoInfo = false
    private var loadPhase: MPVLoadPhase = .idle
    private var firstFrameRendered = false
    private var playbackStartTime = 0.0
    private struct PendingLoad {
        let id: UInt64
        let playbackStartTime: Double
    }
    private var activeLoadID: UInt64 = 0
    private var pendingLoads: [PendingLoad] = []
    private var videoParamsFresh = false
    private var sawVideoClearedSinceStart = false
    private var fileLoadedAt = 0.0

    init(
        mpv: OpaquePointer,
        onSnapshot: @escaping @Sendable (MPVSnapshot) -> Void,
        log: @escaping @Sendable (String) -> Void,
        onCommandReply: @escaping @Sendable (UInt64, Int32, MPVRawFrame?, Double, Double, UInt64) -> Void,
        onPictureInPictureStatistics: @escaping @Sendable (UInt64) -> Void
    ) {
        self.mpv = mpv
        self.onSnapshot = onSnapshot
        onLog = log
        self.onCommandReply = onCommandReply
        self.onPictureInPictureStatistics = onPictureInPictureStatistics
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(queue))
    }

    func start() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            startOnQueue()
        } else {
            queue.sync { startOnQueue() }
        }
    }

    private func startOnQueue() {
        guard !running else { return }
        running = true
        for name in ["duration", "pause", "eof-reached", "core-idle", "video-params"] {
            let status = mpv_observe_property(mpv, 0, name, MPV_FORMAT_NONE)
            if status < 0 {
                log("observe \(name) 失败：\(String(cString: mpv_error_string(status)))")
            }
        }
        mpv_set_wakeup_callback(
            mpv,
            { ctx in
                guard let ctx else { return }
                let pump = Unmanaged<MPVEventPump>.fromOpaque(ctx).takeUnretainedValue()
                pump.signal()
            },
            Unmanaged.passUnretained(self).toOpaque()
        )
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            self.drain(fromWakeup: false)
        }
        timer.resume()
        ticker = timer
        Task { @MainActor in
            KazumiLogBuffer.shared.append("事件泵已启动（定时读属性）", category: .player)
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            stopOnQueue()
        } else {
            queue.sync { stopOnQueue() }
        }
    }

    func stopAsync(completion: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.stopOnQueue()
            completion?()
        }
    }

    private func stopOnQueue() {
        guard running else { return }
        if pictureInPictureFrameFeedActive {
            finishPictureInPictureWindow()
        }
        reportReferenceErrorRepeats()
        pictureInPictureFrameFeedActive = false
        running = false
        ticker?.setEventHandler {}
        ticker?.cancel()
        ticker = nil
        mpv_set_wakeup_callback(mpv, nil, nil)
    }

    func setPictureInPictureFrameFeedActive(_ active: Bool, generation: UInt64) {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            setPictureInPictureFrameFeedActiveOnQueue(active, generation: generation)
        } else {
            queue.sync { setPictureInPictureFrameFeedActiveOnQueue(active, generation: generation) }
        }
    }

    private func setPictureInPictureFrameFeedActiveOnQueue(_ active: Bool, generation: UInt64) {
        guard running, pictureInPictureFrameFeedActive != active else { return }
        if active {
            pipWindowGeneration = generation
            pipLastSummaryAt = ProcessInfo.processInfo.systemUptime
            pipLastPollAt = nil
            pipDrainStatistics = (0, 0, 0, 0, .infinity, 0)
        } else {
            finishPictureInPictureWindow()
        }
        pictureInPictureFrameFeedActive = active
        let interval: DispatchTimeInterval = .milliseconds(active ? 16 : 250)
        ticker?.schedule(deadline: .now() + interval, repeating: interval)
    }

    private func reportPictureInPictureDrainStatistics(final: Bool) {
        let stats = pipDrainStatistics
        let average = stats.intervalSum / Double(max(1, stats.intervals))
        let minimum = stats.intervals > 0 ? stats.intervalMin : 0
        log("画中画事件泵统计 \(final ? "最终" : "5s累计") window=\(pipWindowGeneration) callbackDrain=\(stats.callback) pollDrain=\(stats.poll) pollIntervals=\(stats.intervals) 实际poll间隔平均/最小/最大ms=\(String(format: "%.2f/%.2f/%.2f", average * 1000, minimum * 1000, stats.intervalMax * 1000))")
    }

    private func finishPictureInPictureWindow() {
        reportPictureInPictureDrainStatistics(final: true)
    }

    private func reportReferenceErrorRepeats() {
        for key in referenceErrorRepeats.keys.sorted() {
            log("同类解码报错已合并 \(key) ×\(referenceErrorRepeats[key] ?? 0)（首条已显示）")
        }
        referenceErrorRepeats.removeAll(keepingCapacity: true)
    }

    private func resetReferenceErrors() {
        reportReferenceErrorRepeats()
        referenceErrorCodec = nil
        referenceErrorFirstSeen.removeAll(keepingCapacity: true)
    }

    private func refreshReferenceErrorCodec() {
        referenceErrorCodec = nil
        guard let raw = mpv_get_property_string(mpv, "video-format") else { return }
        defer { mpv_free(raw) }
        let codec = String(cString: raw)
        if codec == "hevc" || codec == "h264" { referenceErrorCodec = codec }
    }

    private func foldRepeatedReferenceError(
        prefix: String, level: String, text: String
    ) -> Bool {
        guard prefix == "ffmpeg/video", level == "error" else { return false }
        let line = text.trimmingCharacters(in: .newlines)
        let codec: String
        let body: String
        if line.hasPrefix("hevc: ") {
            codec = "hevc"
            body = String(line.dropFirst(6))
        } else if line.hasPrefix("h264: ") {
            codec = "h264"
            body = String(line.dropFirst(6))
        } else {
            return false
        }
        func integerFamily(_ prefix: String, suffix: String = "") -> Bool {
            guard body.hasPrefix(prefix), body.hasSuffix(suffix) else { return false }
            let number = String(body.dropFirst(prefix.count).dropLast(suffix.count))
            guard let value = Int32(number) else { return false }
            return String(value) == number
        }
        let family: String
        if codec == "hevc" {
            switch body {
            case "Error constructing the frame RPS.", "Zero refs in the frame RPS.",
                 "Invalid reference index.":
                family = body
            default:
                if integerFamily("Could not find ref with POC ") {
                    family = "Could not find ref with POC"
                } else if integerFamily("Duplicate POC in a sequence: ", suffix: ".") {
                    family = "Duplicate POC in a sequence"
                } else { return false }
            }
        } else {
            switch body {
            case "co located POCs unavailable", "mmco: unref short failure",
                 "Discarding mismatching reference", "reference picture missing during reorder",
                 "mismatching reference", "Missing reference picture":
                family = body
            default:
                if integerFamily("Missing reference picture, default is ") {
                    family = "Missing reference picture, default is"
                } else { return false }
            }
        }
        if referenceErrorCodec != codec { refreshReferenceErrorCodec() }
        guard referenceErrorCodec == codec else { return false }
        let key = "\(codec): \(family)"
        guard referenceErrorFirstSeen.contains(key) else {
            referenceErrorFirstSeen.insert(key)
            return false
        }
        if referenceErrorRepeats.isEmpty {
            referenceErrorRepeatReportAt = ProcessInfo.processInfo.systemUptime
        }
        referenceErrorRepeats[key, default: 0] += 1
        return true
    }

    func beginLoad(loadID: UInt64, playbackStart: Double? = nil) {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            beginLoadOnQueue(loadID: loadID, playbackStart: playbackStart)
        } else {
            queue.sync { beginLoadOnQueue(loadID: loadID, playbackStart: playbackStart) }
        }
    }

    private func beginLoadOnQueue(loadID: UInt64, playbackStart: Double?) {
        guard running else { return }
        resetReferenceErrors()
        loadPhase = .opening
        firstFrameRendered = false
        pendingLoads.append(PendingLoad(
            id: loadID,
            playbackStartTime: max(0, playbackStart ?? 0)
        ))
        playbackStartTime = max(0, playbackStart ?? 0)
        videoParamsFresh = false
        loggedVideoInfo = false
        lastCoreErrorText = nil
        diagnostics.resetPlayback()
    }

    func cancelPendingLoad(loadID: UInt64) {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            pendingLoads.removeAll { $0.id == loadID }
        } else {
            queue.sync { pendingLoads.removeAll { $0.id == loadID } }
        }
    }

    func markFirstFrameRendered() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.firstFrameRendered = true
            if self.loadPhase == .awaitingFirstFrame { self.loadPhase = .playing }
        }
    }

    fileprivate func signal() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.drain(fromWakeup: true)
        }
    }

    private func drain(fromWakeup: Bool) {
        let drainAt = ProcessInfo.processInfo.systemUptime
        if pictureInPictureFrameFeedActive {
            if fromWakeup {
                pipDrainStatistics.callback += 1
            } else {
                pipDrainStatistics.poll += 1
                if let previous = pipLastPollAt {
                    let interval = max(0, drainAt - previous)
                    pipDrainStatistics.intervals += 1
                    pipDrainStatistics.intervalSum += interval
                    pipDrainStatistics.intervalMin = min(pipDrainStatistics.intervalMin, interval)
                    pipDrainStatistics.intervalMax = max(pipDrainStatistics.intervalMax, interval)
                }
                pipLastPollAt = drainAt
            }
        }
        defer {
            let now = ProcessInfo.processInfo.systemUptime
            if pictureInPictureFrameFeedActive, now - pipLastSummaryAt >= 5 {
                pipLastSummaryAt = now
                reportPictureInPictureDrainStatistics(final: false)
                onPictureInPictureStatistics(pipWindowGeneration)
            }
            if !referenceErrorRepeats.isEmpty, now - referenceErrorRepeatReportAt >= 5 {
                reportReferenceErrorRepeats()
            }
        }
        while true {
            guard let event = mpv_wait_event(mpv, 0) else { return }
            let id = event.pointee.event_id
            if id == MPV_EVENT_NONE { break }
            if id == MPV_EVENT_SHUTDOWN { return }
            if id == MPV_EVENT_START_FILE {
                let newLoadID: UInt64
                if !pendingLoads.isEmpty {
                    let pending = pendingLoads.removeFirst()
                    newLoadID = pending.id
                    playbackStartTime = pending.playbackStartTime
                } else {
                    activeLoadID &+= 1
                    newLoadID = activeLoadID
                    playbackStartTime = 0
                    diagnostics.resetPlayback()
                }
                activeLoadID = newLoadID
                loadPhase = .opening
                resetReferenceErrors()
                firstFrameRendered = false
                videoParamsFresh = false
                loggedVideoInfo = false
                lastCoreErrorText = nil
                sawVideoClearedSinceStart = false
                fileLoadedAt = 0
            }
            if id == MPV_EVENT_VIDEO_RECONFIG {
                videoParamsFresh = true
            }
            if (id == MPV_EVENT_FILE_LOADED || id == MPV_EVENT_PLAYBACK_RESTART),
               !videoParamsFresh,
               activeLoadID != 0,
               sawVideoClearedSinceStart,
               currentVideoParamsAvailable() {
                videoParamsFresh = true
                log("当前 loadID=\(activeLoadID) 未收到 VIDEO_RECONFIG，已由文件/起播事件确认视频参数")
            }
            if id == MPV_EVENT_FILE_LOADED || id == MPV_EVENT_VIDEO_RECONFIG {
                refreshReferenceErrorCodec()
            }
            if id == MPV_EVENT_FILE_LOADED {
                if fileLoadedAt == 0 { fileLoadedAt = drainAt }
                if loadPhase == .opening { loadPhase = .awaitingFirstFrame }
            }
            if id == MPV_EVENT_PLAYBACK_RESTART {
                if loadPhase == .opening { loadPhase = .awaitingFirstFrame }
            }
            if id == MPV_EVENT_END_FILE, let raw = event.pointee.data {
                loadPhase = .idle
                videoParamsFresh = false
                let endFile = UnsafeMutablePointer<mpv_event_end_file>(OpaquePointer(raw))
                if endFile.pointee.reason == MPV_END_FILE_REASON_ERROR {
                    let message = String(cString: mpv_error_string(endFile.pointee.error))
                    lastError = PlayerErrorMessage.friendly(core: message, detail: lastCoreErrorText)
                    log("end-file 错误：\(message)\(lastCoreErrorText.map { " / \($0)" } ?? "")")
                }
            }
            if id == MPV_EVENT_LOG_MESSAGE, let raw = event.pointee.data {
                let message = UnsafeMutablePointer<mpv_event_log_message>(
                    OpaquePointer(raw)
                )
                let text = String(cString: message.pointee.text)
                let prefix = String(cString: message.pointee.prefix)
                let level = String(cString: message.pointee.level)
                let diagnostic = diagnostics.receive(prefix: prefix, level: level, text: text)
                let suppress = foldRepeatedReferenceError(
                    prefix: prefix, level: level, text: text
                )
                if let receipt = diagnostic.receipt { emitSanitizedLog(receipt) }
                if let line = diagnostic.line, !suppress { emitSanitizedLog(line) }
                if let errorText = diagnostic.errorText {
                    lastCoreErrorText = errorText
                }
            }
            if id == MPV_EVENT_COMMAND_REPLY {
                let eventAt = ProcessInfo.processInfo.systemUptime
                var rawFrame: MPVRawFrame?
                if event.pointee.error >= 0, let dataPointer = event.pointee.data {
                    let reply = UnsafeMutablePointer<mpv_event_command>(OpaquePointer(dataPointer))
                    rawFrame = MPVRawFrame(node: reply.pointee.result)
                }
                let copiedAt = ProcessInfo.processInfo.systemUptime
                onCommandReply(
                    event.pointee.reply_userdata, event.pointee.error, rawFrame,
                    eventAt, copiedAt, pictureInPictureFrameFeedActive ? pipWindowGeneration : 0
                )
            }
        }
        let snapshotAt = ProcessInfo.processInfo.systemUptime
        guard snapshotAt - lastSnapshotAt >= 0.25 else { return }
        lastSnapshotAt = snapshotAt
        var snap = snapshot()
        snap.loadID = activeLoadID
        if !snap.hasVideo { sawVideoClearedSinceStart = true }
        if !videoParamsFresh,
           loadPhase == .awaitingFirstFrame,
           fileLoadedAt > 0,
           snapshotAt - fileLoadedAt >= 0.3,
           !snap.isPaused,
           snap.hasVideo,
           currentVideoParamsAvailable(),
           snap.time > playbackStartTime + 0.1 {
            videoParamsFresh = true
            log("当前 loadID=\(activeLoadID) 以时间轴推进确认首帧视频参数")
        }
        snap.freshVideoParams = videoParamsFresh && snap.hasVideo
        if loadPhase == .awaitingFirstFrame {
            if firstFrameRendered || (!snap.isPaused && snap.time > playbackStartTime + 0.1) {
                loadPhase = .playing
            }
        }
        if snap.freshVideoParams { lastError = nil }
        if snap.freshVideoParams, !loggedVideoInfo {
            let line = videoInfoLine()
            if !line.hasSuffix("px=? 矩阵=? 原色=? 伽马=? 位深=? hwdec=?") {
                loggedVideoInfo = true
                log("片源 \(line)")
            }
        }
        snap.loadError = lastError
        snap.loadPhase = loadPhase
        onSnapshot(snap)
    }

    private func log(_ message: String) {
        emitSanitizedLog(MPVDiagnostics.sanitize(message))
    }

    private func emitSanitizedLog(_ safe: String) {
        if !safe.isEmpty { onLog(safe) }
    }

    private func videoInfoLine() -> String {
        func text(_ name: String) -> String {
            guard let raw = mpv_get_property_string(mpv, name) else { return "?" }
            defer { mpv_free(raw) }
            return String(cString: raw)
        }
        return "fmt=\(text("video-format")) px=\(text("video-params/pixelformat")) 矩阵=\(text("video-params/colormatrix")) 原色=\(text("video-params/primaries")) 伽马=\(text("video-params/gamma")) 位深=\(text("video-params/plane-depth")) hwdec=\(text("hwdec-current"))"
    }

    private func currentVideoParamsAvailable() -> Bool {
        var width = Int64(0)
        var height = Int64(0)
        let widthStatus = mpv_get_property(mpv, "video-params/w", MPV_FORMAT_INT64, &width)
        let heightStatus = mpv_get_property(mpv, "video-params/h", MPV_FORMAT_INT64, &height)
        return widthStatus >= 0 && heightStatus >= 0 && width > 0 && height > 0
    }

    private func snapshot() -> MPVSnapshot {
        var time = Double(0)
        mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &time)
        var duration = Double(0)
        mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &duration)
        var paused: Int32 = 1
        mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &paused)
        var idle: Int32 = 0
        mpv_get_property(mpv, "core-idle", MPV_FORMAT_FLAG, &idle)
        var ended: Int32 = 0
        mpv_get_property(mpv, "eof-reached", MPV_FORMAT_FLAG, &ended)
        var videoWidth: Int64 = 0
        var videoHeight: Int64 = 0
        mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &videoWidth)
        mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &videoHeight)
        if videoWidth <= 0 || videoHeight <= 0 {
            mpv_get_property(mpv, "width", MPV_FORMAT_INT64, &videoWidth)
            mpv_get_property(mpv, "height", MPV_FORMAT_INT64, &videoHeight)
        }
        let hasVideo = videoWidth > 0 && videoHeight > 0
        var seeking: Int32 = 0
        mpv_get_property(mpv, "seeking", MPV_FORMAT_FLAG, &seeking)
        return MPVSnapshot(
            time: time.isFinite ? time : 0,
            duration: duration.isFinite ? duration : 0,
            isPaused: paused > 0,
            isIdle: idle > 0,
            hasVideo: hasVideo,
            ended: ended > 0,
            videoWidth: videoWidth > 0 ? Double(videoWidth) : 0,
            videoHeight: videoHeight > 0 ? Double(videoHeight) : 0,
            downloadSpeed: downloadSpeed(),
            isSeeking: seeking > 0
        )
    }

    private func downloadSpeed() -> Double {
        var raw = Int64(0)
        if mpv_get_property(mpv, "demuxer-cache-state/raw-input-rate", MPV_FORMAT_INT64, &raw) >= 0,
           raw >= 0 {
            return Double(raw)
        }
        var speed = Int64(0)
        if mpv_get_property(mpv, "cache-speed", MPV_FORMAT_INT64, &speed) >= 0,
           speed > 0 {
            return Double(speed)
        }
        return 0
    }
}
