import SwiftUI
import AVKit

/// DouDuo 式竖滑短剧播放页：一集一页，上下滑切集；手势层原样用 DouDuo 的 PlayerGestureView。
/// 推荐流把一屏播放页嵌进来时提供的回调
struct HGFeedHooks {
    /// 进整部剧（带上当前进度，第 1 集接着放）
    var openSeries: (Double) -> Void
    /// 书本姿态右侧选集：直接跳到第 i 集
    var openEpisode: (Int) -> Void
    /// 横屏返回键：推荐页回到发现
    var back: () -> Void = {}
    /// 桌面姿态触控板上下滑：下一部 / 上一部
    var next: () -> Void = {}
    var previous: () -> Void = {}
}

/// 右侧栏数字的上一次值：划到下一部、新数字还没读到时先显示上一部的，读到了再换
enum HGRailMemo {
    nonisolated(unsafe) private static var last: [String: String] = [:]
    static func text(_ key: String, _ value: String?) -> String {
        if let value, !value.isEmpty { last[key] = value; return value }
        return last[key] ?? ""
    }
}

/// 推荐页当前视频的菜单栏（右侧按钮栏 / 标题 / 返回键）：由当前这部交出来，推荐页画在滚动视图上面，滑动时不动
/// bare：沉浸式 / 极简播放中——推荐页顶部频道跟着藏；极简暂停时显示
struct HGFeedChrome { let id: String; let size: CGSize; let view: AnyView; var bare = false }
/// 沉浸式开关：右侧栏「沉浸式」按钮（本次打开 App 有效）+ 设置里的「自动沉浸式」。
/// 开着时：播放满 5 秒自动藏菜单；暂停立刻出菜单；继续播放再过 5 秒又藏起来。
@MainActor @Observable final class HGImmersive {
    static let shared = HGImmersive()
    /// v2：默认开（2026-12 老板定：沉浸式默认开，只留按钮开关，不再用双指右滑）
    static let autoKey = "hg.immersive.auto.v2"
    static let delay: Double = 5
    /// 手动点过按钮就以它为准；设置里改了自动开关时清掉
    var override: Bool?
    /// 推荐页上一部是不是正处在沉浸式：滑到下一部接着沉浸，不先闪 5 秒菜单
    var lastClean = false
    func isOn(auto: Bool) -> Bool { override ?? auto }
}

/// 防误触：单击画面不直接暂停，先出暂停 / 播放键，点键才生效。默认关，开过就记住
enum HGTapGuard {
    static let key = "hg.tapGuard"
    static let hideSeconds: Double = 3
}

/// 防误触的暂停 / 播放键
struct HGPlayKey: View {
    let paused: Bool
    var background: Color = .black.opacity(0.55)
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: paused ? "play.fill" : "pause.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(paused ? "播放" : "暂停")
        .accessibilityIdentifier("hg.player.playKey")
    }
}

struct HGFeedChromeKey: PreferenceKey {
    static var defaultValue: HGFeedChrome? { nil }
    static func reduce(value: inout HGFeedChrome?, nextValue: () -> HGFeedChrome?) { if let n = nextValue() { value = n } }
}

