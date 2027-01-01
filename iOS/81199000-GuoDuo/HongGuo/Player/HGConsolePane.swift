import SwiftUI
import MediaPlayer
import Photos
import AVFoundation
import AVKit

/// 竖屏半折叠（桌面姿态）下半屏 = 笔记本触控板（2026-12 重做）。
/// 单指：左半边上下滑 = 亮度，右半边上下滑 = 音量，左右滑 = 快进退（中间出预览），
///       单击 = 暂停 / 继续（立刻生效），双击 = 点赞（第一下的暂停会撤回），长按 = 2×（按住下滑锁定 / 上滑解锁）。
/// 双指：上滑下一集（推荐页下一部）、下滑上一集、右滑返回上一层、左滑进详情（上详情、下选集），双指双击 = 铺满 / 完整画面。
/// 按钮常驻在触控板下部（没有「更多」键）：底部进度条 + 时间，上面两行——
///   第一行 点赞 / 评论 / 收藏，第二行 选集 · 清晰度 · 倍速 · 弹幕 · 画面 · 沉浸式 · 环境光 · 投屏 · 画中画 · 截图 · 锁定 · 退出，
///   清晰度 / 倍速 / 弹幕点开在两行上方展开选项，不弹单独的框。
/// 沉浸式：播放时按钮全藏、只剩触控板；暂停时按钮回来。
struct HGConsolePane: View {
    let session: HGPlaybackSession
    @Binding var deskLight: Bool
    /// 视频左上角的剧名：暂停时显示
    @Binding var titleShown: Bool
    @Binding var danmakuOn: Bool
    @Binding var danmakuInConsole: Bool
    let danmakuMenu: HGDanmakuMenuModel
    /// 折痕带落在本面板顶部的那一截，内容从它下面开始
    var creaseTop: CGFloat
    /// 上半屏视频窗格高度（倒影按它算画面实际显示宽度）
    var videoHeight: CGFloat = 0
    var bottomInset: CGFloat
    /// 沉浸式：只留触控板，进度条和「更多」都藏起来
    var immersive: Bool = false
    var fillWidth: Bool = true
    var castActive: Bool = false
    var onBack: () -> Void
    var onEpisodes: () -> Void
    var onComments: () -> Void = {}
    var onSendDanmaku: () -> Void = {}
    var onLikeBurst: () -> Void = {}
    var onToggleImmersive: () -> Void = {}
    var onToggleFill: () -> Void = {}
    var onCast: () -> Void = {}
    var onDetail: () -> Void = {}
    var flash: (String) -> Void
    var onNext: () -> Void = {}
    var onPrevious: () -> Void = {}

    @State private var library = HGLibrary.shared
    @State private var seeking = false
    @State private var anchor: Double = 0
    @State private var target: Double = 0
    @State private var locked = false
    @State private var lockHint = false
    @State private var lockHintTask: Task<Void, Never>?
    @State private var sub: Sub?
    @State private var adjust: Adjust?
    @State private var adjustBase: Double = 0
    @State private var adjustHideTask: Task<Void, Never>?
    @State private var padSize: CGSize = .zero
    @State private var volume: Float = 0.5
    @State private var brightness: CGFloat = 0.5
    @State private var boostOn = false
    /// 上一下单击是不是切了播放（双击点赞时要撤回）
    @State private var tapToggled = false
    @AppStorage(HGTapGuard.key) private var tapGuard = false
    /// 防误触：单击后触控板中间的暂停键正露着
    @State private var tapKey = false
    @State private var tapKeyTask: Task<Void, Never>?
    @State private var hint = false
    @AppStorage(HGQuality.key) private var qualityRaw = HGQuality.auto.rawValue
    @AppStorage(DYDanmakuPolicy.densityKey) private var danmakuDensity = DYDanmakuPolicy.Density.standard.rawValue
    @AppStorage(DYDanmakuStyle.opacityKey) private var danmakuOpacity = 1.0
    @AppStorage(DYDanmakuStyle.fontKey) private var danmakuFont = 17.0
    @AppStorage(DYDanmakuPolicy.styleKey) private var danmakuStyleRaw = DYDanmakuPolicy.Style.top.rawValue
    @AppStorage(DYDanmakuPolicy.topLinesKey) private var danmakuTopLines = DYDanmakuPolicy.Style.top.defaultLines
    @AppStorage(DYDanmakuPolicy.bubbleLinesKey) private var danmakuBubbleLines = DYDanmakuPolicy.Style.bubble.defaultLines
    private var danmakuStyle: DYDanmakuPolicy.Style { .init(rawValue: danmakuStyleRaw) ?? .top }
    /// 行数跟着当前样式走：读写的都是这个样式自己那一份
    private var danmakuLines: Int { danmakuStyle == .top ? danmakuTopLines : danmakuBubbleLines }
    private func setDanmakuLines(_ v: Int) { if danmakuStyle == .top { danmakuTopLines = v } else { danmakuBubbleLines = v } }

    enum Sub { case quality, rate, danmaku, sleep }
    enum Adjust { case brightness, volume }

    private static let rates = HGLibrary.rates
    private let side: CGFloat = 16
    private var bottomPad: CGFloat { max(bottomInset, 12) }
    private var quality: HGQuality { HGQuality(rawValue: qualityRaw) ?? .auto }

