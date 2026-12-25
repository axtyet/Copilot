//
//  MPVEngine.swift
//  Kazumi
//
//  mpv 内核 + gpu-next / MoltenVK + Anime4K。
//

import AVKit
import Foundation
import ImageIO
import Libmpv
import UIKit

/// 上层的播放时钟接口：弹幕层只关心「现在播到哪」「在不在播」。
@MainActor
protocol PlayerClockProvider: AnyObject {
    var currentPlaybackTime: Double { get }
    var isPlayingNow: Bool { get }
    /// 正在等网络数据。弹幕时钟要跟着冻住，否则缓冲结束后会一次性回跳/漂移。
    var isStalledNow: Bool { get }
    /// 画面真的走起来了（首帧 + 进度过 0.15）。换集/停止时由 `PlayerSurfaceModel` 自己复位。
    /// 弹幕层拿它当「起播」判据（LP 5033）：`isPlayingNow` 只表示内核没暂停，
    /// 加载阶段也为 true，用它放行会提前放 0 秒那批弹幕。
    var hasStartedPlayback: Bool { get }
}
/// 当前文件的编码规格，给「播放信息」半屏页用。
/// 每一项都是「拿得到才有值」，页面拿不到的补「—」。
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

/// 一次属性快照，从 mpv 的事件线程递回主线程。
/// 一次加载走到哪一步。由 mpv 事件推，不由计时器推（LP 4818）。
///
/// `FILE_LOADED` 只说明文件打开了，不代表首帧已经画上屏；真正的判据是
/// gpu-next 输出后拿到的第一份视频参数快照。所以中间要有
/// `awaitingFirstFrame` 这一档，别把两件事合成一件。
enum MPVLoadPhase: Sendable {
    /// 没有文件在加载（播放器刚建好，或者这一集已经结束）。
    case idle
    /// 收到 START_FILE：正在打开 / 连源。
    case opening
    /// FILE_LOADED / PLAYBACK_RESTART 之后：等首份视频参数快照。
    case awaitingFirstFrame
    /// 已经拿到第一份视频参数快照。
    case playing
}

/// 一次播放请求：地址与随请求一起送出的头。换集、重试和恢复都复用同一个值，
/// 避免把 URL 和 Cookie/Referer/UA 拆散后出现「裸 URL 能重连但有头源 403」。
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

    /// SwiftUI 更新时先区分「换源」和「同源只刷新请求头」。后者只更新断流恢复请求，
    /// 不能重开文件，也不能覆盖用户已经按下的暂停。
    func change(from previous: MPVPlaybackRequest?) -> Change {
        guard let previous else { return .urlChanged }
        guard previous != self else { return .unchanged }
        return previous.url == url ? .headersOnly : .urlChanged
    }
}

/// 画中画一次取帧：帧本身，加上**命令下发前**读到的媒体时间与暂停状态。
/// 时间不能等回执后再读：30Hz 节拍里回执延迟会把相邻两拍压成同一个值。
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
    /// 这一集加载失败时的原因（源挂了、404、403 之类）；成功时是 nil。
    var loadError: String?
    /// 视频的显示尺寸（已算过像素宽高比，mpv 的 dwidth/dheight）。
    /// 弹幕层与控制层要用它算出画面在容器里的真实矩形。
    var videoWidth: Double = 0
    var videoHeight: Double = 0
    /// 当前下载速度（字节/秒）。没在下载（缓存够、本地文件、播完）时是 0。
    /// 加载符号下面那行网速用它（LP 4810）。
    var downloadSpeed: Double = 0
    /// 内核正在 seek（拖进度、换集）。加载符号在这段时间也要转，
    /// 不然拖完进度就是一整块静止的黑屏。
    var isSeeking: Bool = false
    /// 每次 loadfile 的编号；快速换源 / 原位重连时用来丢弃旧内核的迟到快照。
    var loadID: UInt64 = 0
    /// 这条快照里的视频参数确实来自当前 loadID 的新文件，而不是上一集残留。
    var freshVideoParams: Bool = false
    /// 这次加载走到哪一步了（LP 4818）。
    var loadPhase: MPVLoadPhase = .idle
}

@MainActor
final class MPVEngine {
    private static let baseLavfOptions = "extension_picky=0,allowed_extensions=ALL"

    private(set) var handle: OpaquePointer?
    /// 每建/销毁一次内核换一个代号。迟到的异步任务光看 `handle != nil` 不够：
    /// 同一个 MPVEngine 实例 stop() 后又 start() 时 handle 又是非 nil，
    /// 但那一帧属于上一代内核，不能接着用。
    private var kernelGeneration: UInt64 = 0
    private var pump: MPVEventPump?
    private weak var metalView: MPVMetalView?

    var playerScene: UIWindowScene? {
        metalView?.window?.windowScene
    }

    var onSnapshot: ((MPVSnapshot) -> Void)?
    /// 这一集已经拿到首份视频参数快照。
    /// 加载符号要靠它才能一直转到画面出来为止（LP 2026-10-28 第 4 条）。
    var onFirstFrame: (() -> Void)?
    var onLog: ((String) -> Void)?

    /// 解码开关与模式由容器传入，只在建内核时读取，重新打开播放器后生效。
    var hardwareDecodeEnabled = true
    var hardwareDecodeMode: HardwareDecodeMode = .videotoolbox
    /// 是否启用退后台自动画中画。关闭时无需强制退化为可复制帧，保留 `videotoolbox` 零拷贝直通。
    var backgroundAutoPiPEnabled = false

    /// Effective decoder selected once at kernel creation. PiP needs CPU-copyable
    /// decoded frames; never switch this value on a background transition.
    private var effectiveHardwareDecode = "no"
    private var pipFrameMissSince: Date?
    private var pipFrameSourceLogged = false
    private var pictureInPictureFrameFeedActive = false
    private var pipWindowGeneration: UInt64 = 0
    private var eventPumpGeneration: UInt64 = 0
    private var pipWindowFirstCommandID: UInt64 = 1
    // reply_userdata is an opaque UInt64 echoed by mpv; mark only window PiP shots.
    private static let pipCommandMarker: UInt64 = 1 << 63
    // Only outstanding commands and at most 64 timeout tombstones; no frame history.
    private var pipRawShotSubmissions: [UInt64: (generation: UInt64, submittedAt: Double, timedOut: Bool)] = [:]
    /// 较旧的 mpv 不接受 `screenshot-raw video bgra` 第三个参数。只在它明确回错后
    /// 永久退回两参数的默认 bgr0，避免每帧都先失败一次。
    private var pipBGRACommandIDs: Set<UInt64> = []
    private var pipUsesLegacyScreenshotRaw = false
    private var pipStatistics = (
        submit: 0, reply: 0, success: 0, nilReply: 0, timeout: 0, late: 0,
        submitFailed: 0, evictedTimeout: 0, evictedLate: 0, timedReplies: 0,
        latencySum: 0.0, latencyMax: 0.0, eventSum: 0.0, eventMax: 0.0,
        copySum: 0.0, copyMax: 0.0, mainActorSum: 0.0, mainActorMax: 0.0
    )