struct HGPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var session: HGPlaybackSession
    @State private var page: Int?
    @State private var library = HGLibrary.shared

    @AppStorage("hg.danmaku.on") private var danmakuOn = true
    @AppStorage(HGAppearance.key) private var appearance = HGAppearance.dark.rawValue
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
    /// 左下角剧名 + 那一排按钮实际多高：竖屏气泡弹幕贴着它的顶边往上堆
    @State private var bottomStackHeight: CGFloat = 0
    @AppStorage("hg.fillWidth") private var fillWidth = true
    @AppStorage(DYVideoAmbient.key) private var ambientLevel = DYVideoAmbient.defaultLevel
    /// 环境光：本剧封面做的静止模糊图
    @State private var coverArt: UIImage?
    /// 极简模式（DouDuo 同款）：不显示菜单栏和标题，只留右下一颗带进度外圈的返回圆键；
    /// 单击圆键弹菜单、按住看标题，点屏幕暂停时显示详情
    @AppStorage("hg.minimal") private var minimal = false
    @AppStorage(HGTapGuard.key) private var tapGuard = false
    @AppStorage(HGPadClock.key) private var padClock = true
    /// 防误触：单击后画面中间的暂停键正露着
    @State private var tapKey = false
    /// 菜单栏顶边（屏幕坐标，未下推前）；外屏竖屏信号圈比安全区伸得更下，栏顶要躲开它
    @State private var railTopY: CGFloat = 999
    /// 播放层自己的安全区（量出来的，不读窗口）
    @State private var layerInsets = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 0)
    @State private var railPush: CGFloat = 0
    @State private var peek = false

    @State private var clean = false               // 沉浸式（原「全屏」）：只留画面
    @AppStorage(HGImmersive.autoKey) private var autoImmersive = true
    @AppStorage(HGCameraCutout.key) private var cameraRing = true
    @AppStorage(HGCameraCutout.innerStatusKey) private var innerStatus = false
    /// 正在 Duo 展开内屏上（量播放层大小得出，开合时跟着变）
    @State private var onInner = false
    @State private var immersive = HGImmersive.shared
    @State private var cleanTask: Task<Void, Never>?
    /// 首次进视频：双指左滑进全集的动画提示（只出一次，几秒后自动消失）
    @State private var twoFingerHint = false
    /// 完整播放页：双指左滑打开的剧详情（推荐页走 feed.openSeries，同一个详情页）
    @State private var detailShown = false
    @State private var resumeAfterDetail = false
    @State private var coveredByDetail = false
    /// 沉浸式下 2× 锁定提示只显示 5 秒
    @State private var lockBadgeExpired = false
    @State private var lockBadgeTask: Task<Void, Never>?
    @State private var showComments = false
    @State private var showEpisodes = false
    /// 下胶囊「更多」对话框（DouDuo 概念模式）
    @State private var navMoreOpen = false
    /// Duo 外屏竖屏没铺满时画面往左挪的量（按集）
    @State private var leftShift: [String: CGFloat] = [:]
    @AppStorage(HGNavMetrics.leftKey) private var capsuleLeft = false
    @AppStorage(HGTwoFingerChoice.upKey) private var twoUp = HGTwoFingerChoice.upDefault.rawValue
    @AppStorage(HGTwoFingerChoice.downKey) private var twoDown = HGTwoFingerChoice.downDefault.rawValue
    @State private var moreSub: MoreSub?
    /// 投到电视：绑过多台时弹选择；一台没绑过走系统投屏列表
    @State private var castPick = false
    @State private var danmakuComposer = false
    /// 剧名上面的「弹」按钮（设置 → 弹幕）
    @AppStorage(HGDanmakuEntry.key) private var danmakuEntryOn = HGDanmakuEntry.defaultOn
    @State private var danmakuDraft = ""
    /// 点弹幕弹出的菜单
    @State private var danmakuMenu = HGDanmakuMenuModel()
    /// 清晰度设置（全局记住，HGQuality.current 同一个键）
    @AppStorage(HGQuality.key) private var qualityRaw = HGQuality.auto.rawValue
    private var quality: HGQuality {
        get { HGQuality(rawValue: qualityRaw) ?? .auto }
        nonmutating set { qualityRaw = newValue.rawValue }
    }
    /// 「更多」里清晰度那行右边：这集实际在放的档位
    private var qualityNote: String {
        let t = session.playingTier
        guard t > 0 else { return "" }
        let now = t >= 1000 ? "1080P" : "\(t)P"
        if quality == .auto { return "自动 · 当前 \(now)" }
        return t == quality.rawValue ? "当前 \(now)" : "当前 \(now)（本集无 \(quality.title)）"
    }
    /// 普通投屏：选电视 / 当前投屏状态
    @State private var castPickerShown = false
    @State private var cast = HGCastSession.shared
    @State private var commentTip = false
    @State private var commentTipTask: Task<Void, Never>?
    /// 评论是否占着一侧（侧滑 / 半折常驻）：本视图自己的 body 里算出来，不能用环境值读回自己
    @State private var commentsInPane = false
    /// 桌面姿态操作台在：弹幕搬到操作台上，视频上不再画
    @State private var consoleShown = false
    /// 转屏后一小段时间内，滚动位置变化不当成翻页
    @State private var resizeGuard = Date.distantPast
    /// 选集分页正在滑 / 刚停 0.3 秒内：相邻集可见；停稳后只显示当前集（DouDuo DYFeedPager 同款，防页高和视口差几点时漏出下一集）
    @State private var pagerMoving = false
    @State private var pagerIdleTask: Task<Void, Never>?
    @AppStorage("hg.deskLight") private var deskLight = true
    /// 桌面姿态弹幕位置：false = 影片区（上半屏），true = 触控区（下半屏）
    @AppStorage("hg.danmaku.inConsole") private var danmakuInConsole = false
    @State private var consoleControls = false
    @State private var seeking = false
    @State private var seekPreview: Double = 0
    @State private var seekAnchor: Double = 0
    @State private var pinchScale: CGFloat = 1
    @State private var userScale: CGFloat = 1
    @State private var edgeOffset: CGFloat = 0
    @State private var toast: String?
    /// 这条提示要垫实底：会停好几秒、得让人读完的那种，弹幕从底下过时不能透上来
    @State private var toastSolid = false
    /// 久看提醒已经弹到第几次（进页面之前的不补弹）
    @State private var careSeen = HGWatchCare.shared.firedCount
    @State private var heartBurst = false
    @State private var landscape = false
    @State private var phoneWide = false           // 直板机横屏：时间 / 静音图标会压在画面上，一直藏状态栏

    private static let rates = HGLibrary.rates

    /// 推荐流：外面传进来的会话（一部剧一个），竖滑由外层推荐页接管，本页只画一屏
    private let feed: HGFeedHooks?

    init(request: HGPlayerRequest) {
        _session = State(initialValue: HGPlaybackSession.session(for: request))
        _page = State(initialValue: request.index)
        // 电影默认完整画面，不裁两边；和短剧的「铺满」分开记
        if request.external != nil { _fillWidth = AppStorage(wrappedValue: false, "hg.fillWidth.external") }
        feed = nil
    }

    init(feedSession: HGPlaybackSession, hooks: HGFeedHooks) {
        _session = State(initialValue: feedSession)
        _page = State(initialValue: feedSession.index)
        feed = hooks
    }

    /// DouDuo DYCommentStage / DYCommentPlayerLayout 同一套几何（原样搬的 DYCommentPaneMetrics）：
    /// - 内屏平放 / 横屏（宽 ≥ 700）：点评论 → 视频缩窄，评论从右侧滑出
    /// - 半折叠书本：左视频、右评论常驻；桌面：上视频、下评论常驻 + 倒影环境光（dyDeskLight）
    /// - 外屏 / 普通竖屏：贴边底部液态玻璃面板
    /// 完整播放页自己套一层导航栈：双指左滑把剧详情推进来，详情页靠系统边缘右滑 / 返回键回视频——
    /// 跟推荐页（HGFeedView 的 navigationDestination）同一套机制。推荐页里的播放页已在推荐的导航栈里，不再套
    var body: some View {
        if feed == nil {
            NavigationStack {
                playerBody
                    .toolbarVisibility(.hidden, for: .navigationBar)
                    .navigationDestination(isPresented: $detailShown) {
                        HGDetailView(series: session.series, onPlay: { playFromDetail($0) })
                    }
            }
        } else {
            playerBody
        }
    }

    private var playerBody: some View {
        GeometryReader { outer in
            let showsComments = showComments && session.series.source == .hongguo
            let layout = DYCommentPaneMetrics(outer, isPresented: showsComments, allowsResident: true)
            ZStack(alignment: .topLeading) {
                pager
                    .frame(width: layout.videoSize.width, height: layout.videoSize.height)
                    .clipped()
                if layout.resident && !layout.sideBySide && showsComments {
                    // 桌面姿态点了触控板上的「评论」：评论直接铺在触控板上，双指左滑 / 关闭键收起
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset)
                        .id(session.episode.vid)
                        .padding(.top, layout.creaseInset)
                        .background(Color.black)
                        .overlay { HGTwoFingerSwipeCatcher { showComments = false }.allowsHitTesting(false) }
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .bottom))
                        .accessibilityIdentifier("hg.comments.console")
                } else if layout.resident && !layout.sideBySide {
                    // 竖屏半折叠（桌面）：下半屏 = 笔记本触控板
                    HGConsolePane(session: session, deskLight: $deskLight, titleShown: $consoleControls,
                                  danmakuOn: $danmakuOn, danmakuInConsole: $danmakuInConsole, danmakuMenu: danmakuMenu,
                                  creaseTop: layout.creaseInset, videoHeight: layout.videoSize.height,
                                  bottomInset: DYDuoMetrics.windowBottomInset,
                                  immersive: clean, fillWidth: fillWidth, castActive: cast.active,
                                  onBack: { if let feed { feed.back() } else { dismiss() } },
                                  onEpisodes: { if let feed { feed.openSeries(session.position) } else { showEpisodes = true } },
                                  onComments: {
                                      let locked = session.episode.number > HGCommentPolicy.publicEpisodes
                                      if locked { flash("第 \(HGCommentPolicy.publicEpisodes) 集以后的评论，目前不支持观看") }
                                      else { showComments = true }
                                  },
                                  onSendDanmaku: { openDanmakuComposer() },
                                  onLikeBurst: { likeBurst() },
                                  onToggleImmersive: { toggleConsoleImmersive() },
                                  onToggleFill: {
                                      withAnimation(.easeOut(duration: 0.25)) { fillWidth.toggle(); userScale = 1 }
                                      flash(fillWidth ? "铺满全屏" : "完整画面")
                                  },
                                  onCast: { if cast.active { stopCast() } else { castToTV() } },
                                  onDetail: { openAllEpisodes() },
                                  flash: { flash($0) },
                                  onNext: {
                                      if let feed { feed.next() }
                                      else if session.hasNext { session.next() } else { flash("已经是最后一集") }
                                  },
                                  onPrevious: {
                                      if let feed { feed.previous() }
                                      else if session.index > 0 { session.previous() } else { flash("已经是第一集") }
                                  })
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .bottom))
                } else if layout.resident && layout.sideBySide && showsComments {
                    // 书本姿态点了评论：右半屏临时换成评论，关掉回选集
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset,
                                   horizontalStatus: true, swipeRightClosesAnywhere: true)
                        .id(session.episode.vid)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) { Color(uiColor: .separator).frame(width: 0.5) }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityIdentifier("hg.comments.side")
                } else if layout.resident && layout.sideBySide {
                    // 横屏半折叠（书本）：右半屏 = 选集
                    HGEpisodeSheet(session: session, close: {}, fillsPane: true, trailingInset: layout.trailingInset,
                                   onPick: feed.map { f in { i in f.openEpisode(i) } })
                        .padding(.top, DYDuoMetrics.isDuoHardware ? 0 : DYDuoMetrics.windowSafeTop)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) { Color(uiColor: .separator).frame(width: 0.5) }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("hg.episodes.resident")
                } else if layout.showsPane {
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset,
                                   horizontalStatus: true, swipeRightClosesAnywhere: true)
                        .id(session.episode.vid)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) {
                            if layout.sideBySide { Color(uiColor: .separator).frame(width: 0.5) }
                        }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityIdentifier("hg.comments.side")
                }
            }
            .frame(width: outer.size.width, height: outer.size.height, alignment: .topLeading)
            .background(Color.black.ignoresSafeArea())
            // 书本姿态：右边是常驻选集，视频上照常显示完整菜单栏（右侧 DouDuo 液态玻璃栏）
            .onChange(of: layout.showsPane && !(layout.resident && layout.sideBySide && !showsComments), initial: true) { _, v in commentsInPane = v }
            .onChange(of: layout.resident && !layout.sideBySide, initial: true) { _, v in consoleShown = v }
            .animation(.snappy, value: layout.showsPane)
            .animation(.snappy, value: layout.resident)
            .dyBottomSheet(isPresented: Binding(
                get: { showsComments && !layout.sideBySide && !layout.resident },
                set: { if !layout.sideBySide && !layout.resident { showComments = $0 } }
            ), kind: .comments) {
                HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                               onClose: { showComments = false })
            }
        }
        .background {
            // 键盘也会算进底部安全区，那种不收，否则剧名和底栏会被顶上去
            GeometryReader { g in Color.clear.onChange(of: g.safeAreaInsets, initial: true) { _, v in if v.bottom < 120 { layerInsets = v } } }
        }
        .modifier(DYHingeStateRoot())
        .ignoresSafeArea()
        .background {
            GeometryReader { g in Color.clear.onChange(of: g.size, initial: true) { _, v in
                onInner = HGCameraCutout.isInner(v)
                phoneWide = UIDevice.current.userInterfaceIdiom == .phone && !DYDuoMetrics.isDuoHardware && v.width > v.height
            } }.ignoresSafeArea()
        }
        // 沉浸式（菜单藏起、状态栏也藏）：进度画成一圈套在灵动岛 / 外屏前摄外面；半折叠触控板有自己的进度条，不画
        .overlay {
            if clean && !consoleShown {
                if HGPadClock.supported { if padClock && !commentsInPane { HGPadClockPill(session: session) } }
                else if keepsStatus { HGCameraRing(session: session, status: true) }
                else if cameraRing { HGCameraRing(session: session) }
            }
        }
        .statusBarHidden((clean && !keepsStatus) || phoneWide)
        .persistentSystemOverlays(clean ? .hidden : .automatic)
        .modifier(HGDanmakuMenuHost(menu: danmakuMenu, session: session) { flash($0, seconds: 2) })
        .overlay(alignment: .top) { toastView }
        .onChange(of: navMoreOpen) { _, open in if !open { moreSub = nil } }
        .onChange(of: consoleShown) { _, _ in navMoreOpen = false }
        .sheet(isPresented: $castPickerShown) {
            NavigationStack { HGCastPicker { t in startCast(t) } }.presentationDetents([.medium, .large])
        }
        .overlay(alignment: .top) {
            HGCastBanner(session: cast) { stopCast() }.padding(.top, safeTop + (feed != nil ? 44 : 8))
        }
        .confirmationDialog("投到哪台电视", isPresented: $castPick, titleVisibility: .visible) {
            ForEach(DTVFinder.connected()) { tv in Button(tv.name) { cast(to: tv) } }
        }
        .fullScreenCover(isPresented: $danmakuComposer) {
            HGDanmakuComposer(text: $danmakuDraft, danmakuOn: $danmakuOn) { sendDanmaku() }
                .presentationBackground(.clear)
        }
        .sheet(isPresented: $showEpisodes) {
            HGEpisodeSheet(session: session) { showEpisodes = false }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .hgDarkGlassPanelBackground()
        }
        .onAppear {
            if feed == nil { session.onSeriesEnd = { continueNextSeason() }; session.start() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["HG_DEMO_PAUSE"] == "1" {
                Task {
                    for _ in 0..<40 {   // 等真正开播（取源 + 下载要几秒），再播 3 秒后暂停
                        try? await Task.sleep(for: .seconds(1))
                        if session.isPlaying && session.position > 3 { session.togglePlay(); return }
                    }
                }
            }
            if ProcessInfo.processInfo.environment["HG_DEMO_MORE"] == "1" {
                Task { try? await Task.sleep(for: .seconds(6)); navMoreOpen = true }
            }
            if ProcessInfo.processInfo.environment["HG_DEMO_COMMENTS"] == "1" {
                Task { try? await Task.sleep(for: .seconds(6)); showComments = true }
            }
            #endif
        }
        .onAppear {
            if coveredByDetail { coveredByDetail = false; return }   // 从详情页回来，不重复计数
            HGOrientation.playerAppeared()
        }
        .onDisappear {
            // 推剧详情进来时根视图也会 disappear：那不是离开播放页，播放器 / 转屏状态都留着
            if detailShown { coveredByDetail = true; return }
            if feed == nil { session.hide() }
            HGOrientation.playerDisappeared()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !HGBackgroundPlayback.enabled, !session.pip.active, !session.pip.starting { session.pauseForBackground() }
        }
        .onChange(of: session.lockedBoost) { _, _ in restartLockBadgeTimer() }
        .onChange(of: sleepTimer.firedCount) { _, _ in flash("定时关闭：已暂停", seconds: 3) }
        .onChange(of: HGWatchCare.shared.firedCount) { _, _ in showCareIfDue() }
        .onChange(of: scenePhase) { _, _ in showCareIfDue() }
        .onChange(of: session.index, initial: true) { _, _ in prefetchLaterSeasons() }
        .onChange(of: clean) { _, v in restartLockBadgeTimer(); immersive.lastClean = v }
        // 沉浸式：播放满 5 秒藏菜单；暂停立刻出菜单
        .onChange(of: wantsAutoClean, initial: true) { _, want in scheduleClean(want) }
        .onChange(of: pausedByUser) { _, paused in
            // 桌面触控板：单击就是暂停 / 继续，沉浸式只由双指右滑开关，暂停不退出
            if paused && clean && !consoleShown { withAnimation(.easeOut(duration: 0.2)) { clean = false } }
        }
        .onAppear {
            // 推荐页滑到下一部：上一部在沉浸式就直接接着沉浸
            if feed != nil, immersiveOn, immersive.lastClean { clean = true }
        }
        // 新手势说明卡（DouDuo 同款）：第一次进播放页弹一次
        .hgGestureGuide(eligible: !consoleShown)
        // 看视频的页面不跟白天模式：始终深色
        .environment(\.colorScheme, .dark)
        // 详情页回来（边缘右滑 / 返回键 / 详情里点了集数）：跟推荐页一样接着放
        .onChange(of: detailShown) { _, shown in
            guard !shown else { return }
            if resumeAfterDetail { session.resumeIfSuspended() }
            resumeAfterDetail = false
        }
    }

    private var immersiveOn: Bool { immersive.isOn(auto: autoImmersive) }
    /// 内屏沉浸式留着时间信号（设置里开了才算；半折叠触控板照旧藏）
    private var keepsStatus: Bool { innerStatus && onInner && !consoleShown }

    /// 该开始数 5 秒了：沉浸式开着、菜单还在、正在播、没开着面板 / 没在拖进度
    private var wantsAutoClean: Bool {
        immersiveOn && !clean && session.isPlaying && !pausedByUser && !seeking
            && !navMoreOpen && !showComments && !showEpisodes && !detailShown && !castPickerShown && !castPick
    }

    private func scheduleClean(_ want: Bool) {
        cleanTask?.cancel(); cleanTask = nil
        guard want else { return }
        cleanTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(HGImmersive.delay))
            guard !Task.isCancelled, wantsAutoClean else { return }
            withAnimation(.easeOut(duration: 0.3)) { clean = true }
        }
    }

    /// 右侧栏 / 更多里的「沉浸式」：没开 → 开并立刻藏菜单；开着（菜单露着）→ 关掉
    private func toggleImmersive() {
        navMoreOpen = false
        if immersiveOn && !clean {
            immersive.override = false
            cleanTask?.cancel(); cleanTask = nil
            flash(autoImmersive ? "已关闭沉浸式（自动沉浸式可在设置里关）" : "已退出沉浸式")
        } else {
            immersive.override = true
            withAnimation(.easeOut(duration: 0.2)) { clean = true }
            flash("沉浸式：暂停时显示菜单，播放 5 秒后自动隐藏")
        }
    }

    /// 触控板「沉浸式」按钮：开沉浸式（藏菜单只留画面 + 触控板），再滑一次关掉
    private func toggleConsoleImmersive() {
        if clean {
            immersive.override = false
            cleanTask?.cancel(); cleanTask = nil
            withAnimation(.easeOut(duration: 0.2)) { clean = false }
            flash("已退出沉浸式")
        } else {
            immersive.override = true
            navMoreOpen = false
            withAnimation(.easeOut(duration: 0.2)) { clean = true }
            flash(consoleShown ? "沉浸式：播放时藏按钮，暂停显示" : "沉浸式：播放 5 秒后藏菜单")
        }
    }

    /// 双指左滑：推荐页、完整播放页都进这部剧的详情
    private func openAllEpisodes() {
        HGGestureHint.markUsed()
        withAnimation(.easeOut(duration: 0.2)) { twoFingerHint = false }
        if let feed { feed.openSeries(session.position); return }
        if session.external != nil { if session.episodes.count > 1 { showEpisodes = true }; return }
        // 跟推荐页 openDetail 一样：suspend（不算用户暂停，菜单 / 沉浸式不跟着动），回来 resumeIfSuspended
        if session.isPlaying { session.suspend(); resumeAfterDetail = true }
        detailShown = true
    }

    /// 详情里点了某一集：同一集接着放，别的集直接切过去
    private func playFromDetail(_ r: HGPlayerRequest) {
        // 详情里切到了别的季：整个会话换成那一季（同 continueNextSeason），不是同一部剧里换集
        if r.series.series_id != session.series.series_id {
            let old = session
            resumeAfterDetail = false
            old.stop()
            let fresh = HGPlaybackSession.session(for: r)
            fresh.onSeriesEnd = { continueNextSeason() }
            session = fresh
            page = r.index
            detailShown = false
            fresh.start()
            return
        }
        if r.index != session.index {
            if resumeAfterDetail { session.resumeIfSuspended() }   // 先解除挂起，新的一集照常自动开播
            resumeAfterDetail = false
            session.go(to: r.index)
        } else if !session.isPlaying {
            resumeAfterDetail = true
            session.suspend()
        }
        detailShown = false
    }

    /// 第一次进视频：开播后弹一次双指左滑提示，4 秒后自动收
    /// 没用过双指手势时，每次启动 App 后第一次看视频（常规模式）提示一次；半折叠由触控板自己提示
    private func showTwoFingerHintOnce() async {
        guard !HGGestureHint.used, !HGGestureHint.playerShown else { return }
        for _ in 0..<30 {
            if session.isPlaying && session.position > 0.5 { break }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        }
        guard !HGGestureHint.used, !HGGestureHint.playerShown, !consoleShown, !Task.isCancelled else { return }
        HGGestureHint.playerShown = true
        withAnimation(.easeOut(duration: 0.3)) { twoFingerHint = true }
        try? await Task.sleep(for: .seconds(4))
        withAnimation(.easeOut(duration: 0.4)) { twoFingerHint = false }
    }

    /// 沉浸式下锁定 2× 后，提示只留 5 秒；退出沉浸式或重新锁定会重新显示
    private func restartLockBadgeTimer() {
        lockBadgeTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { lockBadgeExpired = false }
        guard clean, session.lockedBoost else { return }
        lockBadgeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { lockBadgeExpired = true }
        }
    }

    @ViewBuilder private var pager: some View {
        if feed != nil {
            GeometryReader { geo in
                pageView(session.index, session.episode, size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .background(Color.black)
        } else {
            // 换季后换了一部剧：分页整个重建，从新一季第 1 集开始
            episodePager.id(session.series.series_id)
        }
    }

    private var episodePager: some View {
        GeometryReader { geo in
          ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(session.episodes.enumerated()), id: \.element.id) { i, ep in
                        pageView(i, ep, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .opacity(i == session.index || pagerMoving ? 1 : 0)
                            .id(i)
                    }
                }
                .scrollTargetLayout()
                .hgDisableScrollToTop()   // 点屏幕顶部不再跳回第 1 集
            }
            // 按页对齐（不是按视口高度整倍数翻）：页高和视口差零点几点时，翻多集也不会越积越偏
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .scrollDisabled(seeking)
            .onScrollPhaseChange { _, phase in
                pagerIdleTask?.cancel()
                if phase != .idle {
                    if !pagerMoving { pagerMoving = true }
                } else {
                    pagerIdleTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        pagerMoving = false
                    }
                }
            }
            .ignoresSafeArea()
            .background(Color.black)
            .offset(x: edgeOffset)
            // 翻页即切集：下一集的播放器早已挂在它那一页上，切集只是转正，不拆不装
            .onChange(of: page) { _, p in
                guard let p, p != session.index else { return }
                // 刚转屏：页高变了，滚动位置会落到别的页上，不是用户翻页——滚回当前集，不切
                if Date() < resizeGuard {
                    HGTrace.log("转屏中 page \(p) ≠ ep\(session.index + 1)，滚回去不切集")
                    proxy.scrollTo(session.index, anchor: .top); page = session.index; return
                }
                session.go(to: p)
            }
            .onChange(of: geo.size) { _, s in
                resizeGuard = Date().addingTimeInterval(0.8)
                HGTrace.log("pager 尺寸变了 \(Int(s.width))x\(Int(s.height))，停在 ep\(session.index + 1)")
                proxy.scrollTo(session.index, anchor: .top); page = session.index
                // 尺寸来回变（切后台系统截快照）时 LazyVStack 还按旧页高排着，上面那次会差「集数×页高差」；
                // 等新页高排完再对齐一次，否则当前集被挤出视口，只剩透明的邻页，整屏黑、菜单也点不到
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !pagerMoving else { return }
                    proxy.scrollTo(session.index, anchor: .top)
                }
            }
            // 回前台兜底：后台里那次对齐可能没生效，回来按当前页高重新对准当前集
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, !pagerMoving else { return }
                resizeGuard = Date().addingTimeInterval(0.8)
                proxy.scrollTo(session.index, anchor: .top); page = session.index
                HGTrace.log("pager 回前台对齐 ep\(session.index + 1)")
            }
            // 自动连播、选集换集：直接落到那一集，不做上滑动画（手指翻页不走这里）
            .onChange(of: session.index) { _, i in if page != i { proxy.scrollTo(i, anchor: .top); page = i } }
            // scrollPosition 的初值对 LazyVStack 不生效：首帧后显式滚到起始集
            .onAppear { proxy.scrollTo(session.index, anchor: .top); page = session.index }
            .task(id: session.series.cover) {
                // 环境光：封面模糊一次，静止铺底
                coverArt = DYCoverArt.cached(session.series.coverURL)
                if coverArt == nil { coverArt = await DYCoverArt.load(session.series.coverURL) }
            }
            #if DEBUG
            // 真机自动化：每集播到 N 秒就上滑（走和手滑一样的 page 路径）
            .task {
                guard let n = Double(ProcessInfo.processInfo.environment["HG_DEMO_EPSWIPE"] ?? "") else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard session.position > n, session.hasNext else { continue }
                    withAnimation(.easeInOut(duration: 0.3)) { page = session.index + 1 }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            #endif
          }
        }
    }

    // MARK: 一页

    @ViewBuilder
    private func pageView(_ i: Int, _ ep: HGEpisode, size: CGSize) -> some View {
        ZStack {
            Color.black
            // DouDuo 同款：有播放器的页（当前集 / 预备好的下一集 / 刚滑走的上一集）各自挂着自己的环境光和画面层，
            // 这一块不放在「是不是当前集」的分支里——切集时视图身份不变，滑动途中不拆不装、不重新淡入
            if let s = session.slot(for: i) {
                if ambientLevel > 0 {
                    DYAmbientBackdrop(player: s.player, output: s.output, active: true,
                                      dim: Double(ambientLevel) / 100, fillWidth: fillWidth,
                                      seed: coverArt ?? session.ambientSeeds[ep.vid])
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityIdentifier(i == session.index ? "hg.player.ambient" : "hg.player.ambient.side")
                }
                HGVideoLayer(player: s.player, fillWidth: fillWidth, pip: session.pip, container: size,
                             isCurrent: i == session.index,
                             onReadyForDisplay: { [session, p = s.player] in session.setDisplayReady($0, for: p) },
                             onShift: { dx in if leftShift[ep.vid] != dx { leftShift[ep.vid] = dx } })
                    .offset(x: leftShift[ep.vid] ?? 0)
                    .clipped()
            } else if let poster = session.posters[ep.vid], ambientLevel > 0, let seed = coverArt ?? session.ambientSeeds[ep.vid] {
                Image(uiImage: seed).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height).clipped()
                    .overlay(Color.black.opacity(Double(ambientLevel) / 100))
                    .ignoresSafeArea().allowsHitTesting(false)
                    .overlay { posterView(poster, size: size).allowsHitTesting(false) }
            }
            // 画面层还没出第一帧：盖首帧海报（有的话），没有就模糊封面
            if !session.isDisplayReady(i), session.slot(for: i) != nil || session.posters[ep.vid] == nil {
                if let poster = session.posters[ep.vid] {
                    posterView(poster, size: size).allowsHitTesting(false)
                } else {
                    HGCover(url: session.series.coverURL).blur(radius: 18).opacity(0.35).allowsHitTesting(false)
                    if i != session.index {
                        Text("第 \(ep.number) 集").font(.headline).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            if i == session.index {
                // 沉浸式只藏菜单，弹幕照常
                if danmakuOn && (!consoleShown || !danmakuInConsole) {
                    HGDanmakuHost(session: session, topInset: safeTop, fullPane: consoleShown, page: size,
                                  leading: sideDanmakuLeading, widthLeading: sideDanmakuWidthLeading, bottomInset: sideDanmakuBottom, sideTop: sideDanmakuTop,
                                  immersive: clean, portraitLeading: portraitDanmakuLeading, portraitWidthLeading: portraitDanmakuWidthLeading,
                                  portraitBottom: portraitDanmakuBottom)
                }
                PlayerGestureView(
                    onTouchDown: { p, v in danmakuMenu.touch(p, in: v, carry: session.danmakuCarry) },
                    onTapDanmaku: { danmakuMenu.tap() },
                    onSingleTap: { singleTap() },
                    onDoubleTap: { _, _ in tapKey = false; doubleTapLike() },
                    onLongPress: { pressing in session.setBoost(pressing) },
                    onLongPressLock: { session.lockBoost(); flash("已锁定 2× 倍速") },
                    onLongPressUnlock: { session.unlockBoost(); flash("已解锁") },
                    onSeekBegan: { seekAnchor = session.position; seekPreview = session.position; seeking = true },
                    onSeekChanged: { dx, w in
                        seekPreview = max(0, min(session.duration, seekAnchor + dx / max(w, 1) * session.duration * 0.9))
                        session.requestPreview(seekPreview)
                    },
                    onSeekEnded: { if seeking { session.seek(to: seekPreview); seeking = false; session.endPreview() } },
                    onEdgeChanged: { if feed == nil { edgeOffset = $0 } },
                    onEdgeEnded: { dx, v, w in
                        if feed == nil, dx > w * 0.3 || v > 800 { dismiss() } else { withAnimation(.spring(duration: 0.25)) { edgeOffset = 0 } }
                    },
                    verticalFirst: true,
                    onPinchBegan: {},
                    // 捏合只切铺满 / 完整画面，画面不跟着手指放大（DouDuo 同款）
                    onPinchChanged: { _ in },
                    onPinchEnded: { s in
                        let want: Bool? = s > 1.12 ? true : (s < 0.9 ? false : nil)
                        guard let want, want != fillWidth else { return }
                        withAnimation(.easeOut(duration: 0.25)) { fillWidth = want }
                        userScale = 1
                        flash(want ? "铺满全屏" : "完整画面")
                    },
                    onPinchCancelled: { pinchScale = 1 },
                    onTwoFingerSwipeLeft: { openAllEpisodes() },
                    onTwoFingerSwipeRight: { HGGestureHint.markUsed(); goBack() },
                    onTwoFingerSwipeUp: { runTwoFinger(twoUp) },
                    onTwoFingerSwipeDown: { runTwoFinger(twoDown) })
                    .modifier(HGSurfaceA11y(session: session, current: page == i, number: ep.number))
                if heartBurst { Image(systemName: "heart.fill").font(.system(size: 96)).foregroundStyle(HGTheme.accent).transition(.scale.combined(with: .opacity)).allowsHitTesting(false) }
                if tapGuard {
                    // 触控板在的时候按钮画在触控板上，这里不画
                    if !consoleShown, showsPlayKey {
                        HGPlayKey(paused: session.userPaused) { session.togglePlay(); tapKey = false }
                            .transition(.opacity)
                    }
                } else if pausedByUser {
                    Image(systemName: "play.fill").font(.system(size: 54)).foregroundStyle(.white.opacity(0.75)).allowsHitTesting(false)
                }
                if session.boosting || (session.lockedBoost && !lockBadgeExpired) { boostBadge }
                if seeking && !consoleShown { seekOverlay }
                statusOverlay
                if feed == nil { chromeLayer(ep) }   // 横屏评论从右滑出时，视频缩到左边，菜单栏仍贴视频右侧
            }
        }
        .clipped()
        .task(id: tapKey) {
            guard tapKey, i == session.index else { return }
            try? await Task.sleep(for: .seconds(HGTapGuard.hideSeconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { tapKey = false }
        }
        .onChange(of: session.index) { _, _ in tapKey = false }
        // 推荐页：菜单栏不画在这一页里（页会跟着手指滑）——交给推荐页，画在滚动视图外面的固定层（DouDuo DYActiveVideoActionsKey 同款）
        .preference(key: HGFeedChromeKey.self,
                    value: feed != nil && i == session.index ? HGFeedChrome(id: ep.vid, size: size, view: AnyView(chromeLayer(ep)), bare: clean || (minimal && !pausedByUser)) : nil)
    }

    /// 用户自己点了暂停（加载中 / 出错 / 拖进度时不算）
    private var pausedByUser: Bool { session.userPaused && session.status == nil && session.failed == nil && !seeking }

    /// 防误触的按钮在不在：暂停时一直在；播放时单击后露几秒
    private var showsPlayKey: Bool {
        session.failed == nil && !seeking && (session.userPaused || (tapKey && session.status == nil))
    }

    /// 单击画面。防误触开着只管露出、收起按钮；暂停时按钮本来就在，点别处不动
    private func singleTap() {
        guard tapGuard else { session.togglePlay(); return }
        if !session.userPaused { withAnimation(.easeOut(duration: 0.15)) { tapKey.toggle() } }
    }

    private func toggleTapGuard() {
        tapKey = false
        tapGuard.toggle()
        flash(tapGuard ? "防误触：单击出按钮，点按钮才暂停" : "已关闭防误触")
    }

    @ViewBuilder private func chromeLayer(_ ep: HGEpisode) -> some View {
        // 沉浸式：什么都不画；单击暂停会退出沉浸、整套菜单回来
        if clean { EmptyView() } else if consoleShown { consoleTitle(ep) } else { chrome(ep) }
    }

    /// 首帧海报：铺满规则与画面层一致（DYVideoFit）
    private func posterView(_ img: UIImage, size: CGSize) -> some View {
        let fill = DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: img.size.width / max(img.size.height, 1),
                                           screenAspect: size.width / max(size.height, 1)) == .aspectFill
        HGTrace.once("poster \(ObjectIdentifier(img).hashValue % 10000) \(fill ? "FILL" : "FIT") img=\(Int(img.size.width))x\(Int(img.size.height)) page=\(Int(size.width))x\(Int(size.height))")
        let left = !fill && DYDuoMetrics.isDuoHardware && DYDuoMetrics.hingeClosedNow
            && size.height > size.width && img.size.width < img.size.height
        return Image(uiImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            .frame(width: size.width, height: size.height, alignment: left ? .leading : .center).clipped()
            .accessibilityIdentifier("hg.player.poster")
    }

    // MARK: 叠加层

    private var safeTop: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.top ?? 47
    }

    /// DouDuo 默认模式布局：左下信息、右侧玻璃按钮栏底部对齐，左右 12pt，底部给进度条留位；返回键是玻璃圆。
    private func chrome(_ ep: HGEpisode) -> some View {
        // 横屏（宽 > 高）：返回键并到右侧菜单栏最上面（跟首页右侧胶囊一个位置逻辑）
        let wide = isLandscapeWindow
        // 返回键放到右侧菜单栏最上面：推荐页、完整播放页，外屏 / 展开、横竖屏一律这样
        let backOnRail = true
        _ = wide
        // 极简：菜单栏不变；标题平时隐藏（暂停 / 按住返回键时显示），进度条画成返回键外圈
        let paused = pausedByUser
        let showInfo = !minimal || peek || paused
        // 矮屏（外屏横屏只有 ~466pt 高）：菜单栏整列放不下会顶出屏幕上沿 →
        // 先把栏底的 56 让出来（栏往下移），还不够再整列等比缩小，保证返回键到「更多」全在屏内
        let fit = railFit(backOnRail: backOnRail)
        // 往下推躲信号圈：只在 Duo 外屏竖屏（信号圈伸得深）；展开 / 横屏照 DouDuo 不推
        let push = outerPortrait ? max(0, (max(safeTop, 12) + statusClearance) - railTopY) : 0
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if !backOnRail { backButton }
                    Spacer()
                    if let notice = session.danmakuNotice, danmakuOn {
                        Text(notice).font(.caption2).foregroundStyle(DDMedia.onMediaSecondary).ddMediaLabelShadow()
                    }
                }
                .padding(.horizontal, DDMedia.chromeSidePadding).padding(.top, safeTop)
                Spacer()
            }
            // DouDuo TikTok 概念版：剧名 + 底部一排撑到胶囊左边（只给胶囊让位：胶囊外沿 + 8 缝），
            // 离底 max(安全区 − 12, 12)；没有底部进度条，进度画在胶囊玻璃边上
            VStack(alignment: .leading, spacing: DYTikTokBar.gapAboveBar) {
                if showInfo { info(ep).transition(.opacity).accessibilityIdentifier("hg.player.info") }
                tikTokBar
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomStackHeight = $0 }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, capsuleLeft ? HGNavPlacement.reserve(left: true) : DDMedia.chromeSidePadding)
            .padding(.trailing, capsuleLeft ? DDMedia.chromeSidePadding : HGNavPlacement.reserve(left: false))
            .padding(.leading, islandDodge.leading)
            .padding(.bottom, max(safeBottom - 12, 12))
            // 「更多」开着：点菜单以外任何地方都收起（这一下只收菜单，不传给视频）
            if navMoreOpen {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeIn(duration: 0.16)) { navMoreOpen = false } }
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onEnded { _ in
                        withAnimation(.easeIn(duration: 0.16)) { navMoreOpen = false }
                    })
                    .accessibilityIdentifier("hg.nav.more.dismiss")
            }
            // 胶囊：所有页面同一个固定位置
            navCapsule
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.15), value: showInfo)
    }

    /// 直板机横屏时灵动岛在哪一侧，就让那一侧的菜单栏 / 剧名往里收：离灵动岛外沿再空 8pt。
    /// 播放层整页忽略安全区，所以要自己躲；Duo（前摄是小圆、外屏不横放）和竖屏不动
    private var islandDodge: (leading: CGFloat, trailing: CGFloat) {
        guard !DYDuoMetrics.isDuoHardware, isLandscapeWindow,
              let win = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow,
              let island = HGCameraCutout.islandInWindow() else { return (0, 0) }
        let w = win.bounds.width
        // 菜单栏右沿 = 屏宽 − 12 + 栏自己的横向偏移（紧凑 −9；展开按系统右侧栏往右挪）
        let xoff = DYDuoMetrics.actionRailHorizontalOffset(
            isRegular: hSize == .regular, trailingInset: systemColumnInset,
            columnWidth: DDMedia.actionColumnWidth, outerPadding: DDMedia.chromeSidePadding,
            opticalLeadingInset: 6) - (hSize == .compact ? 9 : 0)
        let railRight = w - DDMedia.chromeSidePadding + xoff
        if island.midX > w / 2 {
            return (0, max(0, railRight - (island.minX - 8)))
        } else {
            return (max(0, island.maxX + 8 - DDMedia.chromeSidePadding), 0)
        }
    }

    /// 菜单栏顶边离屏幕上沿至少多少。Duo 外屏竖屏真机实测：窗口安全区顶读出来是 0，
    /// 右上信号 / 时间 / 电量胶囊实际占到 y≈120pt（截图 360px ÷ 3）→ 栏顶压到 168pt 以下，留 ~48pt 空隙；
    /// 内屏 / 普通 iPhone 信号在安全区里，安全区下再空 16 就够
    private var statusClearance: CGFloat {
        guard DYDuoMetrics.isDuoHardware,
              let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size,
              w.width < 600 else { return 16 }
        // 信号圈下缘 ≈159pt，栏顶 168 只空 9pt 太挤 → 栏顶压到 192（空 ~33pt）
        return w.width < w.height ? 180 : 16
    }

    /// 菜单栏整列的自然高度（DDActionRail 的数值：每格有字 50 / 无字 36，格距 9，胶囊上下 8，胶囊到「更多」12，「更多」50）
    private func railFit(backOnRail: Bool) -> (bottom: CGFloat, scale: CGFloat) {
        let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size ?? .zero
        // 下胶囊（几格 × 36 + 上下 4）+ 底部 TikTok 一排
        var natural = HGNavMetrics.height(items: navEntries.count + 1)
        natural += DYTikTokBar.rowHeight + DYTikTokBar.gapAboveBar
        _ = backOnRail
        // 栏下面固定要留的：进度条那 36 + 底部安全区；
        // 栏上面要躲开右上角的信号 / 时间圈：顶部安全区再加 16pt 间隙（外屏的信号圈比安全区还往下伸）
        let below = max(safeBottom, 18) + 36
        let above = max(safeTop, 12) + statusClearance
        let room = window.height - below - above
        // 栏底空白 36（外屏）。内屏：栏底离屏幕下沿的距离直接照抄外屏实际算出来的那个数，
        // 合上 / 展开菜单栏落在同一高度（以前内屏走自己的安全区 + 8，比外屏高一截）
        var gap: CGFloat = 0
        if hSize == .regular, false {
            // 可以是负数（内屏底部安全区比外屏大时往下压），最多压到进度条上方 12pt
            gap = max(-24, HGRailAnchor.outerBottom - below)
        }
        guard window.height > 0 else { return (gap, 1) }
        let result: (bottom: CGFloat, scale: CGFloat)
        if room >= natural + gap {
            result = (gap, 1)
        } else {
            let bottom = max(hSize == .regular ? -24 : 8, min(gap, room - natural))
            result = (bottom, min(1, max(0.6, (room - bottom) / natural)))
        }
        if hSize == .compact, window.width < 600 { HGRailAnchor.outerBottom = below + result.bottom }
        return result
    }

    /// 系统右侧栏宽（横屏时状态栏竖在右边）：全屏播放层读到的安全区为 0，只能读窗口（DouDuo systemColumnInset 同款）
    private var systemColumnInset: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.right ?? 0
    }

    /// 胶囊宽度（DDActionRail：外屏 50 / 展开 54）
    /// 内屏（regular）不再按内屏标签栏放大：统一用外屏的胶囊宽
    private var railCapsuleWidth: CGFloat { hSize == .regular ? HGTabBarMetrics.compactWidth : (tabCapsule?.width ?? DDMedia.railWidthCompact) }
    /// 首页系统标签栏胶囊（同一窗口尺寸下量到的）：右侧栏照它的宽度和中线
    private var tabCapsule: CGRect? {
        guard let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return nil }
        return HGTabBarMetrics.capsule(for: w)
    }

    private var outerPortrait: Bool {
        guard DYDuoMetrics.isDuoHardware,
              let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return false }
        return w.width < 600 && w.width < w.height
    }

    /// 横屏左侧弹幕：直板机让开灵动岛一侧的安全区；菜单靠左时让开菜单。
    /// Duo 外屏的摄像头圆环只占左上角，不用整列让开，气泡顶到圆环下面就淡出（sideDanmakuTop）
    private var sideDanmakuLeading: CGFloat {
        capsuleLeft && !clean ? sideDanmakuWidthLeading : sideDanmakuEdge
    }
    private var sideDanmakuEdge: CGFloat {
        DYDuoMetrics.isDuoHardware ? 16 : max(HGNavPlacement.windowInsets.left, 4) + 12
    }
    /// 折行宽度一直按让开菜单后的算：宽度一变气泡会全部清掉，菜单出来只能平移
    private var sideDanmakuWidthLeading: CGFloat {
        capsuleLeft ? max(sideDanmakuEdge, HGNavPlacement.reserve(left: true)) : sideDanmakuEdge
    }
    private var sideDanmakuTop: CGFloat {
        DYDuoMetrics.isDuoHardware && HGNavPlacement.windowInsets.left > 20 ? 84 : 0
    }
    /// 竖屏气泡弹幕：菜单在时左边跟剧名对齐、底边贴着剧名那一块的顶；
    /// 沉浸式菜单都藏了，贴着屏幕最底下出，留的这点边只为躲开屏幕圆角
    private var portraitDanmakuLeading: CGFloat { clean ? DDMedia.chromeSidePadding + 4 : portraitDanmakuWidthLeading }
    /// 折行宽度一直按菜单在时的算：宽度一变气泡会全部清掉
    private var portraitDanmakuWidthLeading: CGFloat {
        capsuleLeft ? HGNavPlacement.reserve(left: true) : DDMedia.chromeSidePadding
    }
    private var portraitDanmakuBottom: CGFloat {
        if clean { return max(safeBottom - 10, 14) }
        return max(safeBottom - 12, 12) + max(bottomStackHeight, DYTikTokBar.rowHeight) + 10
    }

    /// 底边让开左下角的剧名和那一排按钮；沉浸时都藏了，落到底
    private var sideDanmakuBottom: CGFloat {
        if clean { return 24 }
        let bar = max(safeBottom - 12, 12) + DYTikTokBar.rowHeight + DYTikTokBar.gapAboveBar
        return bar + (!minimal || peek || pausedByUser ? 100 : 0)
    }

    private var isLandscapeWindow: Bool {
        guard let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return false }
        return w.width > w.height
    }

    @ViewBuilder private var backButton: some View {
        if minimal { ringBackButton } else {
            Button { goBack() } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: railCapsuleWidth, height: railCapsuleWidth)
                    .contentShape(Circle())
                    .ddMediaGlassCircle()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.player.close")
        }
    }

    private func goBack() { if let feed { feed.back() } else { dismiss() } }

    /// 极简返回键：DouDuo 极简入口同款——外圈是视频进度（环 50pt、线宽 3.2、底轨 22%，12 点顺时针，拖进度变粗）；
    /// 单击返回，按住显示标题、松手消失
    private var ringBackButton: some View {
        // 外径跟下面胶囊同宽
        let d: CGFloat = railCapsuleWidth, lw: CGFloat = 3
        return ZStack {
            Image(systemName: "chevron.backward")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: d - lw * 2, height: d - lw * 2)
                .ddMediaGlassCircle()
            Circle().stroke(.white.opacity(0.22), lineWidth: lw).padding(lw / 2)
            HGProgressRing(session: session, seeking: seeking, seekPreview: seekPreview, lineWidth: lw)
        }
        .frame(width: d, height: d)
        .contentShape(Circle())
        .modifier(DDPressHold(threshold: 0.35, onPressChanged: { pressing in
            withAnimation(.easeOut(duration: pressing ? 0.1 : 0.15)) { peek = pressing }
        }, onTap: { goBack() }))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("返回")
        .accessibilityIdentifier("hg.player.close")
        .accessibilityAction { goBack() }
    }

    /// 第 5 集以后：评论按钮旁边弹一个小气泡，2.5 秒自动收
    private func showCommentTip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        commentTipTask?.cancel()
        withAnimation(.snappy) { commentTip = true }
        commentTipTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { commentTip = false }
        }
    }

    /// 评论按钮左侧的提示气泡（锚在菜单栏上，跟着栏走：视频上 / 操作台右栏都适用）
    private var commentTipBubble: some View {
        Text("第 \(HGCommentPolicy.publicEpisodes) 集以后的评论，目前不支持观看")
            .font(.caption.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .ddMediaGlassCapsule()
            .fixedSize()
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            .accessibilityIdentifier("hg.comments.lockedTip")
    }

    /// 桌面姿态：控制面板呼出时视频左上角显示剧名 + 第几集 · 时长，跟面板一起收
    @ViewBuilder private func consoleTitle(_ ep: HGEpisode) -> some View {
        if consoleControls {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.series.series_title).font(.headline).lineLimit(1)
                Text("第\(ep.number)集" + (session.duration > 0 ? " | \(Int((session.duration / 60).rounded(.up)))分钟" : ""))
                    .font(.caption).foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .ddMediaLabelShadow()
            .padding(.leading, 16).padding(.top, max(safeTop, 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier("hg.console.title")
        }
    }

    /// 评论占一侧时视频上只留返回键（DouDuo：评论打开 / 常驻时按钮栏直接隐藏）
    private var paneChrome: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.backward").font(.title2.weight(.medium)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).contentShape(Circle()).ddMediaGlassCircle()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.player.close")
                Spacer()
            }
            .padding(.horizontal, DDMedia.chromeSidePadding).padding(.top, safeTop)
            Spacer()
            if !consoleShown { progressBar.padding(.bottom, 12) }
        }
    }

    /// 底部安全区：用播放层自己量到的（DouDuo 同款，读整个窗口的在展开横屏会偏大、把菜单栏抬高）
    /// 外屏竖屏保持原来的：读窗口
    private var safeBottom: CGFloat {
        outerPortrait ? ((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom ?? 34) : layerInsets.bottom
    }

    /// 左下信息：剧名（加粗）+ 集数 / 播放量（次要色），DouDuo 信息区同款字号与阴影
    private func info(_ ep: HGEpisode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if danmakuEntryOn, session.series.source == .hongguo, session.external == nil {
                HGDanmakuEntryButton { openDanmakuComposer() }.padding(.bottom, 2)
            }
            Text(session.series.series_title).font(.subheadline.weight(.semibold)).lineLimit(1)
            HStack(spacing: 8) {
                Text(session.external != nil ? (session.episodes.count > 1 ? "\(session.episodeName) · 共 \(session.episodes.count) 集" : "我的片源") : feed == nil ? "第 \(ep.number) 集 · 共 \(session.episodes.count) 集" : "推荐 · 第 \(ep.number) 集")
                if let plays = session.stats?.plays { Text("\(DDMedia.count(plays))次播放") }
            }
            .font(.subheadline).foregroundStyle(DDMedia.onMediaSecondary)
            if let d = session.series.description, !d.isEmpty {
                Text(d).font(.subheadline).foregroundStyle(.white).lineLimit(2)
            }
        }
        .ddMediaLabelShadow()
    }

    /// DouDuo 同款右侧栏：玻璃胶囊（点赞 / 评论 / 收藏）+ 玻璃圆「更多」（铺满在更多里）
    // MARK: 下胶囊（DouDuo 概念模式）

    /// 胶囊 5 格跟首页同一根：首页 / 推荐 / 搜索 / 我的 / 更多
    private var navEntries: [HGNavEntry] {
        HGRootTab.navOrder.map { t in
            HGNavEntry(id: "tab.\(t)", title: t.navTitle, icon: t.navIcon, selected: feed != nil && t == .feed) {
                if feed != nil && t == .feed { return }
                HGRootRouter.shared.go(t)
                if feed == nil { dismiss() }
            }
        }
    }

    private var playerQuickEntries: [HGNavEntry] {
        var e: [HGNavEntry] = [
            HGNavEntry(id: "episodes", title: feed == nil ? "选集" : "看全集", icon: "list.number") { openAllEpisodes() },
            HGNavEntry(id: "immersive", title: "沉浸式",
                       icon: immersiveOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       selected: immersiveOn) { toggleImmersive() },
            HGNavEntry(id: "fill", title: fillWidth ? "完整画面" : "铺满全屏",
                       icon: fillWidth ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                       selected: fillWidth) { fillWidth.toggle(); userScale = 1; flash(fillWidth ? "铺满：开" : "完整画面") },
        ]
        e.append(HGNavEntry(id: "tv", title: cast.active ? "停止投屏" : "投到电视", icon: "tv", selected: cast.active) {
            if cast.active { closeMore(); stopCast() } else { castToTV() }
        })
        // 投屏要先下到本机，我的片源不走那条路
        if session.external != nil { e.removeAll { $0.id == "tv" || ($0.id == "episodes" && session.episodes.count < 2) } }
        return e
    }

    /// 点赞 / 评论 / 收藏在底部那排（触控板有自己的一排），这里不重复放
    private var navMoreItems: [HGNavMoreItem] {
        var m: [HGNavMoreItem] = playerQuickEntries.map { e in
            // 投到电视：要选电视时在气泡里接着选，关不关由动作自己决定
            HGNavMoreItem(id: "hg.more.\(e.id)", title: e.title, icon: e.icon, isOn: e.id == "episodes" ? nil : e.selected,
                          closes: e.id != "tv", action: e.action)
        }
        m += [
            HGNavMoreItem(id: "hg.more.quality", title: quality == .auto ? "清晰度" : quality.title, icon: "sparkles.tv", closes: false) { openMoreSub(.quality) },
            HGNavMoreItem(id: "hg.more.rate", title: session.rate == 1 ? "倍速" : String(format: "%g×", session.rate),
                          icon: "gauge.with.dots.needle.33percent", isOn: session.rate != 1, closes: false) { openMoreSub(.rate) },
            HGNavMoreItem(id: "hg.more.danmaku", title: danmakuOn ? "弹幕" : "弹幕关",
                          icon: danmakuOn ? "captions.bubble.fill" : "captions.bubble", isOn: danmakuOn, closes: false) { openMoreSub(.danmaku) },
            // 只管剧名上面那个「弹」显不显示，跟设置 → 弹幕里是同一个开关
            HGNavMoreItem(id: "hg.more.danmakuEntry", title: "弹幕按钮", icon: danmakuEntryOn ? "text.bubble.fill" : "text.bubble", isOn: danmakuEntryOn) {
                danmakuEntryOn.toggle()
                flash(danmakuEntryOn ? "弹幕按钮：开" : "弹幕按钮：关")
            },
            HGNavMoreItem(id: "hg.more.sleep", title: sleepTimer.title, icon: "timer", isOn: sleepTimer.active, closes: false) { openMoreSub(.sleep) },
            HGNavMoreItem(id: "hg.more.minimal", title: minimal ? "退出极简" : "极简模式", icon: "rectangle", isOn: minimal) {
                withAnimation(.easeOut(duration: 0.2)) { minimal.toggle() }
                flash(minimal ? "极简模式：暂停时显示详情" : "已退出极简")
            },
            HGNavMoreItem(id: "hg.more.tapGuard", title: "防误触", icon: "hand.raised.slash", isOn: tapGuard) { toggleTapGuard() },
        ]
        if session.external != nil || session.series.source != .hongguo { m.removeAll { $0.id == "hg.more.danmakuEntry" } }
        if session.external != nil {
            m.removeAll { $0.id == "hg.more.quality" || $0.id == "hg.more.danmaku" }
            if let g = session.subtitles, !g.options.isEmpty {
                m.append(HGNavMoreItem(id: "hg.more.subtitle", title: "字幕", icon: "captions.bubble", isOn: session.subtitle != nil, closes: false) { openMoreSub(.subtitle) })
            }
            if let g = session.audios, g.options.count > 1 {
                m.append(HGNavMoreItem(id: "hg.more.audio", title: "音轨", icon: "waveform", closes: false) { openMoreSub(.audio) })
            }
        }
        if HGPadClock.supported {
            m.append(HGNavMoreItem(id: "hg.more.clock", title: "时间进度", icon: "clock", isOn: padClock) {
                padClock.toggle()
                flash(padClock ? "沉浸式时右上角显示时间和进度" : "已关闭时间和进度")
            })
        }
        if session.pip.supported {
            m.append(HGNavMoreItem(id: "hg.more.pip", title: "画中画", icon: "pip.enter") { session.pip.start() })
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let wide = isLandscapeWindow
            m.append(HGNavMoreItem(id: "hg.more.rotate", title: wide ? "竖屏" : "横屏", icon: "rotate.right") { setOrientation(landscape: !wide) })
        }
        m.append(HGNavMoreItem(id: "hg.more.side", title: capsuleLeft ? "菜单靠右" : "菜单靠左",
                               icon: capsuleLeft ? "sidebar.right" : "sidebar.left") {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { capsuleLeft.toggle() }
        })
        return m
    }

    private var navCapsule: some View {
        HGNavCapsule(entries: navEntries, moreItems: navMoreItems, moreOpen: $navMoreOpen,
                     title: session.title, sub: navSub, onLeft: capsuleLeft,
                     progress: { [session] in session.duration > 0 ? session.position / session.duration : 0 },
                     seeking: seeking)
            .overlay(alignment: .topLeading) {
                if commentTip {
                    commentTipBubble
                        .frame(width: 0, height: 34, alignment: .trailing)
                        .offset(x: -10, y: -40)
                }
            }
            .modifier(HGNavPlaced(onLeft: capsuleLeft))
    }

    /// 底部 TikTok 一排：点赞 / 评论 / 收藏 / 选集
    private var tikTokBar: some View {
        let fav = library.isFavorite(session.series.id)
        let liked = library.isLiked(session.episode.vid)
        let stat = session.episodeStat
        let locked = session.episode.number > HGCommentPolicy.publicEpisodes
        return HStack(spacing: 0) {
            if session.series.source == .hongguo {
                DYTikTokBarButton(icon: "heart.fill",
                                  text: HGRailMemo.text("likes", stat?.likes.map { DDMedia.count($0 + (liked ? 1 : 0)) }) ?? "点赞",
                                  tint: liked ? DDMedia.danger : .white, id: "hg.rail.likes", name: "点赞") { toggleLike() }
                DYTikTokBarButton(icon: "ellipsis.bubble.fill",
                                  text: HGRailMemo.text("comments", stat?.comments.map(DDMedia.count)) ?? "评论",
                                  tint: locked ? .white.opacity(0.45) : .white, id: "hg.rail.comments", name: "评论") {
                    if locked { showCommentTip() } else { showComments = true }
                }
            }
            if session.external == nil { DYTikTokBarButton(icon: "star.fill",
                              text: HGRailMemo.text("favorite", session.stats?.follows.map { DDMedia.count($0 + (fav ? 1 : 0)) }) ?? "收藏",
                              tint: fav ? DDMedia.warning : .white, id: "hg.rail.favorite", name: "收藏") { library.toggleFavorite(session.series) } }
            if session.external == nil || session.episodes.count > 1 { DYTikTokBarButton(icon: "square.stack.fill", text: "第\(session.episode.number)集",
                              tint: .white, id: "hg.rail.episodes", name: "选集") { openAllEpisodes() } }
        }
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.rail")
        .accessibilityValue(fav ? "已收藏" : "未收藏")
    }

    private func runTwoFinger(_ raw: String) {
        switch HGTwoFingerChoice(rawValue: raw) ?? .none {
        case .more:
            // 沉浸着先把菜单放出来，再弹「更多」
            if clean { cleanTask?.cancel(); cleanTask = nil; withAnimation(.easeOut(duration: 0.2)) { clean = false } }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { navMoreOpen.toggle() }
        case .immersive: navMoreOpen = false; toggleConsoleImmersive()
        case .episodes: openAllEpisodes()
        case .none: break
        }
    }

    // MARK: 「更多」气泡里的二级页

    private enum MoreSub { case quality, rate, danmaku, sleep, tv, subtitle, audio }
    private var sleepTimer: HGSleepTimer { .shared }

    private func openMoreSub(_ sub: MoreSub) {
        withAnimation(.easeOut(duration: 0.2)) { moreSub = sub }
        if !navMoreOpen { withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { navMoreOpen = true } }
    }

    private var navSub: HGNavSub? {
        guard let moreSub else { return nil }
        let back = { self.moreSub = nil }
        switch moreSub {
        case .quality: return HGNavSub(title: "清晰度", note: qualityNote, content: AnyView(qualityOptions), back: back)
        case .rate: return HGNavSub(title: "倍速", content: AnyView(rateOptions), back: back)
        case .sleep: return HGNavSub(title: "定时关闭", content: AnyView(sleepOptions), back: back)
        case .subtitle: return HGNavSub(title: "字幕", content: AnyView(subtitleOptions), back: back)
        case .audio: return HGNavSub(title: "音轨", content: AnyView(audioOptions), back: back)
        case .danmaku: return HGNavSub(title: "弹幕", content: AnyView(danmakuOptions), back: back)
        case .tv:
            return HGNavSub(title: "投到电视", content: AnyView(HGCastMenu(
                onPaired: { tv in closeMore(); cast(to: tv) },
                onPick: { t in closeMore(); startCast(t) },
                onManual: { closeMore(); castPickerShown = true })), back: back)
        }
    }

    private func closeMore() { withAnimation(.easeIn(duration: 0.16)) { navMoreOpen = false } }

    private var qualityOptions: some View {
        pills(HGQuality.allCases.count) {
            ForEach(HGQuality.allCases) { q in
                sheetPill(q.title, on: quality == q, id: "hg.more.quality.\(q.title)") {
                    session.setQuality(q)   // 先换（它要比较新旧设置），界面的 @AppStorage 跟着同一个键刷新
                    if q != .auto, let w = HGQuality.pick(tiers: session.availableTiers, pref: q), w != q.rawValue {
                        flash("本集没有 \(q.title)，用 \(w)P")
                    }
                }
            }
        }
    }

    private var rateOptions: some View {
        pills(Self.rates.count) {
            ForEach(Self.rates, id: \.self) { r in
                sheetPill(String(format: "%g×", r), on: r == session.rate, id: "hg.more.rate.\(r)") { session.setRate(r) }
            }
        }
    }

    private var subtitleOptions: some View {
        let list = session.subtitles?.options ?? []
        return pills(2) {
            sheetPill("关", on: session.subtitle == nil, id: "hg.more.subtitle.off") { session.pickSubtitle(nil) }
            ForEach(list, id: \.self) { o in
                sheetPill(o.displayName, on: o == session.subtitle, id: "hg.more.subtitle.on") { session.pickSubtitle(o) }
            }
        }
    }

    private var audioOptions: some View {
        pills(2) {
            ForEach(session.audios?.options ?? [], id: \.self) { o in
                sheetPill(o.displayName, on: o == session.audio, id: "hg.more.audio.pick") { session.pickAudio(o) }
            }
        }
    }

    private var sleepOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sheetPill("不定时", on: !sleepTimer.active, id: "hg.more.sleep.off") { sleepTimer.set(.off) }
            optionRow("多久以后", HGSleepTimer.minuteOptions.count) {
                ForEach(HGSleepTimer.minuteOptions, id: \.self) { m in
                    sheetPill("\(m) 分", on: sleepTimer.mode == .minutes(m), id: "hg.more.sleep.m\(m)") { sleepTimer.set(.minutes(m)) }
                }
            }
            optionRow("看完", HGSleepTimer.episodeOptions.count) {
                ForEach(HGSleepTimer.episodeOptions, id: \.self) { n in
                    sheetPill(HGSleepTimer.episodeTitle(n), on: sleepTimer.mode == .episodes(n), id: "hg.more.sleep.e\(n)") { sleepTimer.set(.episodes(n)) }
                }
            }
        }
    }

    private var danmakuOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $danmakuOn) { sheetGroup("显示弹幕") }
                .tint(.green)
                .accessibilityIdentifier("hg.more.danmaku.toggle")
            Group {
                optionRow("密度", DYDanmakuPolicy.Density.allCases.count) {
                    ForEach(DYDanmakuPolicy.Density.allCases) { d in
                        sheetPill(d.title, on: danmakuDensity == d.rawValue, id: "hg.danmaku.density.\(d.rawValue)") { danmakuDensity = d.rawValue }
                    }
                }
                optionRow("不透明度", DYDanmakuStyle.opacities.count) {
                    ForEach(DYDanmakuStyle.opacities, id: \.value) { o in
                        sheetPill(o.title, on: abs(danmakuOpacity - o.value) < 0.01, id: "hg.danmaku.opacity.\(Int(o.value * 100))") { danmakuOpacity = o.value }
                    }
                }
                optionRow("字号", DYDanmakuStyle.fontSizes.count) {
                    ForEach(DYDanmakuStyle.fontSizes, id: \.size) { f in
                        sheetPill(f.title, on: abs(danmakuFont - f.size) < 0.1, id: "hg.danmaku.font.\(Int(f.size))") { danmakuFont = f.size }
                    }
                }
                optionRow("显示位置", DYDanmakuPolicy.Style.allCases.count) {
                    ForEach(DYDanmakuPolicy.Style.allCases) { st in
                        sheetPill(st.title, on: danmakuStyle == st, id: "hg.danmaku.style.\(st.rawValue)") { danmakuStyleRaw = st.rawValue }
                    }
                }
                optionRow("显示行数", danmakuStyle.lineOptions.count) {
                    ForEach(danmakuStyle.lineOptions, id: \.value) { o in
                        sheetPill(o.title, on: danmakuLines == o.value, id: "hg.danmaku.lines.\(o.value)") { setDanmakuLines(o.value) }
                    }
                }
            }
            .disabled(!danmakuOn).opacity(danmakuOn ? 1 : 0.45)
        }
    }

    /// 气泡窄：4 档以内排一行，再多每行 3 个
    private func pills<C: View>(_ count: Int, @ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count <= 4 ? max(1, count) : 3), spacing: 6) { content() }
    }

    private func sheetGroup(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(HGTheme.textSecondary)
    }

    /// 标题在上、选项在下
    private func optionRow<C: View>(_ title: String, _ count: Int, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(HGTheme.textSecondary)
            pills(count, content)
        }
    }

    private func sheetPill(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(on ? .semibold : .regular).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 34)
                .hgGlassTile(on: on, radius: HGTheme.radiusSmall, solidWhenOn: true)
                .foregroundStyle(on ? HGTheme.tileOnText : HGTheme.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityValue(on ? "on" : "off")
    }

    /// 进度条单独成视图：播放进度每 0.25 秒一变，只刷这根条，不连带整套菜单栏（玻璃栏重算 = 卡）
    private var progressBar: some View {
        HGProgressBar(session: session, seeking: $seeking, seekPreview: $seekPreview)
    }

    private var seekOverlay: some View {
        VStack(spacing: 8) {
            let vertical = session.videoAspect < 1
            // 分片流取不出预览图：只显示时间，不留一个一直转圈的空框
            if session.external == nil || session.seekPreviewImage != nil { Group {
                if let img = session.seekPreviewImage {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.black.opacity(0.4).overlay(ProgressView().tint(.white))
                }
            }
            .frame(width: vertical ? 124 : 196, height: vertical ? 220 : 110)
            .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
            .accessibilityIdentifier("hg.player.seekPreview") }
            HStack(spacing: 8) {
                Text(fmt(seekPreview)).font(.subheadline.weight(.bold).monospacedDigit())
                Text("/ " + fmt(session.duration)).font(.caption.monospacedDigit()).opacity(0.6)
                let delta = seekPreview - session.position
                Text((delta >= 0 ? "+" : "") + String(format: "%.0fs", delta)).font(.caption.weight(.semibold))
                    .foregroundStyle(delta >= 0 ? HGTheme.textPrimary : HGTheme.textSecondary)
            }
        }
        .padding(10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }

    /// 长按 2× / 锁定提示：屏幕最上方居中
    private var boostBadge: some View {
        Text(session.lockedBoost ? "2× 已锁定 · 上滑解锁" : "2× 快进中 · 下滑锁定")
            .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule()).foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 12)   // 沉浸式与普通状态同一位置：最上方
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier("hg.player.boostBadge")
    }

    @ViewBuilder private var statusOverlay: some View {
        if let status = session.status {
            VStack(spacing: 10) { ProgressView().tint(.white); Text(status).font(.footnote).foregroundStyle(.white.opacity(0.8)) }
                .allowsHitTesting(false)
        }
        if let failed = session.failed {
            VStack(spacing: 12) {
                Text(failed).font(.footnote).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
                HStack {
                    Button("重试") { session.retry() }.buttonStyle(.borderedProminent).tint(HGTheme.accent)
                    if session.hasNext { Button("下一集") { session.next() }.buttonStyle(.bordered).tint(.white) }
                }
            }
            .padding(32)
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast).font(.footnote.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(toastSolid ? Color(white: 0.1).opacity(0.95) : .black.opacity(0.65), in: Capsule()).foregroundStyle(.white)
                .accessibilityIdentifier("hg.player.toast")
                .padding(.top, safeTop + 50).transition(.opacity)
        }
    }

    // MARK: 动作

    /// 点赞只记在本机（红果账号登录也是只读，没法替你在官方点赞）；数字显示官方点赞数 + 自己这一下。
    private func toggleLike() { library.toggleLike(session.episode.vid, series: session.series) }

    private func doubleTapLike() {
        if session.external != nil { return }   // 我的片源没有点赞
        if !library.isLiked(session.episode.vid) { library.toggleLike(session.episode.vid, series: session.series) }
        likeBurst()
    }

    /// 画面中间冒一个心
    private func likeBurst() {
        withAnimation(.spring(duration: 0.25)) { heartBurst = true }
        Task { try? await Task.sleep(for: .milliseconds(650)); withAnimation(.easeOut(duration: 0.2)) { heartBurst = false } }
    }

    /// 手机 → 电视：电视从这一集这一秒接着播，手机暂停
    private func castToTV() {
        let tvs = DTVFinder.connected()
        // 一台果多 TV 都没绑过：普通投屏（AirPlay / DLNA 推网址，电视自己来拉）
        if tvs.count == 1 { closeMore(); cast(to: tvs[0]); return }
        // 半折的操作台没有气泡，照旧弹选择
        guard consoleShown else { openMoreSub(.tv); return }
        if tvs.isEmpty { castPickerShown = true } else { castPick = true }
    }

    private func startCast(_ t: HGCastTarget) {
        let ep = session.episode, t0 = session.position
        let title = "\(session.series.series_title) 第 \(ep.number) 集"
        // 投出去的这集手机先停（不跟电视双声道）；手机可以接着划别的视频，各放各的
        if session.isPlaying { session.togglePlay() }
        Task {
            do {
                try await cast.cast(vid: ep.vid, title: title, from: t0, to: t)
                flash(feed != nil ? "电视在放了，手机可以接着刷" : "电视在放了")
            }
            catch {
                HGTrace.log("cast 失败 \(error.localizedDescription)")
                cast.note = nil; flash("投屏失败：\(error.localizedDescription)")
            }
        }
    }

    /// 发弹幕要登录红果账号；没登录先说清去哪登
    private func openDanmakuComposer() {
        guard session.series.source == .hongguo, session.external == nil else { flash("这个来源不支持发弹幕"); return }
        if library.accountID != nil { danmakuComposer = true; return }
        Task {
            if (try? await HGAPI.accountStatus())?.signedIn == true { danmakuComposer = true }
            else { flash("登录红果账号后才能发弹幕（我的 → 登录）", seconds: 3, solid: true) }
        }
    }

    /// 发到这一集现在放到的位置；发出去后自己屏上马上出一次。别人看不看得到由红果定，照它回的状态如实说
    private func sendDanmaku() {
        let text = danmakuDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 100 else { flash("弹幕最多 100 字", seconds: 2.5, solid: true); return }
        let s = session, sid = s.series.series_id, vid = s.episode.vid, at = s.position
        Task {
            do {
                let r = try await HGAPI.postDanmaku(series: sid, vid: vid, text: text, offsetMs: Int(at * 1000))
                danmakuDraft = ""
                HGDanmakuMenuModel.showMine(text, id: r.commentId, vid: vid, in: s)
                HGTrace.log("发弹幕 已提交 状态=\(r.status.map { String($0) } ?? "-")")
                switch r.status {
                case 1: flash("弹幕已发出")
                // 刚发出时红果回 2 是初始状态，过后会转成公开，不能当成「别人看不到」
                case 2: flash("弹幕已发出，红果处理后别人就能看到", seconds: 3)
                default: flash("弹幕已提交", seconds: 2)
                }
            } catch {
                HGTrace.log("发弹幕失败: \(error.localizedDescription)")
                flash(error.localizedDescription, seconds: 3, solid: true)
            }
        }
    }

    /// 停止投屏：手机正停在电视放的那集 → 从电视的进度接着放；已经划到别的视频 → 只关电视，不动手机
    private func stopCast() {
        Task {
            let same = cast.vid == session.episode.vid
            let pos = same ? await cast.position() : nil
            await cast.stop()
            HGTrace.log("cast 收回 同一集=\(same) 电视进度=\(pos.map { String(Int($0)) } ?? "-")")
            guard same else { flash("已停止投屏"); return }
            if let pos, pos > 1 { session.seek(to: pos) }
            if !session.isPlaying { session.togglePlay() }
            flash("已收回手机")
        }
    }

    private func cast(to tv: DTVPaired) {
        let s = session.series, i = session.index, t = session.position
        if session.isPlaying { session.togglePlay() }
        flash("正在投到 \(tv.name)…")
        Task { flash(await DTVHandoff.send(series: s, index: i, seconds: t, to: tv)) }
    }

    /// 久看提醒：不暂停，只在顶上提示一下。小窗里、后台里没地方显示，等回到播放页再出
    private func showCareIfDue() {
        let care = HGWatchCare.shared
        guard care.firedCount != careSeen, scenePhase == .active, !session.pip.active else { return }
        careSeen = care.firedCount
        flash(care.message, seconds: 5, solid: true)
    }

    private func flash(_ s: String, seconds: Double = 1.4, solid: Bool = false) {
        toastSolid = solid
        withAnimation { toast = s }
        Task { try? await Task.sleep(for: .seconds(seconds)); withAnimation { if toast == s { toast = nil } } }
    }

    /// 同一系列里排在当前季之后的各季（含还没有分集的）：放到最后一集时提前查好，播完直接用
    @State private var laterSeasons: (sid: String, list: [HGSeason])?
    @State private var laterSeasonsTask: Task<[HGSeason]?, Never>?

    /// 查当前季之后的各季；不是多季剧返回空数组，查不到返回 nil。
    /// 可播的下一季用原生核心查（跟电视版同一套）；原生核心的列表不含还没有分集的季，
    /// 没有可播的下一季时再用 JS 查「待上线」的季（JS 详情接口偶尔连续失败，隔几秒多试几次）
    private static func fetchLaterSeasons(_ sid: String, tries: Int) async -> [HGSeason]? {
        var native: [HGSeason]?
        do {
            // 原生调用不响应取消，不能用任务组（任务组要等所有子任务结束）：两个独立任务谁先到用谁，最多等 8 秒
            let list: [HGSeason] = try await withCheckedThrowingContinuation { cont in
                let once = HGOnce()
                Task { do { let l = try await LVCore.shared.seasons(sid); if once.take() { cont.resume(returning: l) } }
                       catch { if once.take() { cont.resume(throwing: error) } } }
                Task { try? await Task.sleep(for: .seconds(8)); if once.take() { cont.resume(throwing: HGError.message("超时")) } }
            }
            if let now = list.first(where: { $0.series_id == sid })?.season {
                native = list.filter { $0.season > now && $0.series_id != sid }.sorted { $0.season < $1.season }
            } else if list.isEmpty { native = [] }
        } catch { HGTrace.log("player 下一季：原生核心失败 \(error.localizedDescription)") }
        if let native, native.contains(where: { ($0.episode_count ?? 0) > 0 }) { return native }
        for n in 0..<tries {
            if Task.isCancelled { break }
            if n > 0 { try? await Task.sleep(for: .seconds(3)) }
            guard let info = try? await HGAPI.seriesInfo(sid) else { continue }
            guard let album = info.album else { return native ?? [] }
            guard let list = try? await HGAPI.seasons(sid, album: album).results else { continue }
            let now = list.first { $0.series_id == sid }?.season ?? info.season ?? 0
            guard list.count > 1, now > 0 else { return native ?? [] }
            return list.filter { $0.season > now && $0.series_id != sid }.sorted { $0.season < $1.season }
        }
        HGTrace.log("player 下一季：JS 查季失败")
        return native
    }

    /// 放到本季最后一集：后台先把后面的季查好
    private func prefetchLaterSeasons() {
        let sid = session.series.series_id
        guard feed == nil, session.series.source == .hongguo, !session.hasNext,
              laterSeasons?.sid != sid, laterSeasonsTask == nil else { return }
        laterSeasonsTask = Task {
            let list = await Self.fetchLaterSeasons(sid, tries: 6)
            if let list, session.series.series_id == sid { laterSeasons = (sid, list) }
            laterSeasonsTask = nil
            return list
        }
    }

    /// 本季最后一集放完：同一系列里有已上线的下一季就接着放它的第 1 集；
    /// 下一季已公布但还没有分集，就提示待上线
    private func continueNextSeason() {
        let old = session
        guard feed == nil, old.series.source == .hongguo else { return }
        let sid = old.series.series_id
        HGTrace.log("player 本季播完，查下一季 \(sid)")
        Task {
            var later: [HGSeason]?
            if let c = laterSeasons, c.sid == sid { later = c.list }
            else if let t = laterSeasonsTask { later = await t.value }
            if later == nil { later = await Self.fetchLaterSeasons(sid, tries: 4) }
            guard let later else { HGTrace.log("player 下一季：查不到系列信息"); return }
            guard session === old, !old.stopped, !old.isPlaying else { return }
            if let next = later.first(where: { ($0.episode_count ?? 0) > 0 }) {
                flash("本季已播完 · 正在加载第 \(next.season) 季", seconds: 3)
                var d: HGDetail?
                for n in 0..<3 where d == nil {
                    if n > 0 { try? await Task.sleep(for: .seconds(2)) }
                    if let x = try? await HGAPI.detail(next.series_id), !x.episodes.isEmpty { d = x }
                }
                guard let d else { flash("本季已播完 · 第 \(next.season) 季加载失败", seconds: 4); return }
                guard session === old, !old.stopped, !old.isPlaying else { return }
                HGTrace.log("player 本季播完，接第 \(next.season) 季 \(next.series_id)")
                let s = HGSeries(series_id: d.series_id, series_title: d.series_title, cover: d.cover ?? next.cover,
                                 episode_count: d.episodes.count, description: d.description)
                old.stop()
                let fresh = HGPlaybackSession.session(for: HGPlayerRequest(series: s, episodes: d.episodes, index: 0, startAt: 0))
                fresh.onSeriesEnd = { continueNextSeason() }
                session = fresh
                page = 0
                fresh.start()
            } else if let soon = later.first {
                HGTrace.log("player 本季播完，第 \(soon.season) 季待上线")
                flash("本季已播完 · 第 \(soon.season) 季待上线", seconds: 4)
            }
        }
    }

    private func setOrientation(landscape on: Bool) {
        landscape = on
        // 所有机型都把方向锁进允许集合：否则切出 App / 下拉通知再回来，系统按握持姿态把界面转回竖屏
        HGOrientation.manualMask = on ? .landscape : nil
        HGOrientation.allowLandscape = on
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        // 先刷新允许的方向再请求转屏：否则系统还拿旧的「只许横屏」去比对，转回竖屏的请求被直接拒掉
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { err in
            HGTrace.log("rotate \(on ? "横屏" : "竖屏") 被拒：\(err.localizedDescription)")
        }
    }


    private func rateText(_ r: Float) -> String { String(format: "%g×", r) }
    private func fmt(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// AVPlayerLayer + DouDuo 同款铺满规则（只在视频与屏幕同向时铺满）+ 画中画挂载。
struct HGVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let fillWidth: Bool
    let pip: DYPictureInPicture
    /// 这一页的尺寸：铺满 / 完整画面按它判断，不按画面层的临时 bounds（换页挪 view 时会有一瞬是错的尺寸）
    var container: CGSize = .zero
    /// 当前集那一页才接画中画（预备页的画面层不接）
    var isCurrent = true
    var onReadyForDisplay: ((Bool) -> Void)? = nil
    var onShift: ((CGFloat) -> Void)? = nil
    /// 同一个 AVPlayer 复用同一块画面层：推荐页预热的下一部转正时，页面从「预热画面」换成完整播放页，
    /// 新建 AVPlayerLayer 会让解码管线重建（真机：起播 1.5 秒、播 1 秒跳回开头）。挪同一个 view 过去就不重建
    private static let views = NSMapTable<AVPlayer, HGPlayerLayerView>.weakToWeakObjects()

    func makeUIView(context: Context) -> HGVideoHostView {
        let h = HGVideoHostView()
        h.backgroundColor = .clear
        updateUIView(h, context: context)
        return h
    }

    func updateUIView(_ h: HGVideoHostView, context: Context) {
        if h.player !== player || h.surface == nil {
            h.player = player
            h.show(Self.surface(for: player, pip: pip))
        } else if let s = h.surface, s.superview == nil {
            h.show(s)
        }
        // 画面层已经被别的页接走：这一页不再改它
        guard let v = h.surface, v.superview === h else { return }
        v.container = container
        v.fillWidth = fillWidth
        v.onReadyForDisplay = onReadyForDisplay
        v.onShift = onShift
        if isCurrent { v.pip = pip; pip.prepareManual(layer: v.playerLayer) }   // 不建控制器：退出 App 不会自动画中画
        v.applyGravity()
    }

    static func dismantleUIView(_ h: HGVideoHostView, coordinator: ()) { h.show(nil) }

    private static func surface(for player: AVPlayer, pip: DYPictureInPicture) -> HGPlayerLayerView {
        if let v = views.object(forKey: player) { return v }
        let v = HGPlayerLayerView()
        views.setObject(v, forKey: player)
        v.pip = pip
        v.bind(player)
        return v
    }
}

