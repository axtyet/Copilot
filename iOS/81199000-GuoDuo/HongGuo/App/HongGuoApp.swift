import SwiftUI

final class HGAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = HGSceneDelegate.self
        return c
    }
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        // 触控板锁定中：方向冻结，握持姿态怎么变都不转
        if let frozen = HGOrientation.frozenMask { return frozen }
        // 播放页「更多 → 横屏」手动锁定（Duo 平时跟重力感应转，不锁的话手一动又转回去）
        if let manual = HGOrientation.manualMask { return manual }
        // 普通 iPhone：播放页在屏上时跟重力感应横竖转，其他页面竖屏；iPad 不限制。
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        // Duo 展开 / 半折时是大屏，横竖都跟系统转（DouDuo 一样）；普通 iPhone 竖屏为主
        // 直板机也横竖都跟系统转（首页专辑架横着看更舒服）
        return [.portrait, .landscapeLeft, .landscapeRight]
    }
}

@main
struct HongGuoApp: App {
    @UIApplicationDelegateAdaptor(HGAppDelegate.self) private var appDelegate
    @AppStorage(HGAppearance.key) private var appearance = HGAppearance.dark.rawValue
    init() {
        #if DEBUG
        if let a = ProcessInfo.processInfo.environment["HG_APPEARANCE"] { UserDefaults.standard.set(a, forKey: HGAppearance.key) }
        #endif
        // 2.0：所有人首页统一切到专辑（只切一次，之后用户自己改的照旧）
        if !UserDefaults.standard.bool(forKey: "hg.home.style.migrated.v2") {
            UserDefaults.standard.set(HGHomeStyle.shelf.rawValue, forKey: HGHomeStyle.key)
            UserDefaults.standard.set(true, forKey: "hg.home.style.migrated.v2")
        }
        DTVApp.migrate()
        DYDanmakuPolicy.migrateStyle()
        _ = HGCore.shared // 提前加载 JS 核心，首屏请求不再等启动
        HGCore.startHotUpdate() // 取源核心热更新：dl.oneduo.app 有验签通过的新 hgcore.js 就换上，不用发新版
        // DouDuo 同款：启动后台清掉系统留下的半截下载（滑走时被取消的 CFNetworkDownload_*.tmp）
        DYStorageFiles.cleanLeftoversAtLaunch()
        // 离线下载：上次没下完的接着下
        _ = HGOffline.shared
        // 封面 / 头像的图片缓存上限：内存 32MB、磁盘 200MB（系统默认磁盘只有 ~20MB，翻多了会反复重下）
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 200 << 20)
        // 封面 / 头像自己的磁盘缓存（HGImageCache）：超上限按最久没用的先删
        HGImageCache.shared.trimIfNeeded()
        // 播放缓存按设置的上限收一次
        Task { await HGMediaCache.shared.enforceLimit() }
    }

    var body: some Scene {
        WindowGroup {
            HGRootView()
                .tint(HGTheme.accent)
                .onAppear { HGAppearance.applyToWindows(appearance) }
                .onChange(of: appearance) { _, v in HGAppearance.applyToWindows(v) }
        }
    }
}

/// 横屏右侧标签竖栏：液态玻璃胶囊，宽度、中线跟右上角信号栏（时间 + Wi-Fi 圈）对齐；
/// 图标下面带文字，选中项用主题色。
struct HGSideTabRail: View {
    @Binding var selection: HGRootTab
    /// 右上「粘贴链接」是系统导航栏玻璃圆键，代码里没写尺寸（系统默认）；
    /// Duo 真机截图实测直径 144px ÷ 3 = 48pt，中线离屏幕右缘 48.2pt → 胶囊同宽同中线
    static let centerFromEdge: CGFloat = 48.2
    static let width: CGFloat = 48
    /// 内容右侧要让出的宽度（栏 + 8pt 间隙），扣掉系统已有的右侧安全区
    static func reserve(trailingSafeArea: CGFloat) -> CGFloat {
        max(0, centerFromEdge + width / 2 + 8 - trailingSafeArea)
    }

