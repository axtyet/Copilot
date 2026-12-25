//
//  DanmakuOverlayView.swift
//  Kazumi
//
//  弹幕渲染层：叠在播放内核的画面之上，自己用 CADisplayLink 按播放时间
//  排布弹幕，不经过 SwiftUI 的每帧刷新。ProMotion 设备按 120Hz 请求刷新，
//  时钟经过 PLL 平滑，文字光栅化后只移动 layer transform。
//
//  行为对齐原版 canvas_danmaku 的默认观感：
//   * 滚动弹幕 8 秒横穿屏幕，固定弹幕停留 4.5 秒；
//   * 同一轨道上一条还没完全进屏时不放下一条（不重叠）；
//   * 字色取自 DanDanPlay 的 RGB，统一加深色描边保证亮画面上可读；
//   * 透明度 / 字号 / 显示区域（屏幕高度占比）来自弹幕设置。
//

import CoreText
import QuartzCore
import UIKit

@MainActor
final class DanmakuOverlayView: UIView {
    private final class ItemLabel: UILabel {
        var startTime: Double = 0
        var duration: Double = 8
        var lane: Int = 0
        var mode: Int = 1
        var baseY: CGFloat = .nan
        var lastSnappedX: CGFloat = .nan
        /// 描边宽度（pt）。0 表示不描边。
        var outlineWidth: CGFloat = 0
        /// spawn 阶段预排好的 CTLine（已改用 `kCTForegroundColorFromContextAttributeName`）。
        /// 非描边弹幕为 nil，drawText 退回 UILabel 默认绘制。
        var cachedLine: CTLine?
        /// 填充那一遍用的颜色；描边那一遍固定黑色。
        var fillColor: UIColor = .white

        override func drawText(in rect: CGRect) {
            guard outlineWidth > 0,
                  let line = cachedLine,
                  let context = UIGraphicsGetCurrentContext() else {
                super.drawText(in: rect)
                return
            }

            // CTLine 已在 spawn 阶段排好（描边与填充复用同一份字形和位置），
            // 这里只量一次尺寸、画两遍，不再拷贝整段属性字符串。
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(
                CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            )
            let lineHeight = ascent + descent + leading
            // 仿 canvas_danmaku 的两次 drawParagraph：相同排版、相同基线，
            // 先用 CGContext 的 .stroke 模式画黑边，再用 .fill 盖原色实心字。
            let x = (rect.width - lineWidth) / 2
            let baseline = (rect.height - lineHeight) / 2 + descent + leading / 2

            context.saveGState()
            context.textMatrix = .identity
            // UIView 的上下文是左上原点、y 向下；CoreText 要左下原点、y 向上。
            context.translateBy(x: rect.origin.x, y: rect.origin.y + rect.height)
            context.scaleBy(x: 1, y: -1)
            let textOrigin = CGPoint(x: x, y: baseline)
            context.setLineWidth(outlineWidth)
            // 与 canvas_danmaku 的默认 Paint 一致：miter join、butt cap、miterLimit 4。
            context.setLineJoin(.miter)
            context.setLineCap(.butt)
            context.setMiterLimit(4)

            // CTLineDraw 允许改动 CGContext 状态。每一遍都用独立 graphics state，
            // 并显式重置 textMatrix / textPosition，保证 fill 与 stroke 严格同位。
            context.saveGState()
            context.textMatrix = .identity
            context.setTextDrawingMode(.stroke)
            context.setStrokeColor(UIColor.black.cgColor)
            context.textPosition = textOrigin
            CTLineDraw(line, context)
            context.restoreGState()

            context.saveGState()
            context.textMatrix = .identity
            context.setTextDrawingMode(.fill)
            context.setFillColor(fillColor.cgColor)
            context.textPosition = textOrigin
            CTLineDraw(line, context)
            context.restoreGState()
            context.restoreGState()
        }
    }

    private var comments: [DanmakuComment] = []
    private var signature = 0
    private var labels: [ItemLabel] = []
    private var reusableLabels: [ItemLabel] = []
    private static let maxReusableLabels = 64
    private var nextIndex = 0
    /// 各模式每条轨道最新一条弹幕，供 `isLaneFree` 以 O(1) 判定轨道碰撞。
    private var lastScrollItemPerLane: [Int: ItemLabel] = [:]
    private var lastTopItemPerLane: [Int: ItemLabel] = [:]
    private var lastBottomItemPerLane: [Int: ItemLabel] = [:]