/// 每一页自己的容器，只负责摆放画面层。画面层和播放器一一对应、绑定后不再换播放器：
/// 换集时两页可能在同一帧里交接播放器，共用一块画面层会互相改绑，画面反复消失
final class HGVideoHostView: UIView {
    weak var player: AVPlayer?
    private(set) var surface: HGPlayerLayerView?

    func show(_ next: HGPlayerLayerView?) {
        let old = surface
        surface = next
        if let next, next.superview !== self {
            next.frame = bounds
            addSubview(next)   // 直接挪过来，不先摘下，解码管线不重建
        }
        guard let old, old !== next else { return }
        // 多留一轮：同一帧里另一页可能正要接走这块画面层，提前释放会重建解码管线
        DispatchQueue.main.async { [weak self] in
            if let self, old.superview === self, self.surface !== old { old.removeFromSuperview() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let surface, surface.superview === self, surface.frame != bounds { surface.frame = bounds }
    }
}

final class HGPlayerLayerView: UIView {
    var fillWidth = true
    /// Duo 外屏竖屏没铺满：画面要往左挪多少（SwiftUI 那层 offset，UIView.transform 会被 SwiftUI 布局冲掉）
    var onShift: ((CGFloat) -> Void)?
    private var shift: CGFloat = 0
    var container: CGSize = .zero
    weak var pip: DYPictureInPicture?
    var onReadyForDisplay: ((Bool) -> Void)? { didSet { onReadyForDisplay?(playerLayer.isReadyForDisplay && resolved) } }
    private var readyObs: NSKeyValueObservation?
    private var sizeObs: NSKeyValueObservation?
    private var detached: AVPlayer?
    private var bgObs: [NSObjectProtocol] = []
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: CGRect) {
        super.init(frame: frame)
        // 透明：画面没铺满时露出下面的环境光（DouDuo 同款）；环境光关了下面是纯黑
        backgroundColor = .clear
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspect
        readyObs = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyGravity(); self?.reportReady() }
        }
        sizeObs = playerLayer.observe(\.videoRect, options: [.new]) { [weak self] _, _ in DispatchQueue.main.async { self?.applyGravity() } }
        let nc = NotificationCenter.default
        bgObs = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard HGBackgroundPlayback.enabled, let self, self.pip?.active != true, let p = self.playerLayer.player else { return }
                    p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                    self.detached = p; self.playerLayer.player = nil
                }
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let p = self.detached { self.playerLayer.player = p; self.detached = nil; self.watchItem() }
                    self.rearmSurface()
                }
            },
        ]
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { bgObs.forEach(NotificationCenter.default.removeObserver) }
    override func layoutSubviews() { super.layoutSubviews(); applyGravity() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 铰链状态是异步报上来的：开合之后重新判一次要不要靠左
        if window != nil, hingeObs == nil {
            hingeObs = NotificationCenter.default.addObserver(forName: .dyHingeChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyGravity() }
            }
        }
    }
    private var hingeObs: NSObjectProtocol?

    /// 已经按画面尺寸定好铺满方式的 item。没定好之前画面层不露（DouDuo：surface 首帧前隐藏，看不到中间态）：
    /// 真机日志——下一集刚备好就滑过去，画面层先按默认「完整画面」出了一帧，80ms 后尺寸到了才改成铺满 = 闪一下
    private weak var resolvedItem: AVPlayerItem?
    private var itemObs: NSKeyValueObservation?
    private var presObs: NSKeyValueObservation?
    private var reported: Bool?
    /// 回前台重挂画面层后，当前位置那一帧还没解出来：先别撤首帧海报
    private var arming = false

    /// 绑定播放器（只在新建时调一次）。后台听书时新建的先不挂画面，回前台再挂，免得系统把声音停掉
    func bind(_ p: AVPlayer) {
        if UIApplication.shared.applicationState == .background, HGBackgroundPlayback.enabled, pip?.active != true {
            p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            detached = p
        } else {
            playerLayer.player = p
            watchItem()
        }
    }

    /// 画面层换了播放器 / 播放器换了 item：重新盯 presentationSize
    func watchItem() {
        itemObs = playerLayer.player?.observe(\.currentItem, options: [.initial, .new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.presObs = p.currentItem?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.applyGravity(); self?.reportReady() }
                }
                self.applyGravity(); self.reportReady()
            }
        }
    }

    private var resolved: Bool {
        guard let item = playerLayer.player?.currentItem else { return false }
        return resolvedItem === item
    }

    /// 回前台画面层可能已经不出帧：后台时渲染面被系统摘掉，暂停回来一直停着黑帧（isReadyForDisplay 还是 true），
    /// 或者在放却一直是 false。重新挂一次播放器让渲染面重建，再按当前位置重解一帧；
    /// 那一帧真解出来之前（arming）首帧海报一直盖着，不会露出黑底。
    private func rearmSurface() {
        guard let p = playerLayer.player, pip?.active != true, pip?.starting != true else { return }
        if p.timeControlStatus == .paused { rearmNow(p); return }
        guard !playerLayer.isReadyForDisplay else { return }   // 正在放且画面正常：不动它，免得重建解码管线
        // 在放但画面层没出帧：给它半秒自己恢复（听书模式回前台刚挂回画面层时会有一瞬），还不出来再重挂
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.playerLayer.player === p, !self.playerLayer.isReadyForDisplay else { return }
            self.rearmNow(p)
        }
    }

    /// 画面层重挂一次：渲染面跟着重建，再按当前位置零容差重解一帧
    private func rearmNow(_ p: AVPlayer) {
        let paused = p.timeControlStatus == .paused
        let now = p.currentTime()
        reported = false
        arming = true
        onReadyForDisplay?(false)
        playerLayer.player = nil
        playerLayer.player = p
        watchItem()
        applyGravity()
        HGTrace.log("layer 回前台重挂 paused=\(paused) at=\(String(format: "%.1f", now.isValid ? now.seconds : -1))")
        if now.isValid, now.seconds.isFinite {
            p.seek(to: now, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.arming = false
                    self.applyGravity()
                    self.reportReady()
                }
            }
        } else {
            arming = false
        }
        // 兜底：解帧回调万一来不了，也别把首帧海报永远盖在画面上
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.arming else { return }
            self.arming = false
            self.applyGravity()
            self.reportReady()
        }
    }

    /// 只有「画面层有帧 + 铺满方式已按本集尺寸定好」才算出帧（撤海报）
    func reportReady() {
        let r = playerLayer.isReadyForDisplay && resolved
        if r, arming { return }   // 重挂后先把海报留住，等当前位置那一帧解出来
        guard reported != r else { return }
        reported = r
        HGTrace.log("layer ready=\(r) gravity=\(playerLayer.videoGravity == .resizeAspectFill ? "FILL" : "FIT") bounds=\(Int(bounds.width))x\(Int(bounds.height))")
        onReadyForDisplay?(r)
    }

    func applyGravity() {
        let box = container.width > 1 && container.height > 1 ? container : bounds.size
        let item = playerLayer.player?.currentItem
        guard let item, case let size = item.presentationSize, size.width > 1, size.height > 1,
              box.width > 1, box.height > 1 else {
            // 尺寸还没到：先藏着，不按默认方式露一帧
            if !resolved, playerLayer.opacity != 0 {
                CATransaction.begin(); CATransaction.setDisableActions(true); playerLayer.opacity = 0; CATransaction.commit()
            }
            return
        }
        let g: AVLayerVideoGravity = DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: size.width / size.height,
                                                             screenAspect: box.width / box.height) == .aspectFill ? .resizeAspectFill : .resizeAspect
        CATransaction.begin(); CATransaction.setDisableActions(true)   // 不要隐式动画（改 gravity 默认会动画过渡）
        // Duo 外屏：没铺满的竖屏视频靠最左放，右边空出来给竖胶囊 / 状态列
        let fitW = box.height * size.width / size.height
        let dx: CGFloat = (g == .resizeAspect && DYDuoMetrics.isDuoHardware && DYDuoMetrics.hingeClosedNow
                               && box.height > box.width && size.width < size.height && fitW < box.width - 1)
            ? -(box.width - fitW) / 2 : 0
        // 画面层会跨页面复用（推荐页预热 → 完整播放页挪同一个 view）：新页面的 leftShift 是空的，
        // 只在 shift 变化时才报 = 复用过来的视频永远不靠左。要靠左时每次都报，接收方自己去重
        if shift != dx || dx != 0 { shift = dx; let f = onShift; DispatchQueue.main.async { f?(dx) } }
        if playerLayer.videoGravity != g {
            HGTrace.log("gravity \(g == .resizeAspectFill ? "FILL" : "FIT") video=\(Int(size.width))x\(Int(size.height)) box=\(Int(box.width))x\(Int(box.height))")
            playerLayer.videoGravity = g
        }
        resolvedItem = item
        if playerLayer.opacity != 1 { playerLayer.opacity = 1 }
        CATransaction.commit()
    }
}