    var body: some View {
        VStack(spacing: 4) {
            ForEach(HGRootTab.allCases, id: \.self) { t in
                let on = t == selection
                let locked = false
                Button { if !locked { selection = t } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: on ? t.icon + ".fill" : t.icon)
                            .font(.system(size: 21, weight: .medium))
                            .frame(height: 24)
                        Text(t.rawValue).font(.system(size: 11, weight: on ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(on ? HGTheme.accent : Color.white.opacity(locked ? 0.3 : 0.85))
                    .frame(width: Self.width, height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .accessibilityIdentifier("hg.tab.\(t.rawValue)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .ddMediaGlassCapsule()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.tab.rail")
    }
}

/// 根级小路由：右侧胶囊里的「链接」键 → 发现页弹粘贴链接面板
@MainActor @Observable final class HGRootRouter {
    static let shared = HGRootRouter()
    /// 播放页挂在根上，不挂在各个 tab 页上：外屏竖转横时系统把标签栏变竖栏、重建 tab 页，
    /// 挂在 tab 页上的播放页会被跟着拆掉重建（真机日志：一次转屏重建 4 遍 = 黑一下闪一下）
    var player: HGPlayerRequest?
    /// 推荐页横屏返回键 → 切到发现
    var tabRequest: HGRootTab?
    /// 下胶囊「更多」在普通页：打开设置
    var settings = false
    func go(_ t: HGRootTab) { tabRequest = t }
    /// 当前底部页签（专辑架接回播放器前看一眼：已经切到别的页就不接）
    var currentTab: HGRootTab = .discover
    var onShelfTab: Bool { currentTab == .discover && (tabRequest == nil || tabRequest == .discover) }

    /// 扫一扫（「我的」右上 / 长按 App 图标）：全屏扫码，扫完按内容分流
    var scanning = false
    /// 连接遥控器页（带扫到的内容 = 登录码 / 遥控地址）
    var remote: HGRemoteSheet?
    /// 扫到 Aerial 桌面的二维码：电视壁纸页
    var wallpaper: HGRemoteSheet?
    /// 扫到红果分享链接：打开这部剧
    var detail: HGSeries?
    var scanNote: String?
    func scan() { scanning = true }
    func openRemote(_ scanned: String? = nil) { remote = HGRemoteSheet(scanned: scanned) }

    /// 扫到的内容：红果登录码 / 果多 TV 遥控地址 → 连接遥控器页；红果分享链接 → 打开剧；其它提示
    func handle(_ text: String) async {
        if DTVAerialLink(text) != nil { wallpaper = HGRemoteSheet(scanned: text); return }
        if await HGAPI.isLoginQR(text) || DTVFinder.parse(text) != nil { openRemote(text); return }
        if text.contains("http") || text.contains("hongguo") || text.contains("红果") {
            if let id = try? await HGAPI.resolveShare(text), let d = try? await HGAPI.detail(id) {
                detail = HGSeries(series_id: d.series_id, series_title: d.series_title, cover: d.cover, episode_count: d.episodes.count, description: d.description)
                return
            }
        }
        scanNote = "认不出这个二维码。能扫：电视上的遥控码 / 登录码、Aerial 桌面的二维码、红果分享链接"
    }
}

struct HGRemoteSheet: Identifiable { let id = UUID(); let scanned: String? }

/// 长按 App 图标的快捷菜单：扫一扫 / 连接遥控器（Info.plist UIApplicationShortcutItems）
enum HGShortcut {
    static let scan = "me.rrmm.hongguo.scan"
    static let remote = "me.rrmm.hongguo.remote"
    @MainActor static func perform(_ type: String) {
        if type == scan { HGRootRouter.shared.scan() }
        else if type == remote { HGRootRouter.shared.openRemote() }
    }
}

final class HGSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        // 冷启动从快捷菜单进来：等首页挂好再弹
        if let item = options.shortcutItem {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { HGShortcut.perform(item.type) } }
        }
    }
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { HGShortcut.perform(shortcutItem.type) }
        completionHandler(true)
    }
}

extension EnvironmentValues {
    /// 横屏右侧胶囊在：导航栏上的链接圆键收起（已并进胶囊）
    @Entry var hgSideRail = false
    /// 推荐页右侧栏进出动画：0 = 缩在首页标签栏胶囊的位置，1 = 在自己位置（完整播放页恒为 1）
    @Entry var hgRailMorph: CGFloat = 1
    /// 刚进推荐的时刻：这之后 1.5 秒内才出现的右侧栏（会话晚建好）自己播一遍长出来的动画
    @Entry var hgRailEnterAt: Date? = nil
    /// 推荐是不是当前选中的 tab（TabView 会把没选中的页也挂着，不能靠 onAppear 判断）
    @Entry var hgFeedFront = false
}

extension HGRootTab {
    /// 下胶囊上的顺序：首页 / 推荐 / 搜索 / 我的（后面再接「更多」）
    static let navOrder: [HGRootTab] = [.discover, .feed, .search, .mine]
    @MainActor var navTitle: String {
        self == .discover && UserDefaults.standard.string(forKey: HGHomeStyle.key) != HGHomeStyle.classic.rawValue ? "首页" : rawValue
    }
    @MainActor var navIcon: String {
        self == .discover && UserDefaults.standard.string(forKey: HGHomeStyle.key) != HGHomeStyle.classic.rawValue ? "house" : icon
    }
}

enum HGRootTab: String, CaseIterable, Hashable {
    // 搜索并进发现页顶部的搜索框
    // 顺序同奈飞：首页 / 推荐（片段）/ 我的
    // 搜索收进标签栏胶囊（奈飞同款：首页 / 推荐 / 搜索 / 我的）
    case discover = "发现", feed = "推荐", search = "搜索", mine = "我的"
    var icon: String {
        switch self {
        case .feed: "play.rectangle"
        case .discover: "square.grid.2x2"
        case .search: "magnifyingglass"
        case .mine: "person"
        }
    }
}

struct HGRootView: View {
    @State private var demo: HGPlayerRequest?
    @State private var demoDetail: HGSeries?
    /// 冷启动在发现页（推荐要等 10 部备好才能进；初值是 .feed 的话推荐页会先挂出来偷偷开播、自己往下滑）
    @State private var tab: HGRootTab = .discover
    @State private var router = HGRootRouter.shared
    @State private var feed = HGFeedModel.shared
    @State private var storageDemo = false
    /// 启动检查到的新版本（DouDuo 同款：关掉 / 去更新后这个版本不再自动弹）
    @State private var launchUpdate: HGUpdate?
    /// 首页主题：奈飞（默认）/ 红果（旧发现页）（「我的 → 设置」切）
    @AppStorage(HGHomeStyle.key) private var homeStyleRaw = HGHomeStyle.shelf.rawValue
    @AppStorage(HGOffline.modeKey) private var offlineMode = false
    /// 离线播放模式：首页固定用专辑架（只放下载好的剧）
    private var homeStyle: String { offlineMode ? HGHomeStyle.shelf.rawValue : homeStyleRaw }
    /// 专辑和片塔都是黑玻璃台面，不跟浅色模式走
    private var darkHome: Bool { homeStyle == HGHomeStyle.shelf.rawValue || homeStyle == HGHomeStyle.wall.rawValue }
    @AppStorage(HGNavMetrics.leftKey) private var capsuleLeft = false
    @State private var settingsSignedIn = false
    var body: some View {
        GeometryReader { geo in
            // 横屏大屏：系统标签栏换成右侧液态玻璃竖栏（图标 + 文字，宽度对齐右上信号栏），内容让出位置不被遮
            // Duo（外屏 / 内屏）也用：系统竖向标签栏只显示图标，图标下面带文字
            // 主菜单换回系统原生标签栏（Duo 上系统竖栏、只出图标，自带液态玻璃透光）；自绘胶囊停用
            let sideRail = false
            let reserve = HGSideTabRail.reserve(trailingSafeArea: geo.safeAreaInsets.trailing)
            TabView(selection: $tab) {
                ForEach(HGRootTab.allCases, id: \.self) { t in
                    Tab(tabTitle(t), systemImage: tabIcon(t), value: t) {
                        stack { page(t) }
                            .tint(HGTheme.accent)
                            // 推荐页横屏不显示主菜单胶囊（视频右侧是点赞那排 + 返回键）
                            .environment(\.hgSideRail, sideRail && t != .feed)
                            .environment(\.hgFeedFront, tab == .feed)
                            .toolbarBackgroundVisibility(t == .feed ? .hidden : .automatic, for: .tabBar)
                            .toolbarColorScheme(t == .feed || (t == .discover && darkHome) ? .dark : nil, for: .tabBar)
                            // 推荐页横竖屏都不显示主菜单；靠视频上的返回键回发现
                            // 系统标签栏全隐藏：换成右下 DouDuo 下胶囊（各页共用）
                            .toolbarVisibility(.hidden, for: .tabBar)
                            // 胶囊让出位置：用安全区（各页按可见宽度排版，列数自适应）
                            .safeAreaPadding(.trailing, sideRail && t != .feed ? reserve : 0)
                    }
                }
            }
            // 标签栏选中项用主文字色（夜晚白 / 白天黑，奈飞同款）；各页内容在上面单独恢复主题红
            .tint(HGTheme.textPrimary)
            // 专辑首页：台面铺到整个窗口（Duo 右侧竖向标签栏底下也是同一块黑玻璃，不露白底）
            .background {
                if tab == .discover && darkHome {
                    HGShelfBackdrop(tint: HGShelfTint.shared.color)
                }
            }
            .background(HGTabBarProbe().allowsHitTesting(false))
            // 推荐页（含竖屏半折叠）整个 TabView 层也压住系统标签栏，不只靠单个 Tab 内容上的修饰
            .toolbarVisibility(.hidden, for: .tabBar)
            // 系统会把上次选中的标签恢复回来（DouDuo 也踩过）：冷启动固定回发现页
            .task {
                #if DEBUG
                // 测试：模拟长按图标快捷菜单
                if let sc = ProcessInfo.processInfo.environment["HG_SHORTCUT"] {
                    try? await Task.sleep(for: .seconds(1)); HGShortcut.perform(sc)
                }
                // 测试：模拟扫到一段内容
                if let t = ProcessInfo.processInfo.environment["HG_FAKE_SCAN"] {
                    try? await Task.sleep(for: .seconds(1)); await router.handle(t)
                }
                if let t = ProcessInfo.processInfo.environment["HG_START_TAB"], let start = HGRootTab.allCases.first(where: { "\($0)" == t }) {
                    // 测试直接进推荐：等 10 部备好、推荐键亮了再切
                    tab = start; return
                }
                #endif
                tab = .discover
            }
            .task {
                // 停在发现页时后台先备几部推荐（等首屏封面先出来，2 秒后再开始）
                try? await Task.sleep(for: .seconds(2))
                HGFeedModel.shared.start()
            }
            .task { _ = try? await HGAPI.accountStatus() }
            // 我的反馈：打开 App 拉一次处理进度（有进行中的反馈才请求），有新进度「我的 → 设置」上亮提示
            .task { try? await Task.sleep(for: .seconds(8)); await FCFeedbackStore.shared.refresh() }
            .task {
                // 登录保活：一天碰一次官网账号接口，续期的 cookie 写回钥匙串（会话过期才登出）
                try? await Task.sleep(for: .seconds(5))
                let last = UserDefaults.standard.double(forKey: "hg.account.beat")
                if Date().timeIntervalSince1970 - last > 20 * 3600 {
                    await HGAPI.keepAlive()
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "hg.account.beat")
                    _ = try? await HGAPI.accountStatus()   // 会话过期被登出：库切回游客
                }
            }
            .task {
                // 等首屏稳定再查，不跟推荐流抢网络
                try? await Task.sleep(for: .seconds(3))
                launchUpdate = await HGUpdateChecker.checkAtLaunch()
            }
            .sheet(item: $launchUpdate, onDismiss: nil) { u in
                HGUpdateSheet(update: u)
                    .onDisappear { HGUpdateChecker.dismiss(u) }
            }
            // 统一通知：新通知打开 App 弹一次（屏幕上有更新提示 / 播放器时先不弹）
            .modifier(ODNoticeHost(accent: HGTheme.accent))
            .fullScreenCover(item: $router.player) { HGPlayerScreen(request: $0) }
            .onChange(of: tab) { _, t in router.currentTab = t; HGTrace.log("ui 切到 \(t.rawValue)") }
            .onChange(of: router.tabRequest) { _, t in
                if let t { tab = t; router.tabRequest = nil }
            }
            // 扫一扫（全局）：扫完分流到 连接遥控器 / 剧详情
            .fullScreenCover(isPresented: $router.scanning) {
                ZStack(alignment: .topTrailing) {
                    DTVQRScanner { text in
                        router.scanning = false
                        Task { try? await Task.sleep(for: .milliseconds(400)); await router.handle(text) }
                    }
                    .ignoresSafeArea()
                    Button { router.scanning = false } label: {
                        Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
                    }
                    .padding(20)
                    .accessibilityIdentifier("hg.scan.close")
                }
            }
            .sheet(item: $router.remote) { r in
                NavigationStack { DTVRemoteScreen(initialScan: r.scanned) }.presentationDetents([.large])
            }
            .sheet(item: $router.wallpaper) { r in
                NavigationStack { DTVWallpaperView(initialLink: r.scanned) }.presentationDetents([.large])
            }
            .sheet(item: $router.detail) { s in
                NavigationStack { HGDetailView(series: s) }.presentationDetents([.large])
            }
            .alert(router.scanNote ?? "", isPresented: Binding(get: { router.scanNote != nil }, set: { if !$0 { router.scanNote = nil } })) { Button("好") {} }
            // 下胶囊：推荐页由播放层自己画同一根（「更多」= 播放菜单），其它页这里画（「更多」= 设置）
            .overlay {
                if tab != .feed {
                    HGNavCapsule(entries: HGRootTab.navOrder.map { t in
                                     HGNavEntry(id: "tab.\(t)", title: tabTitle(t), icon: tabIcon(t), selected: t == tab) { tab = t }
                                 },
                                 moreItems: [], moreOpen: .constant(false), onLeft: capsuleLeft,
                                 onMore: { router.settings = true })
                        // 跟播放页同一个固定位置（DouDuo：贴物理边 6pt、离底 34pt，有竖状态列就对齐它的中线）
                        .modifier(HGNavPlaced(onLeft: capsuleLeft))
                        .transition(.opacity)
                }
            }
            .sheet(isPresented: $router.settings) {
                NavigationStack {
                    HGMineSettings(signedIn: settingsSignedIn, onLogout: {
                        Task {
                            HGLibrary.shared.switchAccount(nil)
                            router.settings = false
                            try? await HGAPI.logout()
                        }
                    })
                }
                .presentationDetents([.large])
                .task { settingsSignedIn = (try? await HGAPI.accountStatus())?.signedIn == true }
            }
            .overlay {
                if sideRail && tab != .feed {
                    // 以屏幕物理右缘为基准（忽略安全区），中线对齐右上信号圈 / 链接键
                    HGSideTabRail(selection: $tab)
                        .padding(.trailing, HGSideTabRail.centerFromEdge - HGSideTabRail.width / 2)
                        .padding(.bottom, 24 + geo.safeAreaInsets.bottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .ignoresSafeArea()
                }
            }
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["HG_DEMO_STORAGE"] == "1" {
                Task { try? await Task.sleep(for: .seconds(25)); tab = .mine; storageDemo = true }
            }
            // 测试：往观看记录 / 收藏里塞 N 部热播剧（看「我的」页面排版用）
            if let n = Int(ProcessInfo.processInfo.environment["HG_DEMO_LIBRARY"] ?? "") {
                Task {
                    guard let page = try? await HGAPI.browse(.hot, page: 1) else { return }
                    for s in page.results.prefix(n) {
                        HGLibrary.shared.record(s, episode: 2, position: 30)
                        if !HGLibrary.shared.isFavorite(s.id) { HGLibrary.shared.toggleFavorite(s) }
                    }
                }
            }
            if let m = ProcessInfo.processInfo.environment["HG_DEMO_MINIMAL"] { UserDefaults.standard.set(m == "1", forKey: "hg.minimal") }
            // 真机验收：写回官方账号（收藏 / 点赞 / 进度）各走一遍，加上再撤掉，结果写进 hg-trace.log
            if let sid = ProcessInfo.processInfo.environment["HG_DEMO_SYNC"] {
                Task {
                    guard (try? await HGAPI.accountStatus())?.signedIn == true else { HGTrace.log("synctest 未登录"); return }
                    guard let d = try? await HGAPI.detail(sid), let ep = d.episodes.first else { HGTrace.log("synctest 详情失败"); return }
                    let before = ((try? await HGAPI.cloudFavorites()) ?? []).contains { $0.series_id == sid }
                    HGTrace.log("synctest 收藏前=\(before)")
                    await HGAPI.syncFavorite(sid, add: !before)
                    let mid = ((try? await HGAPI.cloudFavorites()) ?? []).contains { $0.series_id == sid }
                    HGTrace.log("synctest 收藏切换后=\(mid)")
                    await HGAPI.syncFavorite(sid, add: before)
                    await HGAPI.syncLike(sid, vid: ep.vid, like: true)
                    await HGAPI.syncLike(sid, vid: ep.vid, like: false)
                    await HGAPI.syncProgress(sid, vid: ep.vid, index: 0, positionMs: 12_000)
                    let h = ((try? await HGAPI.cloudHistoryAll()) ?? []).first { $0.series_id == sid }
                    HGTrace.log("synctest 历史=\(h.map { "第\($0.vid_index)集 \(Int($0.currentTime))s" } ?? "无")")
                }
            }
        }
        // 真机验收用：devicectl 带 HG_DEMO_SERIES 启动直接进播放页（XCUITest 在真机上起不来时的替代）
        .task {
            guard let sid = ProcessInfo.processInfo.environment["HG_DEMO_SERIES"],
                  let d = try? await HGAPI.detail(sid) else { return }
            let ep = Int(ProcessInfo.processInfo.environment["HG_DEMO_EP"] ?? "1") ?? 1
            let s = HGSeries(series_id: d.series_id, series_title: d.series_title, cover: d.cover,
                             episode_count: d.episodes.count, description: d.description)
            let at = Double(ProcessInfo.processInfo.environment["HG_DEMO_AT"] ?? "0") ?? 0
            demo = HGPlayerRequest(series: s, episodes: d.episodes, index: max(0, ep - 1), startAt: at)
        }
        // 测试：直接打开某部剧的详情页，并把第 1、2、4 集标成看完、停在第 5 集
        .task {
            guard let sid = ProcessInfo.processInfo.environment["HG_DEMO_DETAIL_SERIES"], let d = try? await HGAPI.detail(sid) else { return }
            let s = HGSeries(series_id: d.series_id, series_title: d.series_title, cover: d.cover,
                             episode_count: d.episodes.count, description: d.description)
            for i in [0, 1, 3] { HGLibrary.shared.markWatched(s.id, episode: i) }
            HGLibrary.shared.record(s, episode: 4, position: 30)
            demoDetail = s
        }
        .sheet(item: $demoDetail) { s in NavigationStack { HGDetailView(series: s) }.presentationDetents([.large]) }
        .fullScreenCover(item: $demo) { HGPlayerScreen(request: $0) }
        .sheet(isPresented: $storageDemo) { NavigationStack { DYStorageScreen() } }
        #endif
    }