    /// Controller enables this only for starting/active/restoring cadence < 0.1s.
    /// Inline/stopCapture restores the original 250ms fallback; repeated values do nothing.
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

    /// 解复用缓存大小（字节）。进来之前由容器按低内存模式的档位算好；
    /// 之后档位或网络变了就调 `applyCacheSize(_:)` 立刻改，不用重建内核。
    private var cacheBytes = PlaybackCachePolicy.fullBytes

    /// 换解复用缓存大小：启动前设属性，启动后改属性都走这里。
    ///
    /// 内核已经在跑的时候改这一项不会重开文件，只影响后面还要读多少——
    /// 缓冲被打空的当下改小也会立刻生效，所以「移动数据→低内存」不用重开这一集。
    func applyCacheSize(_ bytes: Int) {
        // SwiftUI 每次刷新都会把这一项重新算一遍；值没变就别再打 mpv 属性。
        // 以前每 250ms 重设一次 demuxer 缓存，慢源上会被反复打断，表现就是卡顿。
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

    /// 起播阶段只放 1 秒的预取窗口，首帧出来后再恢复长缓存。
    ///
    /// 慢源上直接把 `cache-secs` / 预读设成几万秒，会让「先填一大段缓存」和
    /// 「网速只有几百 KB/s」叠在一起，加载圈看起来一直不走；先让解码器拿到
    /// 1 秒数据出画面，再补后面的窗口。
    private func readAheadSeconds(for bytes: Int) -> String {
        guard bytes > PlaybackCachePolicy.lowMemoryBytes else { return "1" }
        return reportedFirstFrame ? "5" : "1"
    }

    /// `cache-secs` 会覆盖 `demuxer-readahead-secs`，起播时也要一起压低，
    /// 否则只改后者等于没改。
    private func cacheSeconds() -> String {
        reportedFirstFrame ? "36000" : "1"
    }

    /// 首帧之后才提高预取。低内存档的 readahead 仍保持 1 秒，不拿内存换平滑。
    private func promoteCacheAfterFirstFrame() {
        setOptionForPlayback("cache-secs", "36000")
        guard cacheBytes > PlaybackCachePolicy.lowMemoryBytes else { return }
        setOptionForPlayback("demuxer-readahead-secs", "5")
    }

    private var lastSnapshot = MPVSnapshot(
        time: 0, duration: 0, isPaused: true, isIdle: true, hasVideo: false, ended: false
    )
    /// 本次加载是否已经报过首帧。
    private var reportedFirstFrame = false
    /// 本次 loadfile 已经收到 START_FILE 前，不把旧画面当新一集首帧。
    private var awaitingFreshLoadVideo = false
    /// 逐次 loadfile 的编号；事件泵收到 START_FILE 后把它盖到快照上。
    private var loadIDSeed: UInt64 = 0
    private var pendingFreshLoadID: UInt64 = 0
    private var firstFrameLoadID: UInt64 = 0
    /// 当前媒体地址与请求头。断流自愈要复用同一组参数，不能只记裸 URL。
    private var currentSource: MPVPlaybackRequest?
    /// 清单预取的代号：快速换集时旧预取回来不能盖掉新一集。
    private var loadGeneration: UInt64 = 0
    /// 当前代理。预取走 URLSession、不认这个代理，设了代理就跳过预取直连内核。
    private var proxyURL: String?

    /// 已下发、还没回执的异步命令。
    private var pendingCommands: [UInt64: CommandRequest] = [:]
    /// 正在等的 `screenshot-raw`：回执回来时按命令号把原始帧交给对应的等待者。
    ///
    /// 用字典而不是单个槽：连点两下截图时第二下会把第一下的等待者挤掉，
    /// 被挤掉那条 `withCheckedContinuation` 再也没人 resume（它的超时兜底
    /// 拿的也是自己的 id，比不中），那条 task 就永久挂在那儿（Fuck 5017）。
    private var rawShotWaiters: [UInt64: CheckedContinuation<MPVRawFrame?, Never>] = [:]
    private var nextCommandID: UInt64 = 1
    /// 截图回执的超时。mpv 要从关键帧重解，网络流上慢；但这是单条命令、
    /// 回执到了才算，不用像原来那样两条路各等一轮，也不用给到几十秒。
    private static let screenshotTimeoutSeconds: Double = 10

    // MARK: - 生命周期

    /// 建 mpv 并把 gpu-next 的 MoltenVK swapchain 绑定到 CAMetalLayer。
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

        // gpu-next 经 MoltenVK 直接提交到 CAMetalLayer，不再建立 mpv_render_context。
        setOption("vo", "gpu-next")
        setOption("gpu-api", "vulkan")
        setOption("gpu-context", "moltenvk")
        setOption("fbo-format", "rgba16hf")
        // 3.0.4 起仅在设备支持画中画且开启「后台自动画中画」时强制覆盖为 screenshot-raw 可复制帧；
        // 关闭自动画中画时尊重用户选择的直通（零拷贝 vd-lavc-dr=yes）或非直通（videotoolbox-copy）模式。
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

        // 只留我们自己的控件：mpv 自带的 OSC、输入绑定、终端输出全关掉。
        setOption("input-default-bindings", "no")
        setOption("input-vo-keyboard", "no")
        setOption("terminal", "no")
        setOption("osd-level", "0")
        setOption("keep-open", "yes")
        setOption("idle", "yes")
        setOption("audio-display", "no")
        // 独占音频：mpv 的 audiounit 输出每次初始化音频都会自己重设一次会话类别，
        // 而它默认加的是 `mixWithOthers`——混音的会话不会被 iOS 当成「正在播放」，
        // 控制中心 / 锁屏那张卡就永远不出来。开了这个，它不再加 mixWithOthers。
        setOption("audio-exclusive", "yes")
        // 保留片源多声道布局（如 5.1/7.1），由系统 AudioUnit / 空间音频决定输出或下混。
        setOption("audio-channels", "auto-safe")
        setOption("scale", "spline36")
        setOption("cscale", "spline36")
        setOption("dscale", "mitchell")
        setOption("subs-fallback", "yes")
        setOption("deband", "no")
        setOption("dither-depth", "no")
        // 截图走 mpv 的软件取帧路径（LP 5002）：直接拿解码后的整帧，
        // 尺寸是片源分辨率，也不受 gpu-next 窗口输出和 fit/crop/stretch 影响。
        setOption("screenshot-sw", "yes")
        // 解复用缓存的档位规则沿用原版 Flutter（`playback_cache_policy.dart`），数值按 iOS 的
        // Jetsam 上限收小：常规前向 192 MiB + 后向 64 MiB，低内存模式降到 16 MiB + 4 MiB
        // （LP 5547）。取多少由 `PlaybackCachePolicy` 按档位和当前网络算，之后设置或
        // 网络变了走 `applyCacheSize()` 立刻改。
        setOption("demuxer-max-bytes", String(cacheBytes))
        setOption("demuxer-max-back-bytes", String(PlaybackCachePolicy.backBytes(forForwardBytes: cacheBytes)))
        // 原版 Flutter 的网络预取窗口。前向缓存上限只限制内存，时间窗口仍要足够长；
        // 3x 播放时默认窗口会很快耗尽，表现成频繁 core-idle。
        setOption("cache-secs", cacheSeconds())
        setOption("demuxer-readahead-secs", readAheadSeconds(for: cacheBytes))
        // 短超时并允许重连；关闭 FFmpeg 严格分片后缀校验（伪装后缀场景），
        // 同时恢复默认持久连接，避免多小分片 HLS 频繁新建连接引发卡顿。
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

        // C API 只接受一个级别，不接受 msg-level 的分模块语法。
        // 生产默认 warn 降低事件泵日志唤醒开销；接收端仍保持白名单、脱敏、限流，不开 HTTP debug。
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
        // 本地文件没有网络输入：泵里报的 cache-speed 是读盘速率，
        // 界面上会冒出一行假网速。泵拿不到 `currentSource`，所以在这里、
        // 快照交出去之前把速度置 0；快照字段的约定就是「本地文件时是 0」，
        // 口径和 `recoverFromStall` 那里认 fileURL 一致。
        if currentSource?.url.isFileURL == true {
            snapshot.downloadSpeed = 0
        }
        lastSnapshot = snapshot
        // 只有带本次 loadID 的快照才能消耗「等新文件」闩锁；beginLoad 合成的
        // .opening 仍带旧编号，不能让上一集残留的 hasVideo 提前报首帧。
        // 编号单调递增，比本次更大的编号只可能是内核自发 START_FILE 领的新号
        // （快速换集时两条 loadfile 被合并、或迟到 START_FILE），同样算新文件；
        // 死等相等会把闩锁永久闩住，首帧和缓存 promotion 再也走不到。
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

    /// 换集 / 首次起播。UA 与 Referer 规则站点校验，缺一不可。
    func load(_ request: MPVPlaybackRequest) {
        guard handle != nil else { return }
        loadGeneration &+= 1
        // 远程 m3u8 先用系统网络栈拉清单落盘：服务器用 brotli/zstd 压清单时
        // 内核 FFmpeg 解不开。预取失败回退原始地址，别挡能播的源。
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
        // FFmpeg 从本地文件继承的白名单只有 file、crypto、data，临时清单的网络分片要显式放行。
        // 直接设置解复用选项，用引号保住白名单里的逗号，不再套进 loadfile 的另一层键值列表。
        // 换回普通源时恢复默认，别把 file 协议放给普通网络清单。
        let lavfOptions = if HLSPlaylist.isSniffedFile(request.url) {
            "\(Self.baseLavfOptions),protocol_whitelist=\"file,http,https,tcp,tls,httpproxy,crypto,data\""
        } else {
            Self.baseLavfOptions
        }
        setOptionForPlayback("options/demuxer-lavf-o", lavfOptions)
        beginLoad(at: nil, isRecovery: false)
    }

    /// 兼容旧调用点：把分散的参数收成一个不可变请求值。
    func load(url: URL, referer: String?, userAgent: String?, cookie: String? = nil) {
        load(MPVPlaybackRequest(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookie: cookie
        ))
    }

    /// 换集 / 首次起播 / 断流恢复共用的请求头设置；整组头一起复用，不能只记裸 URL。
    private func applySourceHeaders(_ request: MPVPlaybackRequest, logStart: Bool = true) {
        // UA 和 Referer 走 mpv 自己的选项，不拼进 `http-header-fields`（LP 5504/5506）：
        // 那个选项是一串字段，拼字符串再交给 ffmpeg 时容易整条塞成一个带换行的头，
        // 服务器见到畸形请求就回 400——本地 curl 同样的头 200，手机内核 400 的差别
        // 就在这儿。UA / Referer 有专门选项，让库自己去拼。
        setOptionForPlayback("user-agent", request.userAgent ?? "")
        setOptionForPlayback("referrer", request.referer ?? "")
        // 只有 Cookie 非空时才用 header 字段（没有专门选项可替）。
        if let cookie = request.cookie, !cookie.isEmpty {
            setOptionForPlayback("http-header-fields", "Cookie: \(cookie)")
        } else {
            setOptionForPlayback("http-header-fields", "")
        }
        // 内核起播前把这次带过去的头记一行（Fuck 5487）：登录态有没有送到，
        // 看一眼运行日志就知道，不用在界面上猜是站点限了还是 Cookie 没带上。
        // 只记名字和个数，值不落盘。
        let cookieCount = (request.cookie ?? "").split(separator: ";")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        guard logStart else { return }
        KazumiLogBuffer.shared.append(
            "内核起播 host=\(request.url.host() ?? "-") cookie=\(cookieCount)个 referer=\(request.referer == nil ? "无" : "有") ua=\(request.userAgent == nil ? "无" : "有")",
            category: .player
        )
    }

    /// 同一集的请求头（例如登录态 Cookie）刷新了：只更新恢复用的完整请求，
    /// 不重开文件、不改播放意图，避免用户暂停时被从头拉起。
    func updatePlaybackRequest(_ request: MPVPlaybackRequest) {
        guard handle != nil else { return }
        // 当前放的是预取落盘的清单时，请求头刷新不能把地址换回远程压缩清单，
        // 不然断流恢复会重新撞上解不开的压缩。只换头、留本地清单地址。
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

    /// 已经有当前源、可以接受断流恢复。本地文件、未 load 过的引擎返回 false。
    var hasLoadedSource: Bool { handle != nil && currentSource != nil }

    /// loadfile 前统一复位本次加载状态；恢复播放时只把 pause 放开，
    /// 不碰 `wantsPlaying`，避免用户暂停态被自愈重新拉起来。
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
            // mpv 0.38+ 的第四参数必须带一个被忽略的 index；-1 表示不用插入位置。
            args.append(contentsOf: ["-1", "start=\(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds))"])
        }
        // loadfile 的回执要等文件真正打开（慢源可能十几秒），不能套 20 秒人工超时：
        // 超时会把 FIFO 里的编号撤掉，迟到的 START_FILE 就会领到下一次加载的编号。
        // 真正的失败由 mpv 回执或 stop() 收口。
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
        // 命令没被内核接受就不会有 START_FILE，编号和首帧闩锁都必须一起撤掉；
        // 留着闩锁会让后面所有快照都因 loadID 对不上而永远报不了首帧。
        if pendingFreshLoadID == loadID {
            pendingFreshLoadID = 0
            awaitingFreshLoadVideo = false
        }
        log("loadfile 回执失败 loadID=\(loadID)：\(String(cString: mpv_error_string(status)))")
    }