/// 普通 iPhone（非 Duo、非 iPad）的横竖屏：
/// - 播放页（推荐页 / 完整播放页）在屏上时跟着手机重力感应转；
/// - 离开播放页回到发现 / 搜索 / 我的：锁回竖屏，并主动把界面转回来；
/// - 「更多 → 横屏 / 竖屏」仍可手动强制。
@MainActor enum HGOrientation {
    nonisolated(unsafe) static var allowLandscape = false
    /// 屏上的播放页个数（推荐流翻页时新旧两页会短暂同时在）
    private(set) static var players = 0
    nonisolated(unsafe) static var followsSensor = false
    /// 触控板「锁定」开着时，界面方向冻结在当下这个方向，不再跟握持姿态转；nil = 不冻结
    nonisolated(unsafe) static var frozenMask: UIInterfaceOrientationMask?
    /// 播放页「更多 → 横屏」手动锁成横屏（各机型通用）。离开播放页自动解锁
    nonisolated(unsafe) static var manualMask: UIInterfaceOrientationMask?
    static func setFrozen(_ on: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            frozenMask = nil; return
        }
        frozenMask = on ? UIInterfaceOrientationMask(rawValue: 1 << UInt(scene.effectiveGeometry.interfaceOrientation.rawValue)) : nil
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
    static func playerAppeared() {
        players += 1
        followsSensor = true
        refresh()
    }
    static func playerDisappeared() {
        players = max(0, players - 1)
        // 翻页时旧页先 disappear、新页随后 appear：稍等再判断，避免中途锁回竖屏闪一下
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard players == 0 else { return }
            followsSensor = false
            allowLandscape = false
            manualMask = nil
            refresh(forcePortrait: true)
        }
    }
    static func refresh(forcePortrait: Bool = false) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        // 直板机首页也支持横屏了：离开播放页不再强制转回竖屏
        _ = forcePortrait
    }
}