    var body: some View {
        GeometryReader { g in
            ZStack {
                background
                if danmakuOn && danmakuInConsole && !seeking && !locked {
                    HGConsoleDanmaku(items: session.danmaku, clock: session.clock, top: creaseTop + 8, carry: session.danmakuCarry)
                        .padding(.bottom, showButtons ? bottomPad + 200 : 0)   // 别压在常驻按钮上
                        .accessibilityElement()
                        .accessibilityIdentifier("hg.console.danmaku")
                        .accessibilityValue("\(session.danmaku.count)")
                }
                surface
                if locked {
                    lockedLayer
                } else if seeking {
                    seekLayer(g.size)
                } else {
                    if !showButtons {
                        HGCornerBrackets()
                            .padding(.horizontal, 20)
                            .padding(.top, creaseTop + 18)
                            .padding(.bottom, bottomPad + 10)
                            .allowsHitTesting(false)
                    }
                    if hint {
                        hintView.padding(.top, creaseTop + 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .transition(.opacity)
                    }
                    // 防误触：按钮放在触控板空白处正中，让开下面常驻的按钮；选项展开时先不出
                    if tapGuard, sub == nil, session.failed == nil, tapKey || session.userPaused {
                        HGPlayKey(paused: session.userPaused, background: .white.opacity(0.16)) { session.togglePlay(); hideTapKey() }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.top, creaseTop)
                            .padding(.bottom, showButtons ? bottomPad + 166 : 0)
                            .transition(.opacity)
                    }
                    VStack(spacing: 10) {
                        Spacer(minLength: 0)
                        if showButtons {
                            morePanel
                            bottomBar
                        }
                    }
                    .transition(.opacity)
                    .padding(.top, creaseTop + 8)
                    .padding(.horizontal, 12)
                    .padding(.bottom, bottomPad)
                }
                if let adjust { adjustHUD(adjust).padding(.top, creaseTop).allowsHitTesting(false).transition(.opacity) }
                HGVolumeHost().frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.2), value: showButtons)
            .animation(.easeOut(duration: 0.2), value: sub)
            .animation(.easeOut(duration: 0.15), value: seeking)
            .animation(.easeOut(duration: 0.2), value: immersive)
            .onAppear { padSize = g.size }
            .onChange(of: g.size) { _, s in padSize = s }
        }
        .onAppear {
            volume = AVAudioSession.sharedInstance().outputVolume
            brightness = HGScreenBrightness.value
            showHintOnce()
        }
        .onChange(of: showButtons) { _, on in if !on { sub = nil } }
        .onChange(of: locked) { _, on in HGOrientation.setFrozen(on) }
        .onDisappear { if locked { locked = false }; HGOrientation.setFrozen(false) }
        .onChange(of: session.userPaused, initial: true) { _, p in titleShown = p }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.console")
        .accessibilityValue(locked ? "locked" : seeking ? "seeking" : showButtons ? "buttons" : "immersive")
    }

    // MARK: 背景：黑底 + 环境光投影（画面颜色从折痕倒影下来）

    private var background: some View {
        ZStack {
            Color.black
            if deskLight {
                DYDeskLight(top: creaseTop, videoHeight: videoHeight).blendMode(.screen).opacity(0.9)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: 触控板手势

    private var surface: some View {
        HGTrackpadSurface(
            onTapDanmaku: { p, v in
                danmakuMenu.touch(p, in: v, carry: session.danmakuCarry)
                return danmakuMenu.tap()
            },
            onTap: {
                tapToggled = false
                if locked { showLockHint(); return }
                if sub != nil { sub = nil; return }
                guard !seeking else { return }
                if tapGuard { guardTap() } else { session.togglePlay() }
                tapToggled = true
            },
            onDoubleTap: {
                guard tapToggled, !locked else { return }
                tapToggled = false
                if tapGuard { hideTapKey() } else { session.togglePlay() }   // 撤回第一下的暂停
                if session.external != nil { return }
                if !library.isLiked(session.episode.vid) { library.toggleLike(session.episode.vid, series: session.series) }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onLikeBurst()
            },
            onPanBegan: { axis, start, size in
                guard !locked, !boostOn else { return }
                padSize = size
                if axis == .horizontal {
                    beginSeek()
                } else {
                    let kind: Adjust = start.x < size.width / 2 ? .brightness : .volume
                    adjustHideTask?.cancel()
                    if kind == .volume { volume = AVAudioSession.sharedInstance().outputVolume } else { brightness = HGScreenBrightness.value }
                    adjustBase = kind == .volume ? Double(volume) : Double(brightness)
                    withAnimation(.easeOut(duration: 0.12)) { adjust = kind }
                }
            },
            onPanChanged: { t in
                if seeking {
                    let d = session.duration
                    guard d > 0 else { return }
                    target = max(0, min(d, anchor + Double(t.width / max(padSize.width, 1)) * d * 0.9))
                    session.requestPreview(target)
                } else if let adjust {
                    // 手指走过触控板 70% 高度 = 0 → 100%
                    let v = max(0, min(1, adjustBase - Double(t.height / max(padSize.height * 0.7, 1))))
                    if adjust == .volume { volume = Float(v); HGSystemVolume.set(Float(v)) }
                    else { brightness = CGFloat(v); HGScreenBrightness.set(CGFloat(v)) }
                }
            },
            onPanEnded: { cancelled in
                if seeking {
                    if cancelled { session.endPreview(); seeking = false } else { endSeek() }
                }
                if adjust != nil {
                    adjustHideTask?.cancel()
                    adjustHideTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.25)) { adjust = nil }
                    }
                }
            },
            onHold: { on in
                if on {
                    guard !locked, !seeking else { return }
                    boostOn = true
                    session.setBoost(true)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else if boostOn {
                    boostOn = false
                    session.setBoost(false)
                }
            },
            onHoldLock: { down in
                guard boostOn else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if down { session.lockBoost() } else { session.unlockBoost() }
            },
            onSwipe: { dir in
                if locked { showLockHint(); return }
                dismissHint()
                HGGestureHint.markUsed()
                switch dir {
                case .up: onNext()
                case .down: onPrevious()
                case .right: sub = nil; onBack()
                case .left:
                    // 有展开的选项：双指左滑先收选项
                    if sub != nil { sub = nil } else { onDetail() }
                }
            },
            onTwoFingerDoubleTap: {
                guard !locked else { return }
                HGGestureHint.markUsed()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onToggleFill()
            })
        .accessibilityIdentifier("hg.console.pad")
        .accessibilityLabel("sid=\(session.series.series_id) ep=\(session.episode.number)")
        .accessibilityValue("\(Int(session.position))")
    }

    /// 等一下确认不是双击再出按钮：按钮就在正中，出早了双击的第二下会点到它
    private func guardTap() {
        guard !session.userPaused else { return }
        let show = !tapKey
        tapKeyTask?.cancel()
        tapKeyTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { tapKey = show }
            guard show else { return }
            try? await Task.sleep(for: .seconds(HGTapGuard.hideSeconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { tapKey = false }
        }
    }

    private func hideTapKey() { tapKeyTask?.cancel(); tapKey = false }

    private func beginSeek() {
        seeking = true; anchor = session.position; target = anchor; sub = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func endSeek() {
        if seeking { session.seek(to: target); session.endPreview() }
        seeking = false
    }

    /// 按钮在不在：非沉浸式常驻；沉浸式只在暂停时出来
    private var showButtons: Bool { !immersive || session.userPaused }

    // MARK: 底部：进度条 + 时间

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Text(fmt(session.position)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
            HGHeatBar(position: session.position, duration: session.duration,
                      heat: HGHeat.peaks(session.danmaku, duration: session.duration),
                      active: false) { frac, phase in
                let d = session.duration
                guard d > 0 else { return }
                switch phase {
                case .began: beginSeek(); target = frac * d; session.requestPreview(target)
                case .changed: target = frac * d; session.requestPreview(target)
                case .ended: target = frac * d; endSeek()
                }
            }
            .accessibilityIdentifier("hg.console.bar")
            Text(fmt(session.duration)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
        }
        .frame(height: 32)
    }

    // MARK: 常驻按钮：两行 + 上方选项

    private var morePanel: some View {
        VStack(spacing: 10) {
            if let sub { subPanel(sub).transition(.opacity.combined(with: .move(edge: .bottom))) }
            if session.external == nil { socialRow }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if session.external == nil || session.episodes.count > 1 { tile("list.number", "选集", id: "hg.console.episodes") { onEpisodes() } }
                    if session.external == nil { tile("sparkles.tv", quality == .auto ? "清晰度" : quality.title, on: sub == .quality, id: "hg.console.quality") { toggleSub(.quality) } }
                    tile("gauge.with.dots.needle.33percent", session.rate == 1 ? "倍速" : String(format: "%g×", session.rate),
                         on: sub == .rate, id: "hg.console.rate") { toggleSub(.rate) }
                    if session.external == nil { tile(danmakuOn ? "text.bubble" : "text.bubble.badge.xmark", danmakuOn ? "弹幕" : "弹幕关",
                         on: sub == .danmaku, id: "hg.console.danmakuButton") { toggleSub(.danmaku) } }
                    tile("timer", sleepTimer.title, on: sub == .sleep || sleepTimer.active, id: "hg.console.sleep") { toggleSub(.sleep) }
                    tile(fillWidth ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                         fillWidth ? "完整画面" : "铺满", id: "hg.console.fill") { onToggleFill() }
                    tile("arrow.up.left.and.arrow.down.right.rectangle", "沉浸式", on: immersive, id: "hg.console.immersive") {
                        onToggleImmersive()
                    }
                    tile("hand.raised.slash", "防误触", on: tapGuard, id: "hg.console.tapGuard") {
                        hideTapKey()
                        tapGuard.toggle()
                        flash(tapGuard ? "防误触：单击出按钮，点按钮才暂停" : "已关闭防误触")
                    }
                    tile(deskLight ? "light.max" : "light.min", "环境光", on: deskLight, id: "hg.console.ambient") {
                        withAnimation(.easeOut(duration: 0.3)) { deskLight.toggle() }
                        flash(deskLight ? "环境光投影：开" : "环境光投影：关")
                    }
                    if session.external == nil { tile("tv", castActive ? "停止投屏" : "投到电视", on: castActive, id: "hg.console.tv") { onCast() } }
                    VStack(spacing: 4) {
                        HGAirPlayButton().frame(width: 30, height: 26)
                        Text("隔空播放").font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 62)
                    .background(tileBackground(false))
                    .accessibilityLabel("投屏")
                    .accessibilityIdentifier("hg.console.airplay")
                    if session.pip.supported {
                        tile("pip.enter", "画中画", id: "hg.console.pip") { session.pip.start() }
                    }
                    tile("camera", "截图", id: "hg.console.shot") { takeShot() }
                    tile("lock.open", "锁定", id: "hg.console.lock") {
                        locked = true
                        flash("已锁定，轻点触控板显示解锁")
                    }
                    tile("xmark", "退出", id: "hg.player.close") { onBack() }
                }
            }
            .scrollClipDisabled()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.console.morePanel")
    }

    @ViewBuilder private var socialRow: some View {
        let liked = library.isLiked(session.episode.vid)
        let fav = library.isFavorite(session.series.id)
        let stat = session.episodeStat
        HStack(spacing: 8) {
            if session.series.source == .hongguo {
                wide(liked ? "heart.fill" : "heart",
                     stat?.likes.map { DDMedia.count($0 + (liked ? 1 : 0)) } ?? "点赞", on: liked, tint: liked ? HGTheme.accent : nil,
                     id: "hg.console.like") {
                    library.toggleLike(session.episode.vid, series: session.series)
                }
                wide("ellipsis.bubble", stat?.comments.map { DDMedia.count($0) } ?? "评论", id: "hg.console.comments") { onComments() }
            }
            wide(fav ? "star.fill" : "star", fav ? "已收藏" : "收藏", on: fav, tint: fav ? .yellow : nil, id: "hg.console.favorite") {
                library.toggleFavorite(session.series)
            }
        }
        .frame(height: 52)
    }

    private var sleepTimer: HGSleepTimer { .shared }

    private func toggleSub(_ s: Sub) { sub = sub == s ? nil : s }

    @ViewBuilder private func subPanel(_ s: Sub) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch s {
            case .quality:
                HStack {
                    Text("清晰度").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(qualityNote).font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                HStack(spacing: 6) {
                    ForEach(HGQuality.allCases) { q in
                        choice(q.title, on: quality == q, id: "hg.console.quality.\(q.title)") {
                            session.setQuality(q)
                            if q != .auto, let w = HGQuality.pick(tiers: session.availableTiers, pref: q), w != q.rawValue {
                                flash("本集没有 \(q.title)，用 \(w)P")
                            }
                        }
                    }
                }
            case .rate:
                Text("倍速").font(.subheadline.weight(.semibold))
                HStack(spacing: 6) {
                    ForEach(Self.rates, id: \.self) { r in
                        choice(String(format: "%g×", r), on: r == session.rate, id: "hg.console.rate.\(r)") { session.setRate(r) }
                    }
                }
            case .sleep:
                HStack {
                    Text("定时关闭").font(.subheadline.weight(.semibold))
                    Spacer()
                    choice("不定时", on: !sleepTimer.active, id: "hg.console.sleep.off") { sleepTimer.set(.off) }
                        .frame(width: 80)
                }
                optionRow("分钟后") {
                    ForEach(HGSleepTimer.minuteOptions, id: \.self) { m in
                        choice("\(m) 分", on: sleepTimer.mode == .minutes(m), id: "hg.console.sleep.m\(m)") { sleepTimer.set(.minutes(m)) }
                    }
                }
                optionRow("看完") {
                    ForEach(HGSleepTimer.episodeOptions, id: \.self) { n in
                        choice(HGSleepTimer.episodeTitle(n), on: sleepTimer.mode == .episodes(n), id: "hg.console.sleep.e\(n)") { sleepTimer.set(.episodes(n)) }
                    }
                }
            case .danmaku:
                Toggle(isOn: $danmakuOn) { Text("弹幕").font(.subheadline.weight(.semibold)) }
                    .tint(.green)
                    .accessibilityIdentifier("hg.console.danmaku.toggle")
                if session.series.source == .hongguo {
                    choice("发一条弹幕", on: false, id: "hg.console.danmaku.send") { onSendDanmaku() }
                }
                Group {
                    optionRow("位置") {
                        choice("影片区", on: !danmakuInConsole, id: "hg.console.danmaku.video") { danmakuInConsole = false }
                        choice("触控板", on: danmakuInConsole, id: "hg.console.danmaku.console") { danmakuInConsole = true }
                    }
                    optionRow("密度") {
                        ForEach(DYDanmakuPolicy.Density.allCases) { d in
                            choice(d.title, on: danmakuDensity == d.rawValue, id: "hg.console.danmaku.density.\(d.rawValue)") { danmakuDensity = d.rawValue }
                        }
                    }
                    optionRow("不透明度") {
                        ForEach(DYDanmakuStyle.opacities, id: \.value) { o in
                            choice(o.title, on: abs(danmakuOpacity - o.value) < 0.01, id: "hg.console.danmaku.opacity.\(Int(o.value * 100))") { danmakuOpacity = o.value }
                        }
                    }
                    optionRow("字号") {
                        ForEach(DYDanmakuStyle.fontSizes, id: \.size) { f in
                            choice(f.title, on: abs(danmakuFont - f.size) < 0.1, id: "hg.console.danmaku.font.\(Int(f.size))") { danmakuFont = f.size }
                        }
                    }
                    optionRow("显示位置") {
                        ForEach(DYDanmakuPolicy.Style.allCases) { st in
                            choice(st.title, on: danmakuStyle == st, id: "hg.console.danmaku.style.\(st.rawValue)") { danmakuStyleRaw = st.rawValue }
                        }
                    }
                    optionRow("显示行数") {
                        ForEach(danmakuStyle.lineOptions, id: \.value) { o in
                            choice(o.title, on: danmakuLines == o.value, id: "hg.console.danmaku.lines.\(o.value)") { setDanmakuLines(o.value) }
                        }
                    }
                }
                .disabled(!danmakuOn).opacity(danmakuOn ? 1 : 0.4)
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.08), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.console.sub")
    }

    private var qualityNote: String {
        let t = session.playingTier
        guard t > 0 else { return "" }
        let now = t >= 1000 ? "1080P" : "\(t)P"
        return quality == .auto ? "自动 · 当前 \(now)" : "当前 \(now)"
    }

    private func optionRow<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.white.opacity(0.6)).frame(width: 56, alignment: .leading)
            content()
        }
    }

    // MARK: 亮度 / 音量提示

    private func adjustHUD(_ a: Adjust) -> some View {
        let v = a == .volume ? Double(volume) : Double(brightness)
        let icon = a == .brightness ? "sun.max.fill" : (v <= 0.01 ? "speaker.slash.fill" : v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
        return HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 24)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white).frame(width: g.size.width * v)
                }
            }
            .frame(width: 150, height: 6)
            Text("\(Int((v * 100).rounded()))").font(.footnote.monospacedDigit().weight(.semibold)).frame(width: 30, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Color(white: 0.14).opacity(0.92), in: Capsule())
        .accessibilityIdentifier(a == .volume ? "hg.console.volume.hud" : "hg.console.brightness.hud")
    }

    // MARK: 首次提示

    private var hintView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("触控板").font(.subheadline.weight(.semibold))
            Group {
                Text("双指上 / 下滑：下一集 / 上一集")
                Text("双指左滑：详情　双指右滑：返回")
                Text("双指双击：铺满 / 完整画面")
                Text("单指左边上下滑：亮度　右边：音量")
                Text(tapGuard ? "单击出暂停键　双击点赞　长按 2×" : "单击暂停 / 继续　双击点赞　长按 2×")
            }
            .font(.caption).foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(Color(white: 0.12).opacity(0.9), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityIdentifier("hg.console.hint")
    }

    /// 没用过双指手势时，每次启动 App 后第一次在触控板上看视频提示一次（开播后再弹，6 秒收）
    private func showHintOnce() {
        guard !HGGestureHint.used, !HGGestureHint.consoleShown else { return }
        HGGestureHint.consoleShown = true
        Task { @MainActor in
            for _ in 0..<30 where !(session.isPlaying && session.position > 0.5) {
                try? await Task.sleep(for: .milliseconds(500))
            }
            withAnimation(.easeOut(duration: 0.3)) { hint = true }
            try? await Task.sleep(for: .seconds(6))
            withAnimation(.easeOut(duration: 0.4)) { hint = false }
        }
    }

    private func dismissHint() { if hint { withAnimation(.easeOut(duration: 0.2)) { hint = false } } }

    // MARK: 零件

    private func tileBackground(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(on ? Color.white : Color(white: 0.13))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.07), lineWidth: 1))
    }

    /// 第二行小方块：图标在上、文字在下
    private func tile(_ icon: String, _ text: String, on: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(height: 24)
                Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(on ? .black : .white)
            .padding(.horizontal, 2)
            .frame(width: 66, height: 62)
            .background(tileBackground(on))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityIdentifier(id)
        .accessibilityValue(on ? "on" : "off")
    }

    /// 第一行宽按钮：图标 + 文字横排，三个等分
    private func wide(_ icon: String, _ text: String, on: Bool = false, tint: Color? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(tint ?? .white)
                Text(text).font(.subheadline.weight(.medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(tileBackground(false))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityIdentifier(id)
        .accessibilityValue(on ? "on" : "off")
    }

    private func choice(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(on ? .semibold : .regular).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? .black : .white)
                .padding(.horizontal, 6).frame(minHeight: 32)
                .frame(maxWidth: .infinity)
                .background(on ? Color.white : Color.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityValue(on ? "on" : "off")
    }

    // MARK: 拖动层（预览居中、时间、集数，进度条跟手）

    private func seekLayer(_ size: CGSize) -> some View {
        let reserved: CGFloat = bottomPad + 28 + 14
        let area = max(80, size.height - creaseTop - 6 - reserved)
        let textH: CGFloat = 52
        let aspect = max(0.4, min(2.4, session.videoAspect))
        let imgH0 = max(40, area - textH - 8)
        let imgW = min(size.width - 2 * side, imgH0 * aspect)
        let imgH = imgW / aspect
        return VStack(spacing: 0) {
            Spacer(minLength: creaseTop + 6)
            VStack(spacing: 4) {
                Group {
                    if let img = session.seekPreviewImage {
                        Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.white.opacity(0.06).overlay(ProgressView().tint(.white))
                    }
                }
                .frame(width: imgW, height: imgH)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("hg.console.preview")
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(fmt(target)).font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    Text("/ " + fmt(session.duration)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                }
                Text(session.episodeName).font(.footnote).foregroundStyle(.white.opacity(0.85))
            }
            .foregroundStyle(.white)
            Spacer(minLength: 6)
            HStack(spacing: 10) {
                Text(fmt(target)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                HGHeatBar(position: target, duration: session.duration,
                          heat: HGHeat.peaks(session.danmaku, duration: session.duration), active: true) { _, _ in }
                Text(fmt(session.duration)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
            }
            .frame(height: 28)
        }
        .padding(.horizontal, side)
        .padding(.bottom, bottomPad + 8)
        .allowsHitTesting(false)
    }

    // MARK: 锁定层

    private var lockedLayer: some View {
        ZStack {
            if lockHint {
                Button {
                    locked = false; lockHint = false
                    flash("已解锁")
                } label: {
                    Label("解锁", systemImage: "lock.fill").font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .ddMediaGlassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.console.unlock")
                .transition(.opacity)
            }
        }
        .padding(.top, creaseTop)
        .animation(.easeOut(duration: 0.2), value: lockHint)
    }

    private func showLockHint() {
        lockHint = true
        lockHintTask?.cancel()
        lockHintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            lockHint = false
        }
    }

    // MARK: 截图

    private func takeShot() {
        Task { @MainActor in
            guard let img = await session.snapshot() else { flash("截图失败"); return }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { flash("没有相册写入权限"); return }
            do {
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: img) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                flash("截图已存到相册")
            } catch { flash("截图保存失败") }
        }
    }

    private func fmt(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "00:00" }
        let s = Int(t); return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// 手势提示：用户真的用双指手势触发过一次（左滑进详情 / 右滑返回 / 双指双击铺满）之后就永远不再提示。
/// 没触发过：每次启动 App 第一次看视频仍会提示一次（同一次打开不重复）。
/// 「已用过」记在本机 UserDefaults，App 更新不会清掉（只有卸载重装才会重置）。
@MainActor enum HGGestureHint {
    static let usedKey = "hg.hint.twoFingerUsed"
    static var consoleShown = false
    static var playerShown = false
    static var used: Bool { UserDefaults.standard.bool(forKey: usedKey) }
    static func markUsed() {
        guard !used else { return }
        UserDefaults.standard.set(true, forKey: usedKey)
    }
}

// MARK: - 触控板手势宿主（UIKit）
/// SwiftUI 手势分不清单指 / 双指、也不好做「单击立刻生效 + 双击撤回」，下沉 UIKit：
/// 单指 tap（双击在这里按 0.35 秒内同一处判定）、单指 pan（起手定轴）、长按、双指 pan（一次只认一个方向）、双指双击。
struct HGTrackpadSurface: UIViewRepresentable {
    enum Swipe { case up, down, left, right }
    /// 单击先问它：返回 true 表示点的是弹幕（或收起弹幕菜单），不再走 onTap
    var onTapDanmaku: (CGPoint, UIView) -> Bool = { _, _ in false }
    var onTap: () -> Void
    var onDoubleTap: () -> Void
    var onPanBegan: (Axis, CGPoint, CGSize) -> Void
    var onPanChanged: (CGSize) -> Void
    /// 参数：是否被取消（第二根手指落下 / 系统打断）
    var onPanEnded: (Bool) -> Void
    var onHold: (Bool) -> Void
    /// 长按后手指下滑一段 = true（锁定 2×），上滑一段 = false（解锁）
    var onHoldLock: (Bool) -> Void
    var onSwipe: (Swipe) -> Void
    var onTwoFingerDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let c = context.coordinator
        c.view = v
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let twoTap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.twoTap(_:)))
        twoTap.numberOfTouchesRequired = 2
        twoTap.numberOfTapsRequired = 2
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.long(_:)))
        long.minimumPressDuration = DYBoostTiming.holdSeconds
        long.allowableMovement = 12
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.two(_:)))
        two.minimumNumberOfTouches = 2
        two.maximumNumberOfTouches = 2
        for g in [tap, twoTap, long, pan, two] as [UIGestureRecognizer] { g.delegate = c; v.addGestureRecognizer(g) }
        c.long = long; c.pan = pan; c.two = two
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.parent = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HGTrackpadSurface
        weak var view: UIView?
        weak var long: UILongPressGestureRecognizer?
        weak var pan: UIPanGestureRecognizer?
        weak var two: UIPanGestureRecognizer?
        private var lastTap = Date.distantPast
        private var lastTapAt = CGPoint.zero
        private var holding = false
        private var holdEnd = Date.distantPast
        private var holdStartY: CGFloat = 0
        private var holdLocked = false
        private var panActive = false
        private var twoFired = false
        init(_ p: HGTrackpadSurface) { parent = p }

        @objc func tap(_ g: UITapGestureRecognizer) {
            // 长按松手系统会补一个单击，吞掉
            if holding || Date().timeIntervalSince(holdEnd) < 0.6 { return }
            let pt = g.location(in: view), now = Date()
            if let v = view, now.timeIntervalSince(lastTap) >= 0.35, parent.onTapDanmaku(pt, v) { return }
            if now.timeIntervalSince(lastTap) < 0.35, hypot(pt.x - lastTapAt.x, pt.y - lastTapAt.y) < 60 {
                lastTap = .distantPast
                parent.onDoubleTap()
                return
            }
            lastTap = now; lastTapAt = pt
            parent.onTap()
        }

        @objc func twoTap(_ g: UITapGestureRecognizer) {
            lastTap = .distantPast
            parent.onTwoFingerDoubleTap()
        }

        @objc func long(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                holding = true; holdLocked = false
                holdStartY = g.location(in: view).y
                g.allowableMovement = .greatestFiniteMagnitude
                parent.onHold(true)
            case .changed:
                let dy = g.location(in: view).y - holdStartY
                if !holdLocked, abs(dy) > 50 { holdLocked = true; parent.onHoldLock(dy > 0) }
            case .ended, .cancelled, .failed:
                g.allowableMovement = 12
                if holding { holding = false; holdEnd = Date(); parent.onHold(false) }
            default: break
            }
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            let t = g.translation(in: v)
            switch g.state {
            case .began:
                panActive = true
                let at = g.location(in: v)
                parent.onPanBegan(abs(t.x) >= abs(t.y) ? .horizontal : .vertical,
                                  CGPoint(x: at.x - t.x, y: at.y - t.y), v.bounds.size)
                parent.onPanChanged(CGSize(width: t.x, height: t.y))
            case .changed:
                parent.onPanChanged(CGSize(width: t.x, height: t.y))
            case .ended:
                if panActive { panActive = false; parent.onPanEnded(false) }
            case .cancelled, .failed:
                if panActive { panActive = false; parent.onPanEnded(true) }
            default: break
            }
        }

        @objc func two(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            switch g.state {
            case .began:
                twoFired = false
                // 第二根手指落下：单指快进 / 调节作废
                if let pan, pan.state == .began || pan.state == .changed { pan.isEnabled = false; pan.isEnabled = true }
            case .changed, .ended:
                guard !twoFired else { return }
                let t = g.translation(in: v), vel = g.velocity(in: v)
                let dist = hypot(t.x, t.y)
                guard dist >= 56 || (dist > 26 && hypot(vel.x, vel.y) > 600) else { return }
                let horizontal = abs(t.x) > abs(t.y)
                // 斜着划不算：主方向要比另一方向大 30%
                guard max(abs(t.x), abs(t.y)) > min(abs(t.x), abs(t.y)) * 1.3 else { return }
                twoFired = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                parent.onSwipe(horizontal ? (t.x < 0 ? .left : .right) : (t.y < 0 ? .up : .down))
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g === pan { return g.numberOfTouches <= 1 && !holding }
            if g === two { return !holding }
            return true
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool {
            // 单指拖着再落第二根指头：双指要能接管（began 里取消单指）
            (g === two && o === pan) || (g === pan && o === two)
        }
    }
}