    /// 一整套弹幕观感。字段与「弹幕设置」页一一对应，页面改哪一项这里就跟着变。
    struct Style: Equatable {
        var enabled = true
        var opacity: Double = 1
        var fontSize: Double = 20
        var area: Double = 0.5
        /// 滚动弹幕横穿屏幕的秒数（main 的 danmakuDuration）。
        var duration: Double = 8
        /// 行高倍数（main 的 danmakuLineHeight，默认 1.6）。
        var lineHeight: Double = 1.6
        /// 弹幕速度跟随视频倍速（main 的 danmakuFollowSpeed）。
        var followSpeed = true
        var showTop = true
        var showBottom = false
        var showScroll = true
        /// 海量弹幕：轨道满了也照画（叠着来），关掉就宁可丢。
        var massive = false
        /// 5 秒内内容相同的合并成一条。
        var deduplication = false
        /// 三路来源开关（main: _isDanmakuSourceEnabled）。关掉的那一路不画。
        var showBiliBili = true
        var showGamer = true
        var showDanDan = true
        var filterRules: [String] = []

        var border = true
        var borderSize: Double = 1.5
        var useColor = true
        /// 1~9 对应 w100~w900（main 的 danmakuFontWeight）。
        var fontWeight = 4

        /// 这条来路的弹幕要不要画。判断与 main 的 _isDanmakuSourceEnabled 一致：
        /// 弹弹play 自己的弹幕，只在弹弹play 这颗关掉时才被筛掉。
        func allows(_ source: String) -> Bool {
            if !showBiliBili && source.contains("BiliBili") { return false }
            if !showGamer && source.contains("Gamer") { return false }
            if !showDanDan && !(source.contains("BiliBili") || source.contains("Gamer")) {
                return false
            }
            return true
        }

        /// 只挑「同一批弹幕该怎么画」相关的项：这几项一变，已经画出来的要清掉重来。
        var filterSignature: Int {
            var hasher = Hasher()
            hasher.combine(showTop)
            hasher.combine(showBottom)
            hasher.combine(showScroll)
            hasher.combine(massive)
            hasher.combine(deduplication)
            hasher.combine(showBiliBili)
            hasher.combine(showGamer)
            hasher.combine(showDanDan)
            hasher.combine(filterRules)
            return hasher.finalize()
        }
    }

    /// 预编译后的关键词与正则屏蔽规则，避免每条弹幕重复编译 `NSRegularExpression`。
    private struct CompiledFilterRules {
        let regexes: [NSRegularExpression]
        let lowercaseLiterals: [String]

        static let empty = CompiledFilterRules(regexes: [], lowercaseLiterals: [])

        init(regexes: [NSRegularExpression], lowercaseLiterals: [String]) {
            self.regexes = regexes
            self.lowercaseLiterals = lowercaseLiterals
        }

        init(rules: [String]) {
            var compiledRegexes: [NSRegularExpression] = []
            var literals: [String] = []
            for rule in rules where !rule.isEmpty {
                if rule.hasPrefix("/") && rule.hasSuffix("/") && rule.count >= 2 {
                    let pattern = String(rule.dropFirst().dropLast())
                    if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                        compiledRegexes.append(regex)
                    }
                } else {
                    literals.append(rule.lowercased())
                }
            }
            self.regexes = compiledRegexes
            self.lowercaseLiterals = literals
        }

        var isEmpty: Bool { regexes.isEmpty && lowercaseLiterals.isEmpty }