enum HGBackgroundPlayback {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "hg.bgPlay.v2") }
}


/// 推荐页右侧栏进出：读渲染处的 hgRailMorph（栏是经 preference 交给推荐页画的，值要在那边取）。
/// 0 = 压扁成首页标签栏胶囊的大小 / 位置、模糊透明；1 = 原位。visualEffect 不改布局。
struct HGRailMorphEffect: ViewModifier {
    let capsule: CGRect?
    @Environment(\.hgRailMorph) private var morph
    @Environment(\.hgRailEnterAt) private var enterAt
    /// 动画进行中才插进来的视图拿不到中间值（直接是终值、整列蹦出来）→ 自己从 0 长到 1
    @State private var own: CGFloat = 1
    func body(content: Content) -> some View {
        content.visualEffect { [cap = capsule, m = morph * own] c, proxy in
            let f = proxy.frame(in: .global)
            let dx = cap.map { $0.midX - f.midX } ?? 0
            let target = cap ?? CGRect(x: f.minX, y: f.maxY - f.width * 4, width: f.width, height: f.width * 4)
            let sy = max(0.2, min(1, target.height / max(f.height, 1)))
            return c
                .scaleEffect(x: 1, y: sy + (1 - sy) * m, anchor: .center)
                .offset(x: dx, y: (target.midY - f.midY) * (1 - m))
                .opacity(Double(min(1, m * 1.6)))
                .blur(radius: (1 - m) * 6)
        }
        .onAppear {
            guard let t = enterAt, Date().timeIntervalSince(t) < 1.5 else { return }
            own = 0
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { own = 1 }
        }
    }
}