    /// 表面层确认断流并过了冷却 / 次数闸门后，用新连接重载同一地址续播。
    /// 返回 false 表示本次根本没有提交命令；模型不能提前消耗恢复额度或清就绪态。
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

    /// 模拟器固定软解；真机按开关与所选模式初始化。
    static func hwdec(enabled: Bool, mode: HardwareDecodeMode) -> String {
        #if targetEnvironment(simulator)
        return "no"
        #else
        return enabled ? mode.rawValue : "no"
        #endif
    }

    /// PiP 的 screenshot-raw 连续帧要求可复制 VideoToolbox 输出。手动按钮常驻，
    /// 设备支持画中画时就固定按可复制帧建内核，自动开关关着也一样。
    private static func effectiveHWDec(requested: String, pictureInPictureEnabled: Bool) -> String {
        #if targetEnvironment(simulator)
        return "no"
        #else
        guard pictureInPictureEnabled, requested != "no" else { return requested }
        return HardwareDecodeMode.videotoolboxCopy.rawValue
        #endif
    }

    /// Stops or restores the window VO. PiP frames come from screenshot-raw, so
    /// replacing gpu-next with null stops CAMetalLayer presentation without
    /// starving the sample-buffer window.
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

    /// 回前台 / 视图上窗 / 画中画等突变时刷新一次 drawable 尺寸，让
    /// MoltenVK 按当前 bounds 重新出图。转屏不要走这里立即重建 VO，
    /// 那条路由容器的 32ms 去抖统一提交，尺寸一停稳就只重建一次。
    func requestRender() {
        guard !renderingLocked else { return }
        metalView?.setNeedsLayout()
        metalView?.updateDrawableSize()
        reconfigureVideoOutputForSurfaceResize()
    }

