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
        var outlineWidth: CGFloat = 0
        var cachedLine: CTLine?
        var fillColor: UIColor = .white

        override func drawText(in rect: CGRect) {
            guard outlineWidth > 0,
                  let line = cachedLine,
                  let context = UIGraphicsGetCurrentContext() else {
                super.drawText(in: rect)
                return
            }

            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(
                CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            )
            let lineHeight = ascent + descent + leading
            let x = (rect.width - lineWidth) / 2
            let baseline = (rect.height - lineHeight) / 2 + descent + leading / 2

            context.saveGState()
            context.textMatrix = .identity
            context.translateBy(x: rect.origin.x, y: rect.origin.y + rect.height)
            context.scaleBy(x: 1, y: -1)
            let textOrigin = CGPoint(x: x, y: baseline)
            context.setLineWidth(outlineWidth)
            context.setLineJoin(.miter)
            context.setLineCap(.butt)
            context.setMiterLimit(4)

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
    private var lastScrollItemPerLane: [Int: ItemLabel] = [:]
    private var lastTopItemPerLane: [Int: ItemLabel] = [:]
    private var lastBottomItemPerLane: [Int: ItemLabel] = [:]

    struct Style: Equatable {
        var enabled = true
        var opacity: Double = 1
        var fontSize: Double = 20
        var area: Double = 0.5
        var duration: Double = 8
        var lineHeight: Double = 1.6
        var followSpeed = true
        var showTop = true
        var showBottom = false
        var showScroll = true
        var massive = false
        var deduplication = false
        var showBiliBili = true
        var showGamer = true
        var showDanDan = true
        var filterRules: [String] = []

        var border = true
        var borderSize: Double = 1.5
        var useColor = true
        var fontWeight = 4

        func allows(_ source: String) -> Bool {
            if !showBiliBili && source.contains("BiliBili") { return false }
            if !showGamer && source.contains("Gamer") { return false }
            if !showDanDan && !(source.contains("BiliBili") || source.contains("Gamer")) {
                return false
            }
            return true
        }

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

    weak var clock: PlayerClockProvider?

    private var playbackRate: Double = 1

    private var lastNow: Double = 0
    private var lastSample: Double = 0
    private var sampleTime: Double = 0
    private var sampleStamp: CFTimeInterval = 0
    private var smoothTime: Double = 0
    private var lastFrameStamp: CFTimeInterval = 0
    private var sampleFilled = false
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
            nextIndex = filtersChanged ? lowerBound(clockNow()) : 0
        }
        style = newStyle
        lastFilterSignature = newStyle.filterSignature
        let newRate = max(0.1, rate)
        if abs(newRate - playbackRate) > 0.0001 {
            if sampleFilled {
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

    private struct TextSizeKey: Hashable {
        let text: String
        let fontSize: Double
        let weight: Int
    }

    private var textSizeCache: [TextSizeKey: CGSize] = [:]
    private static let maxTextSizeCacheEntries = 512

    private func textSize(for text: String, font: UIFont) -> CGSize {
        let key = TextSizeKey(text: text, fontSize: style.fontSize, weight: style.fontWeight)
        if let cached = textSizeCache[key] {
            return cached
        }
        let measured = (text as NSString).size(withAttributes: [.font: font])
        if textSizeCache.count >= Self.maxTextSizeCacheEntries {
            textSizeCache.removeAll(keepingCapacity: true)
        }
        textSizeCache[key] = measured
        return measured
    }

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

    private func clockNow() -> Double {
        guard let clock else { return lastNow }
        let sample = max(0, clock.currentPlaybackTime)
        let stamp = CACurrentMediaTime()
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
        let inRateChangeGrace = stamp - rateChangeStamp < 1.2
            && abs(drift) <= rateChangeDriftBudget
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
            guard now - comment.time < 1.0 else { continue }
            spawn(comment, now: now)
            if labels.count >= 90 { break }
        }
    }

    private func spawn(_ comment: DanmakuComment, now: Double) {
        let mode = (comment.mode == 4 || comment.mode == 5) ? comment.mode : 1
        switch mode {
        case 1: if !style.showScroll { return }
        case 4: if !style.showBottom { return }
        case 5: if !style.showTop { return }
        default: return
        }

        let font = currentFont()
        let border = style.border ? max(0, min(3, style.borderSize)) : 0
        let edgePadding = max(4, ceil(CGFloat(border) * 2) + 2)
        let measured = textSize(for: comment.text, font: font)
        let width = ceil(measured.width) + edgePadding
        let height = ceil(measured.height) + edgePadding

        guard let lane = laneIndex(mode: mode, width: width, now: now) else {
            return
        }

        let label = dequeueLabel()
        let textColor = style.useColor ? Self.color(comment.colorValue) : UIColor.white
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: Self.cachedParagraphStyle
        ]
        let attributed = NSAttributedString(string: comment.text, attributes: attributes)
        label.attributedText = attributed
        label.outlineWidth = CGFloat(border)
        label.fillColor = textColor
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
        label.layer.allowsEdgeAntialiasing = false
        label.lane = lane
        setLastItem(label, forLane: lane, mode: mode)
        addSubview(label)
        labels.append(label)
        position(label, at: now)
    }

    private func duration(for mode: Int) -> Double {
        let base = max(2, min(16, style.duration))
        let scaled = style.followSpeed ? base : base * playbackRate
        return mode == 1 ? scaled : scaled * (4.5 / 8)
    }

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
            label.transform = .identity
            label.frame = CGRect(x: 0, y: snappedY, width: width, height: height)
            label.baseY = snappedY
            label.lastSnappedX = .nan
        }
        let snappedX = snapToPixel(x, scale: scale)
        if !label.lastSnappedX.isNaN && label.lastSnappedX == snappedX {
            return
        }
        label.lastSnappedX = snappedX
        label.transform = CGAffineTransform(translationX: snappedX, y: 0)
    }

    // MARK: - 轨道

    private var laneHeight: CGFloat {
        max(1, (CGFloat(max(10, min(48, style.fontSize))) + 6) * CGFloat(max(0, min(3, style.lineHeight))))
    }

    private var maxLanes: Int {
        max(0, Int((bounds.height * CGFloat(max(0, min(1, style.area))) - 12) / laneHeight))
    }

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
