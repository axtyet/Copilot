//
//  PlayerScreen.swift
//  Kazumi
//
//  对应 lib/pages/video/video_page.dart 的原生实现：
//  * 顶部 16:9 播放区（KSPlayer 基础画面 + 弹幕层），浮着返回与标题；
//  * 播放条：播放 / 暂停、进度、弹幕开关、超分辨率、倍速；
//  * 下方是线路与分集切换，解析中显示进度与解析日志，失败时给出原因与重试。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct PlayerScreen: View {
    var bangumiID: Int
    var episode: Int
    var source: PlaybackSource?
    /// 续播信息（见 `AppRoute.player`）：上次那条线路，以及这次是不是「接着看」。
    var resumeRoad: Int?
    var resumeFromHistory: Bool = false
    /// 历史卡片带过来的规则名：重建播放源时按这一条取，别按番剧号取「最新那份」。
    var resumeRule: String?

    @State var controller: PlayerController?
    /// Diagnostic identity only; it does not participate in navigation or playback.
    @State var diagnosticPlayerID = String(UUID().uuidString.prefix(8)).lowercased()
    @State var surface = PlayerSurfaceModel()
    @State var menu = PlayerMenuModel()
    @State var episodes = PlayerEpisodePanelModel()
    @State var commentsModel = PlayerCommentsModel()
    @State var playback = PlayerPlaybackModel()
    @State var controls = PlayerControlModel()
    @State var danmaku = PlayerDanmakuModel()
    /// 画面锁 / 截图取景框 / 超分提示：见 `PlayerSurfaceFeedbackModel`。
    @State var feedback = PlayerSurfaceFeedbackModel()
    /// 系统音量监听：见 `PlayerVolumeModel`。
    @State var volume = PlayerVolumeModel()
    /// 桌面端与外接指针交互状态：见 `PlayerPointerModel`。
    @State var pointer = PlayerPointerModel()
    /// 交给播放内核的代理（LP 5331：设置里手填的那个）。nil = 不走。
    /// 不现取：得在「开关或地址端口改了 / 回前台」时才重读一次。
    @State var proxyURL: String?
    /// 画面量出来的宽度：底栏宽窄断点与左栏画面比例均按左栏局部几何判断。
    @State var surfaceWidth: CGFloat = 0
    /// 当前弹窗打开那一刻是不是全屏：全屏打开用选集抽屉样式、非全屏
    /// 用居中面板（LP 2026-12-11）。打开时定格，呈现期间转屏退出
    /// 全屏不中途换外壳，免得面板内容状态被重建清掉。
    @State var sheetPresentedInFullscreen = false
    /// 全屏抽屉关闭动画进行中：closeSheet 先置位让抽屉滑出，
    /// 0.12 秒后再置空 activeSheet 把面板层摘掉。
    @State var sheetClosing = false
    /// 播放区所在容器的尺寸（全屏时要按它铺满，见 `boxAspectRatio`）。
    @State var containerSize: CGSize = .zero
    /// 播放页四周的安全区内缩（全屏时画面要绕过刘海，按它算窗口尺寸）。
    @State var containerInsets = EdgeInsets()
    /// 非全屏（系统栏与安全区可见）时按横竖方向分槽记录的安全区快照，防止全屏隐藏系统栏后安全区归零或跨方向串用。
    @State var portraitSafeInsetsSnapshot = EdgeInsets()
    @State var landscapeSafeInsetsSnapshot = EdgeInsets()
    /// 整个窗口的尺寸（含安全区）。
    @State var windowSize: CGSize = .zero
    /// 上一次转屏请求的结果，显示在「播放信息」里（Colo 2026-10-28）：
    /// 分得清是系统没给（被拒＋原因），还是我们没请求（一直「未请求」）。
    @State var lastOrientationResult = String(localized: "未请求")
    /// 弹幕输入中（底栏入口输入框是第一响应者，见
    /// PlayerDanmakuField）：控制层不自动隐藏、键盘期间
    /// 冻结几何、点画面收键盘都读它。用普通 @State 不用
    /// @FocusState：没有任何 SwiftUI 视图绑 .focused，
    /// 输入框是 UIKit 的，SwiftUI 焦点系统插手只会和
    /// UIKit 第一响应者打架（LP 2026-12-12 真机：点入口
    /// 键盘直接不出来）。
    @State var danmakuFieldFocused = false

    /// 播放器画面区在窗口坐标系（`.global`）下的矩形，供非全屏原生侧滑返回避让。
    @State var playerAreaWindowFrame: CGRect = .zero
    /// 上一次看到的「别的 App 占着音频会话吗」。只在变了的时候写一行日志（LP 4976）。
    @State var lastOtherAudioPlaying: Bool?
    /// 这一集是「因为切到后台才停下的」吗——只有这种暂停才在回前台时自动接上，
    /// 用户自己按的暂停不算（LP 2026-10-29「回到前台自动播放」）。
    @State var pausedByBackground = false
    /// 后台自动画中画。设置关着时一直是 nil：不建图层、不建控制器、不碰软件渲染。
    @State var pictureInPicture: PictureInPictureController?
    /// 转屏只留一条请求链：新请求先把旧的取消，旧的每一步先核对自己的代号
    /// 还是不是最新的（LP 2026-10-28「横屏切回竖屏后再也横不了」的正解）。
    @State var orientationRequestTask: Task<Void, Never>?
    @State var orientationGeneration = 0
    /// 系统拒绝转屏时给播放信息的那句人话（回调在后台队列上到，见 `OrientationFailure`；
    /// 系统原话只记运行日志，不进播放信息）。
    @State var orientationFailure = OrientationFailure()
    /// 布局看到竖屏时先等它稳住再退全屏，别打断正在进行的转屏。
    /// 武装标志 + 重排序号驱动 `.task(id:)` 防抖，看到横屏就撤防。
    @State var landscapeExitArmed = false
    @State var landscapeExitSerial = 0
    /// 本次按压是否已经进入长按状态（用来区分「松手时是短按还是长按结束」）。
    /// 全屏：画面占满窗口、横屏、隐藏状态栏，选集与线路区收起。
    /// 对应原版 `fillsWindow = fullscreen || (maxWidth > maxHeight)`。
    @State var isFullscreen = false
    /// 这一轮全屏里是否真的横过屏；用来区分「刚进来还没转」和「用户转回去了」。
    @State var sawLandscape = false
    /// 画面手势那一组状态：见 `PlayerGestureModel`。
    @State var gesture = PlayerGestureModel()
    /// 片头片尾弹窗：AniSkip 的时间轴 + 倒数 / 撤销 / 切集三态。
    @State var skipPill = SkipSegmentPillModel()
    /// 宽屏非全屏左栏下方信息卡使用的番剧元数据缓存：见 `PlayerBangumiInfoModel`。
    @State var bangumiInfo = PlayerBangumiInfoModel()

    @Environment(AppEnvironment.self) var environment
    @Environment(SettingsStore.self) var settings
    /// 主题色分深浅两档，菜单跟着走（Colo 3344）。
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.dismiss) var dismiss
    /// 由现有 UIScene 通知维护的播放策略标志；诊断另外读取实际 activationState。
    @State var sceneIsActive = true

    var body: some View {
        timedFeedbackObservers
    }

}