// MARK: - 双指左滑收起（评论 / 详情这种自带滚动的区域用）
/// 识别器挂在窗口上、不吞触摸（cancelsTouchesInView = false），只认落在本视图范围里的双指横滑（左右都算）；单指滚动照常。
struct HGTwoFingerSwipeCatcher: UIViewRepresentable {
    var onLeft: () -> Void
    func makeUIView(context: Context) -> CatcherView {
        let v = CatcherView(); v.onLeft = onLeft; v.isUserInteractionEnabled = false; v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: CatcherView, context: Context) { v.onLeft = onLeft }

    final class CatcherView: UIView, UIGestureRecognizerDelegate {
        var onLeft: () -> Void = {}
        private var rec: UIPanGestureRecognizer?
        private var fired = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let rec { rec.view?.removeGestureRecognizer(rec); self.rec = nil }
            guard let w = window else { return }
            let r = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            r.minimumNumberOfTouches = 2; r.maximumNumberOfTouches = 2
            r.cancelsTouchesInView = false
            r.delegate = self
            w.addGestureRecognizer(r)
            rec = r
        }
        @objc private func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began: fired = false
            case .changed, .ended:
                guard !fired else { return }
                let t = g.translation(in: self), v = g.velocity(in: self)
                // 左滑、右滑都算「回去」（老板习惯右滑返回，触控板上左滑进来的也想左滑回去）
                if abs(t.x) >= 56 || (abs(t.x) > 26 && abs(v.x) > 600), abs(t.x) > abs(t.y) * 1.3 {
                    fired = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onLeft()
                }
            default: break
            }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            window != nil && !isHidden && bounds.contains(touch.location(in: self))
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: - 进度条（带弹幕热度点）