// MARK: - 更多面板液态玻璃

extension View {
    /// 面板底：iOS 26 液态玻璃（透出后面的视频），老系统退到 ultraThinMaterial
    @ViewBuilder func hgGlassPanelBackground() -> some View {
        if #available(iOS 26.0, *) {
            self.presentationBackground { Color.clear.glassEffect(.regular, in: .rect) }
        } else {
            self.presentationBackground(.ultraThinMaterial)
        }
    }

    /// 选集列表：跟「更多」气泡同一种深色玻璃
    @ViewBuilder func hgDarkGlassPanelBackground() -> some View {
        if #available(iOS 26.0, *) {
            self.presentationBackground {
                Color.clear.glassEffect(.regular.tint(Color.black.opacity(0.6)), in: .rect).environment(\.colorScheme, .dark)
            }
        } else {
            self.presentationBackground { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
        }
    }

    /// 面板里的按钮 / 选项块：未选是白 10% 薄片（玻璃上再垫一层亮）；
    /// 选中 = 白底黑字（跟首页标签栏选中的白一致，玻璃上最清楚、不跟视频抢色）
    func hgGlassTile(on: Bool, radius: CGFloat, solidWhenOn: Bool) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            if on {
                shape.fill(HGTheme.tileOnFill)
            } else {
                shape.fill(HGTheme.tileOffFill)
                    .overlay(shape.strokeBorder(HGTheme.tileOffStroke, lineWidth: 0.5))
            }
        }
    }
}