    /// Metal 层尺寸变化后只重建视频输出，让 gpu-next 重新读取 drawableSize。
    /// 两个列表都会优先选择 gpu-next；交替写入是为了触发 mpv 的 UPDATE_VO，
    /// 不重载视频轨，也不动音频和播放进度。
    private var usesFallbackVideoOutputList = false

    func reconfigureVideoOutputForSurfaceResize() {
        // 换集后 reportedFirstFrame 会先归零；旧一集的 hasVideo 还在时不要
        // 在加载途中重建 VO，否则转屏会拿旧画面尺寸去撑新窗口。
        guard handle != nil, lastSnapshot.hasVideo, reportedFirstFrame, !renderingLocked else { return }
        usesFallbackVideoOutputList.toggle()
        setOptionForPlayback(
            "options/vo",
            usesFallbackVideoOutputList ? "gpu-next,null" : "gpu-next"
        )
    }

    func setSpeed(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        // libmpv 的 C API 不接受 NULL handle；Swift 把它导成 Optional，不 guard 就
        // 会在引擎 stop() 之后静默传 nil 进去，内核里直接解引用崩掉。
        guard let handle else { return }
        var value = Double(rate)
        mpv_set_property(handle, "speed", MPV_FORMAT_DOUBLE, &value)
    }