enum HGHeat {
    /// 弹幕扎堆的时间点 = 高能点：40 段直方图里超过均值 1.8 倍的段，最多 6 个
    static func peaks(_ items: [DYDanmaku], duration: Double) -> [Double] {
        guard duration > 10, items.count >= 20 else { return [] }
        let bins = 40
        var c = [Int](repeating: 0, count: bins)
        for d in items {
            let i = min(bins - 1, max(0, Int(d.offset / duration * Double(bins))))
            c[i] += 1
        }
        let mean = Double(items.count) / Double(bins)
        return c.enumerated()
            .filter { Double($0.element) > mean * 1.8 }
            .sorted { $0.element > $1.element }
            .prefix(6)
            .map { (Double($0.offset) + 0.5) / Double(bins) }
    }
}

struct HGHeatBar: View {
    enum Phase { case began, changed, ended }
    let position: Double
    let duration: Double
    let heat: [Double]
    let active: Bool
    let scrub: (Double, Phase) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let frac = duration > 0 ? min(1, max(0, position / duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height: 6)
                Capsule().fill(.white.opacity(0.9))
                    .frame(width: max(6, w * frac), height: 6)
                ForEach(heat, id: \.self) { h in
                    Circle().fill(.white.opacity(0.9)).frame(width: 5, height: 5)
                        .offset(x: w * h - 2.5)
                }
                Circle().fill(.white.opacity(0.85))
                    .frame(width: active ? 22 : 18, height: active ? 22 : 18)
                    .shadow(color: .black.opacity(0.3), radius: 3)
                    .offset(x: w * frac - (active ? 11 : 9))
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let f = min(1, max(0, v.location.x / max(w, 1)))
                    scrub(f, dragging ? .changed : .began); dragging = true
                }
                .onEnded { v in
                    scrub(min(1, max(0, v.location.x / max(w, 1))), .ended); dragging = false
                })
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityValue(String(format: "%.0f", position))
    }
}

