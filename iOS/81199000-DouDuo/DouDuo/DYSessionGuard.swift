import Foundation
import SwiftUI
import WebKit

/// 登录态守护。
///
/// 真机日志实证（19:04:37–39）：App 启动后，后台停着的私信网页（/chat）在打开 2 秒内由网页自己的脚本
/// 发了 `www.douyin.com/passport/web/logout/`；抖多原生代码没有调用任何登出（无 DDACCOUNT sign-out）。
/// 随后评论 code 8、信息页账号核对发现身份 cookie 变了。网页为什么要登出（服务端先吊销 / 页面自身逻辑）暂未查明。
///
/// 三件事：
/// 1. 后台网页（签名页、私信页、直播评论区、转发页）一律拦下 `passport/web/logout` 请求——
///    抖多的「退出登录」本来就只清本机 cookie、从不调抖音登出接口（见 DYAccountStore），
///    后台页面无人操作却去登出，只会作废这份凭据，存着的账号也切不回来。
/// 2. 本机 sessionid 从「有」变「没有」且不是 App 自己退出/切换时，弹「抖音登录已失效」，可直接去重新登录。
/// 3. sessionid 还在、但私信和个人资料接口都说未登录（抖音作废了这次登录）：同样弹一次，并停掉私信轮询。
enum DYLogoutBlock {
    static let identifier = "dd-block-web-logout-v1"
    /// WebKit 内容规则：url-filter 是正则，JSON 里 `\\.` 即正则的字面点
    static let rules = #"[{"trigger":{"url-filter":"douyin\\.com/passport/web/logout"},"action":{"type":"block"}}]"#

    @MainActor private static var list: WKContentRuleList?
    @MainActor private static var waiting: [WeakController] = []
    private final class WeakController { weak var value: WKUserContentController?; init(_ v: WKUserContentController) { value = v } }

    /// App 启动就编译（有缓存时几毫秒），后台网页开页前基本已就绪
    @MainActor static func prepare() {
        guard list == nil else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { compiled, error in
            Task { @MainActor in
                guard let compiled else {
                    DYLiveModel.log("DDSESSION logout-block compile failed \(error?.localizedDescription ?? "-")")
                    return
                }
                list = compiled
                let pending = waiting.compactMap(\.value)
                waiting = []
                pending.forEach { $0.add(compiled) }
                DYLiveModel.log("DDSESSION logout-block ready late=\(pending.count)")
            }
        }
    }

    /// 后台网页的配置里挂上拦截；规则还没编译完就记下来，编译完补挂
    @MainActor static func install(in cfg: WKWebViewConfiguration) {
        if let list { cfg.userContentController.add(list); return }
        waiting.append(WeakController(cfg.userContentController))
        prepare()
    }
}

@MainActor
final class DYSessionWatch: NSObject, WKHTTPCookieStoreObserver {
    static let shared = DYSessionWatch()
    private var last: String??
    private var started = false
    /// App 自己在退出 / 切换账号 / 登录页里：这时 sessionid 消失是预期内的，不弹
    var suppressed = 0
    var loginScreenOpen = false

    func start() {
        guard !started else { return }
        started = true
        WKWebsiteDataStore.default().httpCookieStore.add(self)
        Task {
            let initial = await DYLoginState.sessionValue()
            last = .some(initial)
            // 冷启动时 sessionid 已经不在（进程被杀前 WebKit 没把它留住）：基线直接是 nil，
            // 后面的 isLoss 永远不成立，Keychain 快照也就没人去用。记录里还有当前账号时在这里自愈一次。
            if Self.shouldRestoreAtLaunch(session: initial, hasCurrentAccount: DYAccountStore.shared.currentID != nil) {
                DYLiveModel.log("DDSESSION launch without sessionid → try keychain restore")
                if await DYAccountStore.shared.restoreCurrentIfPossible() {
                    last = .some(await DYLoginState.sessionValue())
                    DYNativeCookies.invalidate()
                    DYAccountStore.sessionDidChange()
                    DouyinBridge.primary?.reload()
                    DYLiveModel.log("DDSESSION restored at launch, no prompt")
                }
            }
        }
    }