        func allows(_ text: String) -> Bool {
            guard !isEmpty else { return true }
            if !lowercaseLiterals.isEmpty {
                let lowered = text.lowercased()
                for literal in lowercaseLiterals where lowered.contains(literal) {
                    return false
                }
            }
            if !regexes.isEmpty {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                for regex in regexes where regex.firstMatch(in: text, options: [], range: range) != nil {
                    return false
                }
            }
            return true
        }
    }

    private var style = Style()
    /// 上一次的过滤类设置，用来判断要不要把已经画出来的清掉重来。
    private var lastFilterSignature: Int?
    private var cachedFilterRuleSources: [String] = []
    private var compiledFilterRules: CompiledFilterRules = .empty
    private var cachedFontSize: Double = -1
    private var cachedFontWeight: Int = -1
    private var cachedFont: UIFont = .systemFont(ofSize: 20, weight: .regular)
    private static let cachedParagraphStyle: NSParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        return paragraph.copy() as! NSParagraphStyle
    }()

    private var enabled: Bool { style.enabled }

    /// 播放时钟（换内核后由 `PlayerSurfaceModel` 提供）；每帧直接读，比等回调插值更跟手。
    weak var clock: PlayerClockProvider?

    /// 当前倍速。「弹幕跟随视频倍速」开着时，用它把停留时间缩短。
    private var playbackRate: Double = 1

    private var lastNow: Double = 0
    /// PLL 平滑时钟。内核每 250ms 才送来一个播放时间采样；新采样只更新锚点，
    /// 输出时间用本机时钟推进并小幅收敛，避免每次采样到达时回跳 1~2px。
    private var lastSample: Double = 0
    private var sampleTime: Double = 0
    private var sampleStamp: CFTimeInterval = 0
    private var smoothTime: Double = 0
    private var lastFrameStamp: CFTimeInterval = 0
    private var sampleFilled = false
    /// 最近一次倍速切换的时刻与宽限期内容忍的时钟漂移（播放秒）。
    /// 切换瞬间弹幕时钟立刻按新速外推，mpv 实际变速与 250ms 采样
    /// 都滞后一拍，下一采样到达时 smoothTime 与绝对时间的差会被
    /// 速度差放大（1→3 倍、滞后 150ms 就是 0.3 秒）；宽限期内
    /// 这段漂移只平滑收敛、不硬对齐，否则在屏弹幕先跳一下再加速。
    private var rateChangeStamp: CFTimeInterval = 0
    private var rateChangeDriftBudget: Double = 0


    private var displayLink: CADisplayLink?
    private var isHighFrameRateActive = false

    private static let activeFrameRateRange = CAFrameRateRange(
        minimum: 80,
        maximum: 120,
        preferred: 120
    )
    private static let idleFrameRateRange = CAFrameRateRange(
        minimum: 10,
        maximum: 15,
        preferred: 15
    )

    /// 弱引用代理：避免 `CADisplayLink` 被主 RunLoop 持有时反向强引用 `DanmakuOverlayView`。
    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: DanmakuOverlayView?

        init(_ owner: DanmakuOverlayView) {
            self.owner = owner
        }

        @objc func handleStep() {
            owner?.step()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDisplayLinkState()
    }

    // MARK: - 外部更新

    func apply(
        comments newComments: [DanmakuComment],
        style newStyle: Style,
        playbackRate rate: Double
    ) {
        let newSignature = Self.commentsSignature(newComments)
        let filtersChanged = lastFilterSignature != nil
            && lastFilterSignature != newStyle.filterSignature
        if newStyle.filterRules != cachedFilterRuleSources {
            cachedFilterRuleSources = newStyle.filterRules
            compiledFilterRules = newStyle.filterRules.isEmpty
                ? .empty
                : CompiledFilterRules(rules: newStyle.filterRules)
        }
        if newSignature != signature || filtersChanged {
            signature = newSignature
            let filterRules = compiledFilterRules
            let allowed = newComments.filter { newStyle.allows($0.source) && filterRules.allows($0.text) }
            let ordered = Self.isTimeAscending(allowed)
                ? allowed
                : allowed.sorted { $0.time < $1.time }
            comments = newStyle.deduplication ? Self.merged(ordered) : ordered
            clearLabels()
            // 过滤类设置改了：从现在这一刻接着放，不把已经过去的那段重播一遍。
            nextIndex = filtersChanged ? lowerBound(clockNow()) : 0
        }
        style = newStyle
        lastFilterSignature = newStyle.filterSignature
        let newRate = max(0.1, rate)
        if abs(newRate - playbackRate) > 0.0001 {
            if sampleFilled {
                // 先按旧速把平滑时间推到此刻，再以它为新锚点，避免退回
                // 250ms 轮询的旧采样造成弹幕回跳抽搐。
                _ = clockNow()
                let stamp = CACurrentMediaTime()
                sampleTime = smoothTime
                sampleStamp = stamp
                lastFrameStamp = stamp
                rateChangeStamp = stamp
                rateChangeDriftBudget = 0.25 + abs(newRate - playbackRate) * 0.3
            }
            playbackRate = newRate
        }
        if !newStyle.enabled {
            clearLabels()
        }
        updateDisplayLinkState()
    }

    private static func commentsSignature(_ list: [DanmakuComment]) -> Int {
        var hasher = Hasher()
        hasher.combine(list.count)
        if let first = list.first {
            hasher.combine(first.id)
            hasher.combine(Int(first.time * 100))
        }
        if let last = list.last {
            hasher.combine(last.id)
            hasher.combine(Int(last.time * 100))
        }
        return hasher.finalize()
    }

    /// 自己发的弹幕：不排队等时钟，立刻从右边飞出去。
    ///
    /// 对应原版 `_sendDanmaku` —— 它也只是把这条塞进画布（`selfSend: true`），
    /// 不往任何接口发，所以这边同样只在本地显示。
    func sendLocal(text rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let now = clockNow()
        let comment = DanmakuComment(
            id: Int(Date().timeIntervalSince1970 * 1000),
            time: now,
            mode: 1,
            colorValue: 0xFFFFFF,
            text: text,
            source: "self"
        )
        spawn(comment, now: now)
        updateDisplayLinkState()
    }

    private static func isTimeAscending(_ list: [DanmakuComment]) -> Bool {
        guard list.count > 1 else { return true }
        for index in 1..<list.count where list[index].time < list[index - 1].time {
            return false
        }
        return true
    }

    private func currentFont() -> UIFont {
        let size = max(10, min(48, style.fontSize))
        let weight = max(1, min(9, style.fontWeight))
        if size != cachedFontSize || weight != cachedFontWeight {
            cachedFontSize = size
            cachedFontWeight = weight
            cachedFont = UIFont.systemFont(ofSize: size, weight: Self.weight(weight))
        }
        return cachedFont
    }

    /// spawn 阶段量文本尺寸的缓存键：字号/字重变了就自然失效。
    private struct TextSizeKey: Hashable {
        let text: String
        let fontSize: Double
        let weight: Int
    }

    private var textSizeCache: [TextSizeKey: CGSize] = [:]
    private static let maxTextSizeCacheEntries = 512

    /// 量一条弹幕的排版尺寸；爆发期重复内容（「哈哈」「？」）直接命中缓存。
    private func textSize(for text: String, font: UIFont) -> CGSize {
        let key = TextSizeKey(text: text, fontSize: style.fontSize, weight: style.fontWeight)
        if let cached = textSizeCache[key] {
            return cached
        }
        let measured = (text as NSString).size(withAttributes: [.font: font])
        // 满了整批清掉，不让它随集数无限增长。
        if textSizeCache.count >= Self.maxTextSizeCacheEntries {
            textSizeCache.removeAll(keepingCapacity: true)
        }
        textSizeCache[key] = measured
        return measured
    }

    /// 描边弹幕的排版：移除 run 自带的 `.foregroundColor`，换成
    /// `kCTForegroundColorFromContextAttributeName`，让同一个 CTLine 能被
    /// stroke（黑）与 fill（原色）各画一遍。
    private static func makeOutlineLine(from attributed: NSAttributedString) -> CTLine {
        let drawString = NSMutableAttributedString(attributedString: attributed)
        let fullRange = NSRange(location: 0, length: drawString.length)
        drawString.removeAttribute(.foregroundColor, range: fullRange)
        drawString.addAttribute(
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String),
            value: true,
            range: fullRange
        )
        return CTLineCreateWithAttributedString(drawString as CFAttributedString)
    }

    /// 5 秒内内容完全相同的合并成一条（main: mergeDuplicateDanmakus，窗口 5 秒）。
    /// 调用前 `ordered` 已按 `time` 升序排列，无需重复排序。
    private static func merged(_ ordered: [DanmakuComment]) -> [DanmakuComment] {
        guard !ordered.isEmpty else { return ordered }
        var result: [DanmakuComment] = []
        result.reserveCapacity(ordered.count)
        var lastSeen: [String: Double] = [:]
        for comment in ordered {
            if let seen = lastSeen[comment.text], comment.time - seen < 5 {
                continue
            }
            lastSeen[comment.text] = comment.time
            result.append(comment)
        }
        return result
    }

    // MARK: - 时钟

    /// PLL 锁相：把内核的低频绝对时间作为锚点，逐帧用本机时钟推进平滑时间。
    private func clockNow() -> Double {
        guard let clock else { return lastNow }
        let sample = max(0, clock.currentPlaybackTime)
        let stamp = CACurrentMediaTime()
        // 缓冲：冻结外推。内核仍可能报 isPlaying，必须单独看
        // isStalledNow（原始 coreIdle，第一拍就冻）。冻结时若
        // smoothTime 已外推到采样前面一小段（缓冲开始前那几帧），
        // 就停在原地等采样追上来，不要硬对齐回退——真机就是
        // 加载时弹幕先往前滚动、再被拽回去（LP 2026-12-11）。
        // 超出外推能解释的范围（seek 回退、换集）才硬对齐。
        // 恢复后漂移走下面 PLL 平滑收敛，不可见回跳。
        if sampleFilled, clock.isPlayingNow, clock.isStalledNow {
            lastSample = sample
            sampleTime = sample
            sampleStamp = stamp
            lastFrameStamp = stamp
            if smoothTime < sample || smoothTime - sample > 0.6 {
                smoothTime = sample
            }
            return smoothTime
        }
        // 首次采样、暂停或换内核：直接对齐绝对时间。
        if !sampleFilled || !clock.isPlayingNow {
            lastSample = sample
            sampleTime = sample
            sampleStamp = stamp
            smoothTime = sample
            lastFrameStamp = stamp
            sampleFilled = true
            return sample
        }

        if abs(sample - lastSample) > 0.0001 {
            lastSample = sample
            sampleTime = sample
            sampleStamp = stamp
        }

        let delta = min(max(0, stamp - lastFrameStamp), 0.1)
        lastFrameStamp = stamp
        let elapsed = min(max(0, stamp - sampleStamp), 0.5)
        let target = sampleTime + elapsed * playbackRate
        let drift = target - smoothTime
        // 倍速切换宽限期（约 1.2 秒，盖住几个采样拍）：漂移在速度差
        // 能解释的范围内时不硬对齐，改用加性修正平滑收敛——位置连续、
        // 速度渐变。漂移超出预算说明是 seek 这类真跳变，照旧硬对齐，
        // seek 后弹幕重同步行为不变。
        let inRateChangeGrace = stamp - rateChangeStamp < 1.2
            && abs(drift) <= rateChangeDriftBudget
        // 硬对齐阈值随倍速缩放：高倍速下采样量化误差的播放秒数更大，
        // 固定 0.25 秒容易把正常抖动误判成 seek 硬对齐（借 Jellume
        // 的 0.5×倍速口径，这里保持原有 0.25 基数只乘倍速）。
        let hardAlignThreshold = 0.25 * max(1, playbackRate)
        if abs(drift) > hardAlignThreshold && !inRateChangeGrace {
            smoothTime = target
        } else if inRateChangeGrace {
            let correction = max(-0.6, min(0.6, drift * 1.5))
            smoothTime += delta * playbackRate + delta * correction
        } else {
            let correction = max(-0.15, min(0.15, drift * 2.5))
            smoothTime += delta * playbackRate * (1 + correction)
        }
        return smoothTime
    }

    private func lowerBound(_ time: Double) -> Int {
        var low = 0
        var high = comments.count
        while low < high {
            let mid = (low + high) / 2
            if comments[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    // MARK: - 帧循环

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopDisplayLink()
        } else {
            startDisplayLink()
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else {
            updateDisplayLinkState()
            return
        }
        let proxy = DisplayLinkProxy(self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleStep))
        link.preferredFrameRateRange = Self.idleFrameRateRange
        isHighFrameRateActive = false
        link.add(to: .main, forMode: .common)
        displayLink = link
        updateDisplayLinkState()
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        isHighFrameRateActive = false
    }

    /// 无弹幕、关闭弹幕或视图尺寸未就绪时彻底暂停 `CADisplayLink`（0Hz），避免锁死 ProMotion 高刷白耗电。
    private func updateDisplayLinkState() {
        guard let link = displayLink else { return }
        let shouldPause = window == nil
            || !enabled
            || (comments.isEmpty && labels.isEmpty)
            || bounds.width <= 1
            || bounds.height <= 1
        if link.isPaused != shouldPause {
            link.isPaused = shouldPause
        }
        guard !shouldPause else { return }
        let activelyAnimating = (clock?.isPlayingNow == true)
            && (clock?.isStalledNow == false)
            && (clock?.hasStartedPlayback == true)
        let referenceNow = sampleFilled ? smoothTime : (clock?.currentPlaybackTime ?? lastNow)
        setHighFrameRate(activelyAnimating && needsHighFrameRate(at: referenceNow))
    }

    /// 空屏且下一条弹幕距离触发 >= 0.25s 时降频至低帧率，避免无弹幕时段锁高刷。
    private func needsHighFrameRate(at now: Double) -> Bool {
        if !labels.isEmpty { return true }
        guard nextIndex < comments.count else { return false }
        return comments[nextIndex].time - now < 0.25
    }

    private func setHighFrameRate(_ high: Bool) {
        guard let link = displayLink, isHighFrameRateActive != high else { return }
        isHighFrameRateActive = high
        link.preferredFrameRateRange = high ? Self.activeFrameRateRange : Self.idleFrameRateRange
    }

    private var loggedFirstStep = false

    private func step() {
        guard enabled, (!comments.isEmpty || !labels.isEmpty), bounds.width > 1, bounds.height > 1 else {
            updateDisplayLinkState()
            return
        }
        if !loggedFirstStep {
            loggedFirstStep = true
            KazumiLogBuffer.player(
                String(localized: "起播打点：弹幕层第一帧 \(String(describing: comments.count)) 条，画面 \(String(describing: Int(bounds.width)))x\(String(describing: Int(bounds.height)))")
            )
        }
        let now = clockNow()
        let timeJump = now < lastNow - 1.5 || now > lastNow + 3
        if timeJump {
            clearLabels()
            nextIndex = lowerBound(now)
        }
        let timeUnchanged = abs(now - lastNow) < 0.0001
        lastNow = now
        let activelyPlaying = (clock?.isPlayingNow == true)
            && (clock?.isStalledNow == false)
            && (clock?.hasStartedPlayback == true)
        if !activelyPlaying {
            setHighFrameRate(false)
            // 暂停或缓冲期间时间未变，无需每帧重算所有 label transform。
            if !timeUnchanged || timeJump {
                layoutLabels(at: now)
            }
            return
        }
        emit(upTo: now)
        layoutLabels(at: now)
        setHighFrameRate(needsHighFrameRate(at: now))
    }

    private func emit(upTo now: Double) {
        while nextIndex < comments.count && comments[nextIndex].time <= now {
            let comment = comments[nextIndex]
            nextIndex += 1
            // 追上进度时不要一次性把几十条旧弹幕糊上去。
            guard now - comment.time < 1.0 else { continue }
            spawn(comment, now: now)
            if labels.count >= 90 { break }
        }
    }

    private func spawn(_ comment: DanmakuComment, now: Double) {
        // 哪一种不显示就直接不画（main 的顶部/底部/滚动弹幕三颗开关）。
        let mode = (comment.mode == 4 || comment.mode == 5) ? comment.mode : 1
        switch mode {
        case 1: if !style.showScroll { return }
        case 4: if !style.showBottom { return }
        case 5: if !style.showTop { return }
        default: return
        }

        let font = currentFont()
        let border = style.border ? max(0, min(3, style.borderSize)) : 0
        // 描边会向字形轮廓外扩，按粗细留边，免得笔画被裁掉。
        let edgePadding = max(4, ceil(CGFloat(border) * 2) + 2)
        let measured = textSize(for: comment.text, font: font)
        let width = ceil(measured.width) + edgePadding
        let height = ceil(measured.height) + edgePadding

        // 先判轨道：海量弹幕关闭且无空轨时直接提前返回，避免白白出池、排版与光栅化。
        guard let lane = laneIndex(mode: mode, width: width, now: now) else {
            return
        }

        let label = dequeueLabel()
        // 关掉「弹幕颜色」就一律白字（main 的 danmakuColor）。
        let textColor = style.useColor ? Self.color(comment.colorValue) : UIColor.white
        // 填充字和描边用同一套排版，`drawText` 里再用同一个 CTLine 画两遍。
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: Self.cachedParagraphStyle
        ]
        let attributed = NSAttributedString(string: comment.text, attributes: attributes)
        label.attributedText = attributed
        // 直接用 pt，跟 canvas_danmaku 的 `Paint.strokeWidth` 一样；不再折算成
        // NSStrokeWidth 的字体百分比，避免两套排版把描边挤成斜向偏移。
        label.outlineWidth = CGFloat(border)
        label.fillColor = textColor
        // 描边弹幕的 CTLine 在这里一次排好：去掉 run 自带的 foregroundColor，
        // 改由 context 在两次绘制前分别提供颜色。drawText 因此不再逐条拷贝属性串。
        label.cachedLine = border > 0 ? Self.makeOutlineLine(from: attributed) : nil
        label.textAlignment = .center
        label.numberOfLines = 1
        label.lineBreakMode = .byClipping
        label.backgroundColor = .clear
        label.isOpaque = false
        label.alpha = CGFloat(max(0.1, min(1, style.opacity)))
        label.mode = mode
        label.startTime = now
        label.duration = duration(for: mode)
        label.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        label.layer.shouldRasterize = true
        label.layer.rasterizationScale = currentScreenScale
        // 坐标已做像素对齐，关闭边缘抗锯齿以减少合成开销。
        label.layer.allowsEdgeAntialiasing = false
        label.lane = lane
        setLastItem(label, forLane: lane, mode: mode)
        addSubview(label)
        labels.append(label)
        position(label, at: now)
    }

    /// 滚动弹幕按设置里的秒数走；固定弹幕（顶/底）按 main 的比例停 4.5/8。
    private func duration(for mode: Int) -> Double {
        let base = max(2, min(16, style.duration))
        let scaled = style.followSpeed ? base : base * playbackRate
        return mode == 1 ? scaled : scaled * (4.5 / 8)
    }

    /// 1~9 映射到 w100~w900，与 main 的字体字重滑杆一致。
    private static func weight(_ value: Int) -> UIFont.Weight {
        switch max(1, min(9, value)) {
        case 1: .ultraLight
        case 2: .thin
        case 3: .light
        case 4: .regular
        case 5: .medium
        case 6: .semibold
        case 7: .bold
        case 8: .heavy
        default: .black
        }
    }

    private func layoutLabels(at now: Double) {
        var writeIndex = 0
        for readIndex in 0..<labels.count {
            let label = labels[readIndex]
            let elapsed = now - label.startTime
            if elapsed > label.duration + 0.6 || elapsed < -1.5 {
                recycleLabel(label)
                continue
            }
            position(label, at: now)
            if writeIndex != readIndex {
                labels[writeIndex] = label
            }
            writeIndex += 1
        }
        if writeIndex < labels.count {
            labels.removeLast(labels.count - writeIndex)
        }
    }

    private func position(_ label: ItemLabel, at now: Double) {
        let width = label.bounds.width
        let height = label.bounds.height
        let laneHeight = self.laneHeight
        let topInset: CGFloat = 6
        let scale = currentScreenScale
        let x: CGFloat
        let y: CGFloat

        if label.mode == 1 {
            let progress = max(0, min(1, (now - label.startTime) / label.duration))
            x = bounds.width - CGFloat(progress) * (bounds.width + width)
            y = topInset + CGFloat(label.lane) * laneHeight
        } else if label.mode == 5 {
            x = (bounds.width - width) / 2
            y = topInset + CGFloat(label.lane) * laneHeight
        } else {
            x = (bounds.width - width) / 2
            y = bounds.height - CGFloat(label.lane + 1) * laneHeight
        }

        let snappedY = snapToPixel(y, scale: scale)
        if label.baseY.isNaN || label.baseY != snappedY {
            // 改 frame 前先清掉 transform；否则 frame 是 transform 后的包围盒。
            label.transform = .identity
            label.frame = CGRect(x: 0, y: snappedY, width: width, height: height)
            label.baseY = snappedY
            label.lastSnappedX = .nan
        }
        let snappedX = snapToPixel(x, scale: scale)
        // 已定位的固定顶/底弹幕（以及横向像素未变化的弹幕）跳过重复 transform 赋值。
        if !label.lastSnappedX.isNaN && label.lastSnappedX == snappedX {
            return
        }
        label.lastSnappedX = snappedX
        label.transform = CGAffineTransform(translationX: snappedX, y: 0)
    }

    // MARK: - 轨道

    /// 行高 =（字号 + 6）× 行高倍数（main 的 danmakuLineHeight，默认 1.6）。
    private var laneHeight: CGFloat {
        max(1, (CGFloat(max(10, min(48, style.fontSize))) + 6) * CGFloat(max(0, min(3, style.lineHeight))))
    }

    /// 显示区域为 0 时一条都不放（main 的滑杆下限就是 0）。
    private var maxLanes: Int {
        max(0, Int((bounds.height * CGFloat(max(0, min(1, style.area))) - 12) / laneHeight))
    }

    /// 找不到空轨道时返回 nil：海量弹幕关着就丢这条，开着才叠。
    private func laneIndex(mode: Int, width: CGFloat, now: Double) -> Int? {
        let limit = maxLanes
        guard limit > 0 else { return nil }
        for lane in 0..<limit where isLaneFree(lane: lane, mode: mode, width: width, now: now) {
            return lane
        }
        guard style.massive else { return nil }
        return Int.random(in: 0..<limit)
    }

    private func isLaneFree(lane: Int, mode: Int, width: CGFloat, now: Double) -> Bool {
        guard let item = lastItem(forLane: lane, mode: mode) else { return true }
        if mode == 1 {
            let progress = (now - item.startTime) / item.duration
            let x = bounds.width - CGFloat(progress) * (bounds.width + item.bounds.width)
            return x + item.bounds.width <= bounds.width - 16
        }
        return now - item.startTime >= item.duration
    }

    private func lastItem(forLane lane: Int, mode: Int) -> ItemLabel? {
        switch mode {
        case 1: return lastScrollItemPerLane[lane]
        case 5: return lastTopItemPerLane[lane]
        case 4: return lastBottomItemPerLane[lane]
        default: return nil
        }
    }

    private func setLastItem(_ label: ItemLabel, forLane lane: Int, mode: Int) {
        switch mode {
        case 1: lastScrollItemPerLane[lane] = label
        case 5: lastTopItemPerLane[lane] = label
        case 4: lastBottomItemPerLane[lane] = label
        default: break
        }
    }

    private func clearLastItemIfMatching(_ label: ItemLabel) {
        switch label.mode {
        case 1:
            if lastScrollItemPerLane[label.lane] === label {
                lastScrollItemPerLane.removeValue(forKey: label.lane)
            }
        case 5:
            if lastTopItemPerLane[label.lane] === label {
                lastTopItemPerLane.removeValue(forKey: label.lane)
            }
        case 4:
            if lastBottomItemPerLane[label.lane] === label {
                lastBottomItemPerLane.removeValue(forKey: label.lane)
            }
        default:
            break
        }
    }

    private func dequeueLabel() -> ItemLabel {
        if let reused = reusableLabels.popLast() {
            reused.transform = .identity
            reused.baseY = .nan
            reused.lastSnappedX = .nan
            return reused
        }
        return ItemLabel()
    }

    private func recycleLabel(_ label: ItemLabel) {
        clearLastItemIfMatching(label)
        label.removeFromSuperview()
        label.attributedText = nil
        label.cachedLine = nil
        label.transform = .identity
        label.baseY = .nan
        label.lastSnappedX = .nan
        if reusableLabels.count < Self.maxReusableLabels {
            reusableLabels.append(label)
        }
    }

    private func clearLabels() {
        for label in labels {
            recycleLabel(label)
        }
        labels.removeAll()
        lastScrollItemPerLane.removeAll(keepingCapacity: true)
        lastTopItemPerLane.removeAll(keepingCapacity: true)
        lastBottomItemPerLane.removeAll(keepingCapacity: true)
        sampleFilled = false
    }

    // MARK: - 颜色

    private var currentScreenScale: CGFloat {
        // 倍率走 trait collection：iOS 26 起 `UIScreen.main` 弃用，displayScale 变化时
        // 布局会自己再走一次，不用自己盯屏。
        let scale = traitCollection.displayScale
        return scale > 0 ? scale : 1
    }

    @inline(__always)
    private func snapToPixel(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }

    private static func color(_ value: Int) -> UIColor {
        let rgb = max(0, min(0xFFFFFF, value))
        let red = CGFloat((rgb >> 16) & 0xFF) / 255
        let green = CGFloat((rgb >> 8) & 0xFF) / 255
        let blue = CGFloat(rgb & 0xFF) / 255
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }
}