// MARK: - 音量 / 亮度

/// 胶囊滑条（参考图：左侧图标，浅色填充表示当前值，整条可拖）
struct HGCapsuleSlider: View {
    let icon: String
    let value: Double
    let set: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Rectangle().fill(.white.opacity(0.42)).frame(width: g.size.width * min(1, max(0, value)))
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.leading, 14)
            }
            .clipShape(Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                set(min(1, max(0, v.location.x / max(g.size.width, 1))))
            })
        }
        .frame(height: 38)
        .accessibilityElement()
        .accessibilityValue(String(format: "%.2f", value))
    }
}

/// 系统音量：借 MPVolumeView 里的滑条设值（同时压掉系统音量 HUD）
@MainActor enum HGSystemVolume {
    static weak var view: MPVolumeView?
    static func set(_ v: Float) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = v
        slider.sendActions(for: .valueChanged)
    }
}

struct HGVolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.alpha = 0.01
        HGSystemVolume.view = v
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) { HGSystemVolume.view = v }
}

@MainActor enum HGScreenBrightness {
    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }
    static var value: CGFloat { screen?.brightness ?? 0.5 }
    static func set(_ v: CGFloat) { screen?.brightness = v }
}

/// AirPlay 投屏按钮：系统 AVRoutePickerView（点开系统设备列表），白色图标
struct HGAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemGreen
        v.prioritizesVideoDevices = true
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