    /// 启动时：没有登录 cookie，但本机记着当前账号（没主动退出过）→ 该用快照恢复
    nonisolated static func shouldRestoreAtLaunch(session: String?, hasCurrentAccount: Bool) -> Bool {
        session == nil && hasCurrentAccount
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in await self.check() }
    }

    private func check() async {
        let now = await DYLoginState.sessionValue()
        defer { last = .some(now) }
        guard case .some(let before) = last else { return }
        if Self.isLoss(before: before, now: now, suppressed: suppressed > 0 || loginScreenOpen) {
            DYLiveModel.log("DDSESSION lost sessionid (not by app) → try keychain restore")
            // 本机还存着这个账号的登录快照时先用它自愈一次；抖音自己把凭据作废了就恢复不了，
            // 只有这种情况才弹「重新登录」。冷却在 DYAccountStore 里，不会反复拉扯。
            Task { @MainActor in
                let restored = await DYAccountStore.shared.restoreCurrentIfPossible()
                if restored {
                    DYLiveModel.log("DDSESSION restored from keychain, no prompt")
                    self.last = .some(await DYLoginState.sessionValue())
                } else {
                    NotificationCenter.default.post(name: .dySessionLost, object: nil)
                }
            }
        } else if (before == nil) != (now == nil) {
            DYLiveModel.log("DDSESSION sessionid \(now == nil ? "gone" : "present") suppressed=\(suppressed > 0 || loginScreenOpen)")
        }
    }

    /// 只有「原来有登录、现在没了、又不是 App 自己做的」才算登录被弄丢
    nonisolated static func isLoss(before: String?, now: String?, suppressed: Bool) -> Bool {
        before != nil && now == nil && !suppressed
    }

    // MARK: - 抖音作废登录（本机 cookie 还在，服务端已不认）

    enum RevokeSource: String { case messages, profile }

    /// 已确认被作废的那份 sessionid，只放内存；换了新登录自然不再匹配
    private var revokedSession: String?
    private var promptPending = false
    private var probing = false
    private var lastProbe = Date.distantPast
    private var lastHealthy: Date?
    private var writes: [(name: String, at: Date)] = []

    /// 核对没有结论（断网、超时、滑块）时，隔这么久才再核对一次
    nonisolated static let probeCooldown: TimeInterval = 60

    /// 私信和个人资料两个接口都明确说未登录、期间登录没换过、也不是 App 自己在登录 / 切换，才算被作废
    nonisolated static func isRevoked(messagesLoggedOut: Bool, profileLoggedOut: Bool,
                                      before: String?, now: String?, suppressed: Bool) -> Bool {
        messagesLoggedOut && profileLoggedOut && before != nil && before == now && !suppressed
    }

    /// 接口正常返回：记下时间；之前若判过作废也一并撤销
    func noteHealthy() {
        lastHealthy = Date()
        revokedSession = nil
        promptPending = false
    }

    /// 记最近几次写操作的名字和时间，登录被作废时写进日志，用来对照先后
    func noteWrite(_ name: String) {
        writes.append((name, Date()))
        if writes.count > 8 { writes.removeFirst(writes.count - 8) }
    }

    /// 当前这份登录是否已确认被作废
    func currentIsRevoked() async -> Bool {
        guard let revokedSession else { return false }
        return await DYLoginState.sessionValue() == revokedSession
    }

    /// 同一份登录只提示一次：谁先取到谁提示
    func claimPrompt() -> Bool {
        defer { promptPending = false }
        return promptPending
    }

    /// 一个接口说未登录后，用另一个接口再核对一次。返回 true = 这次刚确认被作废。
    @discardableResult
    func confirmRevoked(source: RevokeSource, notify: Bool = true) async -> Bool {
        guard !probing, suppressed == 0, !loginScreenOpen,
              Date().timeIntervalSince(lastProbe) >= Self.probeCooldown else { return false }
        probing = true
        defer { probing = false }
        guard let before = await DYLoginState.sessionValue(), before != revokedSession else { return false }
        lastProbe = Date()
        let other: Bool
        switch source {
        case .messages: other = await Self.profileSaysLoggedOut()
        case .profile: other = await Self.messagesSayLoggedOut()
        }
        let now = await DYLoginState.sessionValue()
        guard Self.isRevoked(messagesLoggedOut: source == .messages || other,
                             profileLoggedOut: source == .profile || other,
                             before: before, now: now, suppressed: suppressed > 0 || loginScreenOpen) else {
            DYLiveModel.log("DDSESSION revoke check src=\(source.rawValue) other=\(other) → not confirmed")
            return false
        }
        revokedSession = before
        promptPending = true
        let at = Date()
        let healthy = lastHealthy.map { "\(Int(at.timeIntervalSince($0)))s" } ?? "-"
        let recent = writes.map { "\($0.name)@\(Int(at.timeIntervalSince($0.at)))s" }.joined(separator: ",")
        DYLiveModel.log("DDSESSION revoked by server (cookie present) src=\(source.rawValue) lastOK=\(healthy) writes=\(recent.isEmpty ? "-" : recent)")
        if notify { NotificationCenter.default.post(name: .dySessionLost, object: DYSessionLostAlert.revoked) }
        return true
    }

    private static func profileSaysLoggedOut() async -> Bool {
        guard let bridge = DouyinBridge.primary else { return false }
        do { _ = try await bridge.selfProfile(); return false } catch { return DYCommentRecoveryScreen.saysLoggedOut(error) }
    }

    private static func messagesSayLoggedOut() async -> Bool {
        do { _ = try await DYNativeIM.shared.loadConversations(maxPages: 1); return false } catch {
            if case DYIMError.noLogin = error { return true }
            return false
        }
    }
}

extension Notification.Name {
    /// 抖音登录不能用了：本机 cookie 被清掉，或被抖音作废（object 为 DYSessionLostAlert.revoked）
    static let dySessionLost = Notification.Name("douduo.sessionLost")
}

/// 根界面挂一次：登录丢了弹提示，可直接去登录
struct DYSessionLostAlert: ViewModifier {
    static let revoked = "revoked"
    var onRelogin: () -> Void
    @State private var show = false
    @State private var byServer = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .dySessionLost)) { note in
                let revoked = note.object as? String == Self.revoked
                Task { @MainActor in await present(revoked: revoked) }
            }
            .alert("抖音登录已失效", isPresented: $show) {
                Button("重新登录") { onRelogin() }
                Button("稍后", role: .cancel) {}
            } message: {
                Text(byServer
                     ? "抖音那边已经不认这次登录了，评论、私信、关注要重新登录后才能用。未发出的评论草稿还在。"
                     : "本机的抖音登录被清掉了，评论、私信、关注要重新登录后才能用。未发出的评论草稿还在。")
            }
    }

    /// 上面盖着别的页面时根界面弹不出来，等它关掉再弹；等的期间已经重新登录就不弹了
    @MainActor private func present(revoked: Bool) async {
        while Self.covered { try? await Task.sleep(for: .seconds(1)) }
        if revoked {
            guard await DYSessionWatch.shared.currentIsRevoked(), DYSessionWatch.shared.claimPrompt() else { return }
        } else {
            guard !(await DYLoginState.hasSession()) else { return }
        }
        byServer = revoked
        show = true
    }

    @MainActor private static var covered: Bool {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow)?.rootViewController?.presentedViewController != nil
    }
}