    @ViewBuilder private func page(_ t: HGRootTab) -> some View {
        switch t {
        case .feed: HGFeedView()
        case .discover:
            if homeStyle == HGHomeStyle.classic.rawValue { HGDiscoverView() }
            else if homeStyle == HGHomeStyle.shelf.rawValue { HGShelfHome() }
            else if homeStyle == HGHomeStyle.wall.rawValue { HGShelfHome(wall: true) }
            else { HGHomeView() }
        case .search: HGSearchView(isTab: true)
        case .mine: HGMineView()
        }
    }

    private func tabTitle(_ t: HGRootTab) -> String {
        t == .discover && homeStyle != HGHomeStyle.classic.rawValue ? "首页" : t.rawValue
    }

    private func tabIcon(_ t: HGRootTab) -> String {
        t == .discover && homeStyle != HGHomeStyle.classic.rawValue ? "house" : t.icon
    }

    private func stack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .background(HGTheme.background)
                .navigationDestination(for: HGSeries.self) { HGDetailView(series: $0) }
                .navigationDestination(for: HGAllRoute.self) { $0.make() }
                .navigationDestination(for: HGReviewsRoute.self) { HGReviewsScreen(seriesID: $0.seriesID, title: $0.title) }
        }
    }
}


extension View {
    /// 各页的「播放」交给根上的播放页弹出（见 HGRootRouter.player）
    func hgPresentsPlayer(_ request: Binding<HGPlayerRequest?>) -> some View {
        onChange(of: request.wrappedValue?.id) { _, id in
            guard id != nil, let r = request.wrappedValue else { return }
            HGRootRouter.shared.player = r
            request.wrappedValue = nil
        }
    }
}