// MARK: - 四角取景框

struct HGCornerBrackets: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, l: CGFloat = 26, r: CGFloat = 8
            Path { p in
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: CGPoint(x: 0, y: r))
                p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: w - l, y: 0)); p.addLine(to: CGPoint(x: w - r, y: 0))
                p.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: l))
                p.move(to: CGPoint(x: 0, y: h - l)); p.addLine(to: CGPoint(x: 0, y: h - r))
                p.addQuadCurve(to: CGPoint(x: r, y: h), control: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: l, y: h))
                p.move(to: CGPoint(x: w - l, y: h)); p.addLine(to: CGPoint(x: w - r, y: h))
                p.addQuadCurve(to: CGPoint(x: w, y: h - r), control: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w, y: h - l))
            }
            .stroke(.white.opacity(0.22), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .accessibilityIdentifier("hg.console.brackets")
    }
}

// MARK: - 玻璃小件

extension View {
    func ddGlassRounded(_ radius: CGFloat) -> some View { modifier(HGGlassRounded(radius: radius)) }
    func ddGlassCard() -> some View { modifier(HGGlassRounded(radius: 16)) }
}

private struct HGGlassRounded: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape).environment(\.colorScheme, .dark)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.12), lineWidth: 1))
                .environment(\.colorScheme, .dark)
        }
    }
}