    /// 桌面端（Mac Catalyst / 指针滑块）与键盘音量调节：0…1 映射到 mpv 0…100 音量。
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
        // 走异步命令表：断流时 `mpv_command` 的同步 seek 会等 demuxer 锁，
        // 在主线程上拖一下就卡住界面。命令仍然按提交顺序执行。
        //
        // `exact` 不能省：只写 `absolute` 时精度跟着 mpv 的 `--hr-seek` 默认值走，
        // 会落到目标**之前**那个关键帧上——AniSkip 跳片头 / 片尾时就成了「没到点就
        // 提前到了」，而且不同片源的关键帧间隔不一样，快慢不一致。
        submitAsyncCommand(
            "seek",
            [String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), time), "absolute+exact"]
        ) { [weak self] status in
            guard let self else { return }
            guard status >= 0 else {
                self.log("seek 失败 code=\(status) t=\(time)")
                return
            }
            // 落点跟目标比一次（毫秒级）：跳 AniSkip 之后就能在播放器日志里确认
            // 真的落在 AniSkip 给的 endTime 上，而不是前一个关键帧。
            guard let landed = self.currentTimePosition else { return }
            let delta = landed - time
            // 只有真偏了才写日志：拖进度条一下就是几十次 seek，全记会刷屏。
            guard abs(delta) > 0.05 else { return }
            self.log(
                "seek 落点偏了 目标=\(String(format: "%.3f", time)) "
                    + "实际=\(String(format: "%.3f", landed)) "
                    + "差=\(String(format: "%.3f", delta))"
            )
        }
    }

    /// 内核当前的媒体时间（秒）。读不到返回 nil。
    var currentTimePosition: Double? {
        guard let handle else { return nil }
        var value = Double(0)
        guard mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &value) >= 0 else { return nil }
        return value.isFinite ? value : nil
    }

    /// 已缓冲到的位置（进度条的缓冲段）。读不到就返回 0。
    /// 当前播放是不是本地文件（嗅探清单落盘的临时文件不算，分片仍走网络）。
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

    /// 这一集文件的编码规格。
    ///
    /// 一律按字符串读：mpv 会把数值属性转成文本，省得每种类型各写一遍解析。
    /// 取不到的属性留 nil，由页面补「—」。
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

    /// mpv 现在真正挂着的着色器个数（读 `glsl-shaders` 属性本身，不是我们打算挂几个）。
    /// 「播放信息」里那一行用它，才能分清「没挂上」和「挂了但看不出」。
    ///
    /// 按节点数组数，不按逗号切字符串：列表属性用字符串取回来时的拼接方式取决于
    /// mpv 的打印实现，拿它当分隔符数个数是在猜。
    func appliedShaderCount() -> Int {
        guard let handle else { return 0 }
        var node = mpv_node()
        guard mpv_get_property(handle, "glsl-shaders", MPV_FORMAT_NODE, &node) >= 0 else { return 0 }
        defer { mpv_free_node_contents(&node) }
        if node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list {
            return Int(list.pointee.num)
        }
        // 退路：真拿成字符串了，就按逗号数（着色器路径里不会有逗号）。
        if node.format == MPV_FORMAT_STRING, let text = node.u.string {
            return String(cString: text).split(separator: ",").filter { !$0.isEmpty }.count
        }
        return 0
    }

    /// 读一个字符串属性。mpv 分配的那块内存必须还回去，否则每开一次信息页漏一点。
    private func stringProperty(_ name: String) -> String? {
        // 崩溃栈那一帧：画中画取帧任务恢复时引擎已 stop()，nil handle 被传给
        // mpv_get_property，libmpv 在 +0x48 解引用 NULL。读不到就当没这个值。
        guard let handle else { return nil }
        var raw: UnsafeMutablePointer<CChar>?
        guard mpv_get_property(handle, name, MPV_FORMAT_STRING, &raw) >= 0, let raw else {
            return nil
        }
        defer { mpv_free(raw) }
        let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 24.000000 → "24 fps"，23.976 → "23.976 fps"：去掉小数末尾的零，最多留三位。
    private static func formatFrameRate(_ text: String) -> String? {
        guard let fps = Double(text), fps > 0 else { return nil }
        var value = String(format: "%.3f", fps)
        if value.contains(".") {
            while value.hasSuffix("0") { value.removeLast() }
            if value.hasSuffix(".") { value.removeLast() }
        }
        return "\(value) fps"
    }

    /// mpv 给的是 bps，按 kbps 取整显示（不写小数）。
    private static func formatBitrate(_ text: String) -> String? {
        guard let bps = Double(text), bps > 0 else { return nil }
        return String(format: "%.0f kbps", bps / 1000)
    }

    /// 48000 → "48 kHz"，44100 → "44.1 kHz"。
    private static func formatSampleRate(_ text: String) -> String? {
        guard let rate = Double(text), rate > 0 else { return nil }
        let khz = rate / 1000
        let value = rate.truncatingRemainder(dividingBy: 1000) == 0
            ? String(format: "%.0f", khz)
            : String(format: "%.1f", khz)
        return "\(value) kHz"
    }

    // MARK: - 超分着色器

    /// 挂上一整串 Anime4K 着色器，顺序就是数组顺序（照 main 的管线）。
    /// 通过单次异步 `mpv_set_property_async` 提交 `MPV_FORMAT_NODE_ARRAY`，
    /// 避免在主线程连续同步下发 7 次 `mpv_command` 阻塞 UI。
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

    /// 抓当前这一帧，mpv 直接出 PNG 写临时文件（LP 4695）。
    ///
    /// 返回 `(文件, 给用户看的那句话)`：拿到文件时那句是成功细节（尺寸、多少毫秒），
    /// 没拿到时那句就是失败原因，直接进 toast。
    ///
    /// 跟原来那版的区别：
    ///  1) 走 `mpv_command_async` + `COMMAND_REPLY`，命令真回复了才算成，不再用
    ///     「每 50 毫秒看一眼文件在不在、最多 2 秒」那种固定延时去猜（LP 4695 第 4 条）。
    ///  2) 主线程只发命令、只等回执，mpv 重解码那几秒不在主线程上卡着（Fuck 4696）。
    ///  3) `video` 标志：只要视频画面，不含字幕、不含 OSD，分辨率是片源的原始分辨率。
    ///     失败就报错，不退回不带标志那条（见下面那段注释）。
    /// 截图主路（LP 5012，参考 main）：`screenshot-raw` 取**解码后的原始帧**。
    ///
    /// 这条路不经过窗口/渲染层，所以尺寸永远是片源分辨率，跟横竖屏、跟
    /// 适应/裁切/拉伸都无关。main 用的是 media_kit 那层原生取帧，底层就是这条命令。
    func captureFrameToFile() async -> (url: URL?, note: String) {
        let raw = await captureRawFrame()
        if let url = raw.url { return (url, raw.note) }
        log(raw.note)

        // 第二选择：临时关闭 screenshot-sw，让 vo=gpu-next 直接在 GPU 侧按片源分辨率
        // 读回纯视频帧（video 标志，不含字幕与 OSD）。直通硬件帧无需切换解码器、零卡顿。
        let viaVO = await captureFrameViaVO()
        if let url = viaVO.url { return (url, viaVO.note) }
        log(viaVO.note)

        // 第三选择：仅在直通硬解且 GPU VO 出图也失败时，临时切到 videotoolbox-copy +
        // vd-lavc-dr=no 重取原始帧；PiP 的 33ms feed 从不走本方法。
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

    /// `screenshot-raw` → CGImage → PNG 临时文件。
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
        // 刚切到 videotoolbox-copy 时当前显示帧可能仍是上一帧零拷贝表面，短等一帧再补取一次。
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

    /// 下发 `screenshot-raw video`，等回执里的那块帧。
    /// 返回的媒体时间是在命令**下发前**读的：回执本身要 16–33ms，若等回执后再取 time-pos，
    /// 30Hz 节拍里相邻两拍会读到几乎同一个值，被去重逻辑隔拍丢掉（约 15Hz）。
    private func rawScreenshot(
        timeout: Double = 20,
        pictureInPicture: Bool = false
    ) async -> (frame: MPVRawFrame?, capturedMediaTime: Double, paused: Bool) {
        guard let handle else { return (nil, .nan, true) }
        let countPictureInPicture = pictureInPicture && pictureInPictureFrameFeedActive
        let timing = pictureInPicture ? pictureInPictureTiming() : nil
        let id = countPictureInPicture ? (nextCommandID | Self.pipCommandMarker) : nextCommandID
        nextCommandID += 1

        // 参数是 node 数组：["screenshot-raw", "video"]。mpv 只在调用期间用这些字符串
        // 和 node，所以调用完就能放。
        let commandName = strdup("screenshot-raw")!
        let modeName = strdup("video")!
        // 活动画中画优先请求 BGRA：它与 CVPixelBuffer 的 32BGRA 内存布局一致。
        // 老内核明确拒绝第三参数后，后续固定退回默认 bgr0。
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
                // 参数表：node 数组。`mpv_command_node_async` 会在返回前把参数拷走，
                // 所以这块栈上的东西出了作用域也能放。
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
            // 跟其他异步命令一样的超时：放走等待者，不让截图那条任务挂死。
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if rawShotWaiters[id] != nil, var submission = pipRawShotSubmissions[id],
                   pictureInPictureFrameFeedActive, submission.generation == pipWindowGeneration {
                    pipStatistics.timeout += 1
                    submission.timedOut = true
                    pipRawShotSubmissions[id] = submission
                    // Bound late-reply evidence even when mpv never replies.
                    let expired = pipRawShotSubmissions.filter { $0.value.timedOut }
                    if expired.count > 64, let oldest = expired.keys.min() {
                        pipRawShotSubmissions.removeValue(forKey: oldest)
                        pipStatistics.evictedTimeout += 1
                    }
                }
                // 超时不是格式不兼容；丢掉探测标记并结束本轮，避免无回执时集合增长。
                pipBGRACommandIDs.remove(id)
                finishRawShot(id: id, frame: nil)
            }
        }
        return (frame, timing?.time ?? .nan, timing?.paused ?? true)
    }

    /// 迟到的取帧任务还能不能往下走：内核还在，而且还是它出发时那一代。
    /// 纯函数，让单元测试不用起一个真的 mpv 也能锁住这条时序。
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

    /// 画中画取帧：直接读解码后的原始帧，不依赖窗口或 Metal drawable。
    /// 0.25 秒拿不到就放走本轮，不让慢回执把 33ms 节拍压到 4fps。
    func captureRawFrameForPictureInPicture() async -> PiPCapturedFrame? {
        // 播放页退场 / 换集会在 await 期间 stop()：handle 被 mpv_terminate_destroy
        // 并置 nil，而画中画的取帧 Task 是之前挂起、现在才恢复的。进、出每个
        // await 都查一次，别让迟到的任务再碰已销毁的句柄（包括下面那两条诊断日志）。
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
        // 第三参数在当前内核明确回错时立刻用旧式两参数补一次；之后不再探测。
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

    /// 画中画时间轴：直接读内核当前时间与暂停状态。
    func pictureInPictureTiming() -> (time: Double, paused: Bool) {
        guard let handle else { return (0, true) }
        var time = Double(0)
        mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &time)
        var paused: Int32 = 0
        mpv_get_property(handle, "pause", MPV_FORMAT_FLAG, &paused)
        return (time.isFinite ? max(0, time) : 0, paused > 0)
    }

    /// 第二选择：让 VO 出图（`screenshot-to-file … video`）。
    private func captureFrameViaVO() async -> (url: URL?, note: String) {
        let started = Date()
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("kazumi-shot-\(UUID().uuidString).png")

        // `video` 标志：只要视频画面，不含字幕、不含 OSD，分辨率是片源的原始分辨率。
        //
        // 失败后**不**退回不带标志那条：不带标志时 mpv 默认把字幕烧进图里，而这个引擎
        // 从头到尾没设过 `sid`，流里只要有内嵌字幕轨它就会自动选中——那正是第 1 条
        // 明令不要的（Fuck 4704）。所以失败就报错，让人看见，不偷偷出一张带字幕的图。
        // 内核启动时设了 screenshot-sw=yes，直通硬件帧走软件路径会直接报 -12；
        // 这里临时关掉 screenshot-sw 让 vo=gpu-next 走 GPU 离屏读回，结束后恢复。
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
        // 片源尺寸一起写进这行：两个数一样才是「完整的一帧」，比片源小就说明还是被
        // 渲染层按窗口裁过（LP 5002 就是靠这一行定性的）。
        let sourceText = lastSnapshot.videoWidth > 0 && lastSnapshot.videoHeight > 0
            ? "，片源 \(Int(lastSnapshot.videoWidth))×\(Int(lastSnapshot.videoHeight))"
            : ""
        let note = "截图成功：\(sizeText)\(sourceText)，\(Int(Date().timeIntervalSince(started) * 1000)) 毫秒"
        log(note)
        return (path, note)
    }

    /// 只读 PNG 头部拿像素尺寸，不解码整张图。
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

    /// 兼容旧调用点：读回内存。截图本身不再走这条（写文件再存相册更省）。
    func captureFrame() async -> (image: UIImage?, note: String) {
        let (url, note) = await captureFrameToFile()
        guard let url, let data = try? Data(contentsOf: url) else {
            return (nil, note)
        }
        let image = UIImage(data: data)
        try? FileManager.default.removeItem(at: url)
        return (image, note)
    }

    /// CGImage → PNG，走 UIKit 的编码器（Catalyst 同样可用）。
    nonisolated static func pngData(from image: CGImage) -> Data? {
        UIImage(cgImage: image).pngData()
    }

    /// 取帧 → CGImage → PNG → 写临时文件：是 nonisolated async，调用方
    /// await 时在通用执行器上跑。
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
        // 先作废这一代并立即解绑主线程持有的句柄与视图：
        // 挂起的取帧任务恢复时立即看到 handle == nil，且主线程无需同步等待 mpv 线程退出。
        kernelGeneration &+= 1
        eventPumpGeneration &+= 1
        loadGeneration &+= 1
        let detachedPump = pump
        pump = nil
        let detachedHandle = handle.map(SendableMPVHandle.init)
        handle = nil
        metalView = nil
        // 引擎要没了，还等着的命令不能继续挂着。
        failPendingCommands(-1)
        pipBGRACommandIDs.removeAll(keepingCapacity: true)
        // 换集 / 退场后重新开始一轮：旧引擎留下的「缺帧计时」不该让新内核
        // 一开机就走到诊断分支，也不该让迟到的取帧任务接着算。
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

    /// 包括属性、命令和代理提示在内，交给上层前统一脱敏。
    private func log(_ message: String) {
        emitSanitizedLog(MPVDiagnostics.sanitize(message))
    }

    /// 供已由 `MPVDiagnostics` / `MPVEventPump` 完成脱敏的日志直通上层，避免重复正则扫描。
    private func emitSanitizedLog(_ safe: String) {
        if !safe.isEmpty { onLog?(safe) }
    }

    /// 代理地址（LP 5331：设置里手填的那个）。`nil` 表示不走代理，把选项清掉。
    ///
    /// libmpv 不认 iOS 的系统代理（App 也拿不到代理软件在 HTTP 模式下的端口），
    /// 所以只能由调用方交进来。
    /// 这个选项是运行期可改的，正在放的那一集改了设置也会对后续请求生效。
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

    /// 播放中改的选项（画面填充方式这类）：走属性，当场生效。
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

    /// 异步命令：把命令丢进 mpv 就走，等事件泵里那条 `COMMAND_REPLY` 回来再继续。
    ///
    /// 为什么不用同步 `mpv_command`：截图和 loadfile 都可能等网络/关键帧；同步调用会
    /// 把主线程一起卡住（MPVEngine 整个是 @MainActor）。
    /// 返回错误码（>= 0 成功），-1 表示引擎还没起来，-2 表示超时。
    func runAsyncCommand(_ name: String, _ args: [String?] = []) async -> Int32 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
            _ = submitAsyncCommand(name, args) { status in
                continuation.resume(returning: status)
            }
        }
    }

    /// 立即返回命令是否已被 libmpv 接受；最终回执由 completion 交回主 actor。
    /// loadfile 用这条路径，既不在主线程同步等待，又能让恢复状态机区分 no-op/提交失败。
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

    /// 回执落地：把 C 字符串释放、把等待者放走。只认一次（重复回执直接忽略）。
    private func finishCommand(id: UInt64, error: Int32) {
        guard let request = pendingCommands.removeValue(forKey: id) else { return }
        for pointer in request.strings { free(pointer) }
        request.waiter.resume(error)
    }

    /// Receipt is measured at MainActor delivery, not capture's optional result.
    /// eventAt is dequeue-before-copy; copiedAt closes the event-owned node copy.
    /// submit->event includes mpv work + pump wait, NOT a pure decoder timing.
    private func recordPictureInPictureReply(
        id: UInt64, frame: MPVRawFrame?, eventAt: Double, copiedAt: Double, window: UInt64
    ) {
        guard pictureInPictureFrameFeedActive, window == pipWindowGeneration,
              (id & Self.pipCommandMarker) != 0,
              (id & ~Self.pipCommandMarker) >= pipWindowFirstCommandID else { return }
        pipStatistics.reply += 1
        guard let submission = pipRawShotSubmissions.removeValue(forKey: id) else {
            // mpv emits one reply per accepted command. An absent marked current-window
            // ID has only lost its timeout timestamp: count late, but do not invent latency.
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

    /// 取帧回执落地：把原始帧交给等待者（没拿到就是 nil）。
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

    /// 收尾：把还在等的命令全放走，避免有 task 永远挂着。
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

/// 一条异步命令的等待者。回执和超时都会来敲门，只能认一次。
/// 只在主线程上动。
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
    /// 自己 strdup 出来的命令字符串，回执或超时到了才能释放。
    let strings: [UnsafeMutablePointer<CChar>]
}

/// 跨队列移交已解绑的 `mpv_handle` 仅用于后台销毁。
private struct SendableMPVHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// 在 mpv 自己的线程上收事件，攒成快照再递回主线程。
final class MPVEventPump: @unchecked Sendable {
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private let mpv: OpaquePointer
    private let queue = DispatchQueue(label: "kazumi.mpv.events", qos: .userInteractive)
    private let onSnapshot: @Sendable (MPVSnapshot) -> Void
    private let onLog: @Sendable (String) -> Void
    /// 异步命令的回执：`(reply_userdata, 错误码)`，错误码 >= 0 就是成了。
    /// 走 mpv 自己的线程，进来先跳回主线程再唤醒等待者。
    /// 两个回调都和 onSnapshot 一样在 init 时定死：赋值在主线程、调用在事件队列，
    /// 做成 `let` 就没有跨线程读写，不靠「start 前赋值、之后不再改」的约定。
    private let onCommandReply: @Sendable (UInt64, Int32, MPVRawFrame?, Double, Double, UInt64) -> Void
    private let onPictureInPictureStatistics: @Sendable (UInt64) -> Void
    private var running = false
    private var ticker: DispatchSourceTimer?
    // All timer/mode/statistics state is confined to the existing event queue.
    private var pictureInPictureFrameFeedActive = false
    private var pipWindowGeneration: UInt64 = 0
    private var lastSnapshotAt = 0.0
    private var pipLastSummaryAt = 0.0
    private var pipLastPollAt: Double?
    private var pipDrainStatistics = (
        callback: 0, poll: 0, intervals: 0,
        intervalSum: 0.0, intervalMin: Double.infinity, intervalMax: 0.0
    )
    private var pipReferenceCodec: String?
    // Keys can only come from the fixed decoder-reference families below.
    private var pipReferenceErrors: [String: Int] = [:]
    /// 最近一次加载失败的原因；成功起播后清掉。
    private var lastError: String?
    /// 只保存已脱敏的 error / fatal 摘要，报错提示也不能携带凭据。
    private var lastCoreErrorText: String?
    private var diagnostics = MPVDiagnostics()
    /// 这一集的格式参数只记一次。
    private var loggedVideoInfo = false
    /// 这次加载走到哪一步（LP 4818）。只在事件泵自己的队列上读写。
    private var loadPhase: MPVLoadPhase = .idle
    /// 这次加载里，第一份视频参数快照有没有到。
    private var firstFrameRendered = false
    /// 本次加载的起始进度。start=600 这类原位恢复不能用绝对 0.1 秒判首帧。
    private var playbackStartTime = 0.0
    /// 当前 START_FILE 对应的 loadID。每条已接受的 loadfile 按下发顺序排队，
    /// 快速换源时不能用单个 pending 槽覆盖前一条，否则旧源的 START_FILE
    /// 会错误认领最新 loadID，短暂把旧画面当成新一集。
    private struct PendingLoad {
        let id: UInt64
        let playbackStartTime: Double
    }
    private var activeLoadID: UInt64 = 0
    private var pendingLoads: [PendingLoad] = []
    /// 当前 loadID 是否已经收到新文件的视频参数重配事件。
    private var videoParamsFresh = false
    /// 本轮 START_FILE 之后是否见过一次「没有视频」的快照；只有先确认旧文件画面已清掉，
    /// FILE_LOADED 才能拿来当 fresh 的兜底，不拿上一集残留参数冒充新一集。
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
        // 状态型属性一变就唤醒；`time-pos` 每帧都会变，不放进监听避免每秒数十次无效唤醒，由 250ms 定时器读取。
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
        // Wakeup remains the fast path; the same timer drains missing notifications.
        // PiP changes ONLY fallback event drain to 16ms; full snapshots stay 250ms.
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
        // Timer cancellation and running must use the same queue as every drain.
        // Queued wakeups/ticks then see false before the caller destroys mpv.
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            stopOnQueue()
        } else {
            queue.sync { stopOnQueue() }
        }
    }

    /// 异步在事件队列上停泵并在完成后回调，避免阻塞主线程。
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
            pipReferenceErrors.removeAll(keepingCapacity: true)
            refreshPictureInPictureReferenceCodec()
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
        reportPictureInPictureReferenceErrors(final: true)
    }

    private func reportPictureInPictureReferenceErrors(final: Bool) {
        // Cumulative per mode window, INCLUDING the first printed occurrence.
        // A 5s report never resets counts or prints the first event again.
        for family in pipReferenceErrors.keys.sorted() {
            log("画中画解码参考帧错误 \(final ? "最终" : "5s累计") window=\(pipWindowGeneration) class=\(family) total=\(pipReferenceErrors[family] ?? 0)（含首条）")
        }
    }

    private func refreshPictureInPictureReferenceCodec() {
        pipReferenceCodec = nil
        guard let raw = mpv_get_property_string(mpv, "video-format") else { return }
        defer { mpv_free(raw) }
        let codec = String(cString: raw)
        if codec == "hevc" || codec == "h264" { pipReferenceCodec = codec }
    }

    private func suppressRepeatedPictureInPictureReferenceError(
        prefix: String, level: String, text: String
    ) -> Bool {
        guard pictureInPictureFrameFeedActive,
              prefix == "ffmpeg/video", level == "error" else { return false }
        // FFmpeg n9.0.2 decoder reference-frame/POC/RPS AV_LOG_ERROR families.
        // Exact fixed text, or canonical %d only; arbitrary similar errors pass through.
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
        if pipReferenceCodec != codec { refreshPictureInPictureReferenceCodec() }
        guard pipReferenceCodec == codec else { return false }
        let key = "\(codec): \(family)"
        pipReferenceErrors[key, default: 0] += 1
        return pipReferenceErrors[key, default: 0] > 1
    }

    /// 引擎要开始新的一次加载了（换集 / 重试 / 换源）。
    /// loadID 先挂到 pending，等 mpv 真发 START_FILE 才成为 active，
    /// 这样 beginLoad 合成的 .opening 不会带新编号去骗过首帧门。
    func beginLoad(loadID: UInt64, playbackStart: Double? = nil) {
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(queue) {
            beginLoadOnQueue(loadID: loadID, playbackStart: playbackStart)
        } else {
            // 必须在 loadfile 命令下发前把编号放进队列；否则 mpv 可能先发
            // START_FILE，事件泵会把它当成自发换文件并自造一个 loadID。
            queue.sync { beginLoadOnQueue(loadID: loadID, playbackStart: playbackStart) }
        }
    }

    private func beginLoadOnQueue(loadID: UInt64, playbackStart: Double?) {
        guard running else { return }
        pipReferenceCodec = nil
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

    /// 第一份视频参数快照已经拿到（由引擎在主线程调）。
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
                reportPictureInPictureReferenceErrors(final: false)
                onPictureInPictureStatistics(pipWindowGeneration)
            }
        }
        while true {
            guard let event = mpv_wait_event(mpv, 0) else { return }
            let id = event.pointee.event_id
            if id == MPV_EVENT_NONE { break }
            if id == MPV_EVENT_SHUTDOWN { return }
            if id == MPV_EVENT_START_FILE {
                // 开始打开文件：圈从现在开始转（LP 4818 第 2 条）。
                // 有 pending 就用引擎给的编号；内核自行换文件时自己递增。
                // 只有这一刻之后发出的快照才算新 loadID。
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
                pipReferenceCodec = nil
                firstFrameRendered = false
                videoParamsFresh = false
                loggedVideoInfo = false
                lastCoreErrorText = nil
                sawVideoClearedSinceStart = false
                fileLoadedAt = 0
            }
            if id == MPV_EVENT_VIDEO_RECONFIG {
                // video-params 属于当前 loadID 的新文件；此前同编号快照可能还残留旧画面。
                videoParamsFresh = true
            }
            if (id == MPV_EVENT_FILE_LOADED || id == MPV_EVENT_PLAYBACK_RESTART),
               !videoParamsFresh,
               activeLoadID != 0,
               sawVideoClearedSinceStart,
               currentVideoParamsAvailable() {
                // 有些版本/原位重载不会再发 VIDEO_RECONFIG。先见过旧画面被清掉，
                // 再由绑定当前 loadID 的文件/起播事件确认，参数才属于这一集。
                videoParamsFresh = true
                log("当前 loadID=\(activeLoadID) 未收到 VIDEO_RECONFIG，已由文件/起播事件确认视频参数")
            }
            if pictureInPictureFrameFeedActive,
               id == MPV_EVENT_FILE_LOADED || id == MPV_EVENT_VIDEO_RECONFIG {
                refreshPictureInPictureReferenceCodec()
            }
            if id == MPV_EVENT_FILE_LOADED {
                if fileLoadedAt == 0 { fileLoadedAt = drainAt }
                // 文件打开了不等于有画面：不在这儿收圈，往后推到「等首帧」
                // （LP 4818 第 3 条）。
                if loadPhase == .opening { loadPhase = .awaitingFirstFrame }
            }
            if id == MPV_EVENT_PLAYBACK_RESTART {
                // 起播 / seek 完都会来这条。起播时推进到「等首帧」，
                // seek 时相位已经是 playing，不动——别让 seek 误触发首帧逻辑
                // （LP 4818 第 4、7 条）。
                if loadPhase == .opening { loadPhase = .awaitingFirstFrame }
            }
            if id == MPV_EVENT_END_FILE, let raw = event.pointee.data {
                // 播完 / 出错：加载状态清掉，别让圈挂在那儿转（LP 4818 第 8 条）。
                loadPhase = .idle
                videoParamsFresh = false
                let endFile = UnsafeMutablePointer<mpv_event_end_file>(OpaquePointer(raw))
                if endFile.pointee.reason == MPV_END_FILE_REASON_ERROR {
                    let message = String(cString: mpv_error_string(endFile.pointee.error))
                    // 画面上那行内核日志已经拿掉了（LP 4810），所以这里必须给一句人话：
                    // 内核报的是英文（`Failed to open ...`），翻成用户看得懂的原因。
                    // 日志与错误详情都只用脱敏后的文本。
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
                let suppress = suppressRepeatedPictureInPictureReferenceError(
                    prefix: prefix, level: level, text: text
                )
                if let receipt = diagnostic.receipt { emitSanitizedLog(receipt) }
                if let line = diagnostic.line, !suppress { emitSanitizedLog(line) }
                if let errorText = diagnostic.errorText {
                    lastCoreErrorText = errorText
                }
            }
            if id == MPV_EVENT_COMMAND_REPLY {
                // 异步命令做完了。`reply_userdata` 就是发命令时给的那个号，
                // 错误码在 event.error 上（>= 0 成功）。
                //
                // 回执里还可能带一个 node（`screenshot-raw` 的原始帧就在里面）。
                // 这个 node 只在处理事件这一刻有效，所以当场拷成 `MPVRawFrame`。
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
        // Every drain entry empties events/replies, but full property reads and
        // onSnapshot together are independently capped at 250ms, including wakeup.
        let snapshotAt = ProcessInfo.processInfo.systemUptime
        guard snapshotAt - lastSnapshotAt >= 0.25 else { return }
        lastSnapshotAt = snapshotAt
        var snap = snapshot()
        snap.loadID = activeLoadID
        // 在读取 snap.hasVideo 之前先记录「旧画面已清掉」这一事实，供 FILE_LOADED
        // 之后的事件兜底使用。
        if !snap.hasVideo { sawVideoClearedSinceStart = true }
        if !videoParamsFresh,
           loadPhase == .awaitingFirstFrame,
           fileLoadedAt > 0,
           snapshotAt - fileLoadedAt >= 0.3,
           !snap.isPaused,
           snap.hasVideo,
           currentVideoParamsAvailable(),
           snap.time > playbackStartTime + 0.1 {
            // 最后一层兜底：文件已打开、时间轴也确实从本集起点走起来了，
            // 说明画面属于当前 loadID。只在前两层都没拿到 VIDEO_RECONFIG 时用。
            videoParamsFresh = true
            log("当前 loadID=\(activeLoadID) 以时间轴推进确认首帧视频参数")
        }
        snap.freshVideoParams = videoParamsFresh && snap.hasVideo
        // 「自动播放真的起来了」的两个判据，满足一个就算（LP 4820）：
        // 一是第一份视频参数快照已经到了，二是时间轴真的在推进（没暂停、time-pos 走起来了）。
        // 后者兜住「帧画出来了但首帧回调没轮到」这种情况。
        if loadPhase == .awaitingFirstFrame {
            if firstFrameRendered || (!snap.isPaused && snap.time > playbackStartTime + 0.1) {
                loadPhase = .playing
            }
        }
        if snap.freshVideoParams { lastError = nil }
        // 第一帧出来的时候把源的真实格式记下来：位深、矩阵、范围这三样
        // 直接决定颜色对不对，pixelformat 里带 10 就是 10bit 片源。
        // 只在**真取到值**之后才打印一次（Fuck 5592 指出来的）。
        // 原来只判 `hasVideo`，而它只代表 `video-params` 这个节点存在——节点刚出现
        // 那一拍里 pixelformat / 颜色三件套 / hwdec-current 还都是空的，于是整行
        // 变成 `px=? 矩阵=? 原色=? 伽马=? 位深=? hwdec=?`，等于没打。
        // 现在取空就等下一拍（250ms 一拍）再取，直到取到为止。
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
        // 画面尺寸：dwidth/dheight 是「实际显示」的尺寸（anamorphic 也算过），
        // 拿不到就退回 width/height。全 0 表示还没有画面，上层回落到整块容器。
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

    /// 当前的下载速度（字节/秒）。
    ///
    /// 先问 `demuxer-cache-state/raw-input-rate`：它是网络输入这一拍的原始速率，
    /// 会跟着源站限速上下变；`cache-speed` 更像缓存的平均填充速度，慢源上容易
    /// 长时间停在同一个数字（「554 KB/s 不动」就是这么来的）。
    /// `raw-input-rate` 个别内核版本没有值，再退回 `cache-speed`。
    /// 两个都拿不到就是 0：界面上不显示网速。
    private func downloadSpeed() -> Double {
        // 注意：这里只报内核缓存的原始速率——泵拿不到 `currentSource`
        //（那是 MPVEngine 上的私有状态）。本地文件（file://）的网速归零
        // 在 MPVEngine.apply(_:) 里做，快照交出去之前置 0。
        var raw = Int64(0)
        if mpv_get_property(mpv, "demuxer-cache-state/raw-input-rate", MPV_FORMAT_INT64, &raw) >= 0,
           raw >= 0 {
            // 属性明确返回 0 就是当前没有网络输入，不能再用 cache-speed 的
            // 平滑值顶上；否则断流时界面会长时间停在一个「假网速」。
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