/// 首次进视频的手势提示：两个指头圆点从右往左划，循环到消失
struct HGTwoFingerHint: View {
    let text: String
    var lines: [String] = []
    @State private var go = false
    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                // 拖尾箭头
                Image(systemName: "arrow.left")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .offset(x: -70)
                HStack(spacing: 14) {
                    ForEach(0..<2, id: \.self) { _ in
                        Circle().fill(.white.opacity(0.92)).frame(width: 30, height: 30)
                            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 6).scaleEffect(1.35))
                    }
                }
                .offset(x: go ? -46 : 46)
                .opacity(go ? 0.15 : 1)
            }
            .frame(width: 200, height: 60)
            Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            if !lines.isEmpty {
                VStack(spacing: 4) {
                    ForEach(lines, id: \.self) { Text($0) }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.75))
                .padding(.top, -8)
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 22)
        .ddMediaGlassCapsule()
        .ddMediaLabelShadow()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hg.hint.twoFinger")
        .onAppear {
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: false)) { go = true }
        }
    }
}


// MARK: - 跟着播放进度刷的小视图（菜单栏本体不读进度，不跟着每 0.25 秒重算）

struct HGProgressBar: View {
    let session: HGPlaybackSession
    @Binding var seeking: Bool
    @Binding var seekPreview: Double
    var body: some View {
        GeometryReader { g in
            let pos = seeking ? seekPreview : session.position
            let frac = session.duration > 0 ? min(1, max(0, pos / session.duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: seeking ? 6 : 3)
                Capsule().fill(.white).frame(width: g.size.width * frac, height: seeking ? 6 : 3)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !seeking { seeking = true }
                    seekPreview = max(0, min(session.duration, v.location.x / max(g.size.width, 1) * session.duration))
                    session.requestPreview(seekPreview)
                }
                .onEnded { _ in session.seek(to: seekPreview); seeking = false; session.endPreview() })
        }
        .frame(height: 24)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("hg.player.progress")
        .accessibilityValue("\(Int(session.position))")
    }
}