/// 操作台弹幕：DouDuo 弹幕引擎，区域铺满整块操作台（折痕以下），轨道数按高度算、上限 8 条。
private struct HGConsoleDanmaku: View {
    let items: [DYDanmaku]
    let clock: DYDanmakuClock
    let top: CGFloat
    let carry: DYDanmakuCarry
    @AppStorage(DYDanmakuPolicy.deduplicateKey) private var deduplicate = true
    @AppStorage(DYDanmakuPolicy.densityKey) private var densityRaw = DYDanmakuPolicy.Density.standard.rawValue
    @AppStorage(DYDanmakuStyle.opacityKey) private var opacity = 1.0
    @AppStorage(DYDanmakuStyle.fontKey) private var font = 17.0
    @AppStorage(DYDanmakuPolicy.topLinesKey) private var lineLimit = DYDanmakuPolicy.Style.top.defaultLines
    var body: some View {
        GeometryReader { g in
            let density = DYDanmakuPolicy.Density(rawValue: densityRaw) ?? .standard
            let height = max(0, g.size.height - 40 - top)
            let lane = CGFloat(font > 0 ? font : 17) + 15
            // 整块下半屏能放的更多：简约 3 / 正常 5 / 密集 8 条
            let cap = [3, 5, 8][density.rawValue]
            let lanes = min(cap, Int(height / lane))
            let block = DYDanmakuPolicy.block(lanes: lanes, laneHeight: lane, lineLimit: lineLimit)
            DYDanmakuLiveSurface(items: items, clock: clock, regionTop: top, regionHeight: block.height,
                                 lanes: block.lanes, density: .dense, deduplicate: deduplicate,
                                 opacity: opacity, fontSize: CGFloat(font > 0 ? font : 17), consoleCarry: carry)
                .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}