struct HGProgressRing: View {
    let session: HGPlaybackSession
    let seeking: Bool
    let seekPreview: Double
    let lineWidth: CGFloat
    var body: some View {
        let pos = seeking ? seekPreview : session.position
        let frac = session.duration > 0 ? min(1, max(0, pos / session.duration)) : 0
        Circle()
            .trim(from: 0, to: max(frac, 0.004))
            .stroke(.white, style: StrokeStyle(lineWidth: seeking ? lineWidth + 1.5 : lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(lineWidth / 2)
            .animation(.linear(duration: 0.25), value: frac)
            .accessibilityValue("\(Int(frac * 100))%")
    }
}

/// 弹幕时钟每 0.25 秒同步一次：只让弹幕层自己读，播放页整页不跟着刷
struct HGDanmakuHost: View {
    let session: HGPlaybackSession
    let topInset: CGFloat
    let fullPane: Bool
    let page: CGSize
    let leading: CGFloat
    let widthLeading: CGFloat
    let bottomInset: CGFloat
    let sideTop: CGFloat
    /// 沉浸式（菜单全藏）
    let immersive: Bool
    let portraitLeading: CGFloat
    let portraitWidthLeading: CGFloat
    let portraitBottom: CGFloat
    @AppStorage(DYDanmakuStyle.fontKey) private var font = 17.0
    @AppStorage(DYDanmakuPolicy.styleKey) private var styleRaw = DYDanmakuPolicy.Style.top.rawValue
    @AppStorage(DYDanmakuPolicy.bubbleLinesKey) private var rows = DYDanmakuPolicy.Style.bubble.defaultLines
    var body: some View {
        // 半折叠（画面只有上半块）还是横着飘
        let bubble = styleRaw == DYDanmakuPolicy.Style.bubble.rawValue && !fullPane
        let wide = page.width > page.height
        // 垫在画面上时：横屏用横屏那套让位，竖屏用竖屏那套
        let overLeading = wide ? leading : portraitLeading, overBottom = wide ? bottomInset : portraitBottom
        let size = CGFloat(font > 0 ? font : 17) - 2
        return Group {
            if bubble, let w = HGSideDanmaku.width(page: page, videoAspect: session.videoAspect, leading: widthLeading, fontSize: size) {
                // 横屏看竖屏视频：放左边空白处，自动时一直能摞到顶
                let room = page.height - bottomInset - max(page.height * 0.12, sideTop)
                HGSideDanmakuLayer(items: session.danmaku, clock: session.clock, leading: leading, width: w, bottomInset: bottomInset, topInset: sideTop,
                                   maxRows: rows > 0 ? rows : HGSideDanmaku.autoRows(height: room, fontSize: size), carry: session.danmakuCarry)
                    .allowsHitTesting(false)
            } else if bubble, let w = HGSideDanmaku.overVideoWidth(page: page, leading: wide ? widthLeading : portraitWidthLeading) {
                let room = HGSideDanmaku.overVideoHeight(page: page, videoAspect: session.videoAspect, immersive: immersive, bottom: overBottom)
                HGSideDanmakuLayer(items: session.danmaku, clock: session.clock, leading: overLeading, width: w, bottomInset: overBottom, topInset: wide ? sideTop : 0,
                                   maxHeight: rows > 0 ? 0 : room,
                                   maxRows: rows > 0 ? rows : HGSideDanmaku.autoRows(height: room, fontSize: size), fill: HGSideDanmaku.fillOverVideo, carry: session.danmakuCarry)
                    .allowsHitTesting(false)
            } else {
                DYDanmakuLayer(items: session.danmaku, clock: session.clock, topInset: topInset, fullPane: fullPane, carry: session.danmakuCarry)
            }
        }
            .accessibilityElement()
            .accessibilityIdentifier("hg.player.danmaku")
            .accessibilityValue("\(session.danmaku.count)")
    }
}

/// 手势层的无障碍值（UI 测试读「playing-N」「pos=」）：单独 modifier，进度变了只刷它
struct HGSurfaceA11y: ViewModifier {
    let session: HGPlaybackSession
    let current: Bool
    let number: Int
    func body(content: Content) -> some View {
        content
            .accessibilityElement()
            .accessibilityIdentifier("hg.player.surface")
            .accessibilityValue(session.isPlaying && session.position > 0.5 && current ? "playing-\(number)" : "idle")
            .accessibilityHint("pos=\(Int(session.position))")
    }
}

/// 外屏菜单栏底边离屏幕下沿的实际距离（pt）。内屏照这个数摆，合上 / 展开位置一致。
/// 没进过外屏时用 Duo 外屏实测值：底部安全区 34 + 进度条 36 + 栏底 8
enum HGRailAnchor {
    nonisolated(unsafe) static var outerBottom: CGFloat = 78
}
