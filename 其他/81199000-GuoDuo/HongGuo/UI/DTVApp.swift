// 电视模块（TVKit）在果多里的接线：名字、存储位置、账号署名、「正在播」卡片、扫码登录电视、投到电视。
// TVKit 目录由 oneduo-tvkit 同步，不在这里改；存储键和钥匙串服务名不能动，否则连过的电视会丢。
import SwiftUI

enum DTVApp {
    static let name = "果多"
    static let adbName = "guoduo"
    static let package = DTVPackage.guoduo
    /// 官网清单从没读到过时的兜底
    static let packages = [DTVPackage.guoduo]
    static let bonjour = "_guoduo._tcp."
    static let keychainService = "me.rrmm.hongguo.core"
    static let tokenService = "me.rrmm.hongguo.core"
    static func tokenAccount(_ id: String) -> String { "tv.token." + id }
    static let devicesKey = "hg.tvremote.devices.v1"
    static let connectedKey = "hg.tvremote.connected.v1"
    static func key(_ k: String) -> String { "hg." + k }

    /// 2.0 及以前的列表里只有连上过的电视，没设密码的不一定有令牌：升级时都记成连过，「投到电视」才认得。只做一次
    static func migrate() {
        let u = UserDefaults.standard
        guard u.object(forKey: connectedKey) == nil, let d = u.data(forKey: devicesKey),
              let old = try? JSONDecoder().decode([DTVPaired].self, from: d) else { return }
        u.set(old.map(\.id), forKey: connectedKey)
    }

    static let remoteSubtitle = "控制整个电视，看果多 TV 在播什么，接到手机继续看"
    static let idleText = "电视现在没在播剧。手机上看剧时点「更多 → 投到电视」就能接到电视上。"
    static let nextTitle = "下一集"
    static let controls: [DTVControl] = [.rewind, .toggle, .forward, .next]
    static let scanHint: String? = "遥控码：电视首页右上角「手机遥控」\n登录码：电视的登录页，扫完用手机账号直接登录电视"
    static let wallpaperHandoff = false
    /// 能不能在 App 里直接打开抖音作品
    static let playsDouyin = false

    static let accountFrom = "hongguo"
    static let accountName = "红果"
    @MainActor static func plazaAuthor() async -> DTVPlazaAuthor? {
        guard let i = try? await HGAPI.accountInfo(), i.signedIn, let n = i.name, !n.isEmpty else { return nil }
        return DTVPlazaAuthor(name: n, from: accountFrom, avatar: await DTVPlazaAuthor.face(i.avatar))
    }

    static func log(_ s: String) { HGTrace.log(s) }
    static func image(_ url: URL) async -> UIImage? { await HGImageCache.shared.image(url) }
    @MainActor static func keepAwake(_ key: String, _ on: Bool) { HGScreenAwake.set(key, on) }
}

enum DTVTheme {
    static let accent = HGTheme.accent
    static let textPrimary = HGTheme.textPrimary
    static let textSecondary = HGTheme.textSecondary
    static let textTertiary = HGTheme.textTertiary
    static let surface = HGTheme.surface
    static let surfaceHigh = HGTheme.surfaceHigh
    static let groupedBackground = HGTheme.groupedBackground
    static let toggleOn = HGTheme.toggleOn
    static let settingBlue = HGTheme.settingBlue
    static let settingGray = HGTheme.settingGray
    static let settingGreen = HGTheme.settingGreen
    static let radius = HGTheme.radius
    static let radiusSmall = HGTheme.radiusSmall
}

typealias HGSettingRow = DTVSettingRow

/// 果多不放抖音作品
struct DTVWorkHost: ViewModifier {
    @Binding var id: String?
    func body(content: Content) -> some View { content }
}

// MARK: - 正在播

/// 电视 → 手机：读电视进度、暂停电视，手机从同一集同一秒接着放
@MainActor @Observable final class DTVActions {
    var pulling = false
    var note: String?
    var playing: HGPlayerRequest?

    func pull(_ s: DTVStatus, from client: DTVClient) async {
        pulling = true; defer { pulling = false }
        do {
            let now = (try? await client.status()) ?? s
            guard let id = now.id, !id.isEmpty else { note = "电视现在没在播剧"; return }
            let number = now.episode ?? 0
            let d = try await HGAPI.detail(id)
            guard !d.episodes.isEmpty,
                  let i = d.episodes.firstIndex(where: { $0.number == number }) ?? (number > 0 ? min(number - 1, d.episodes.count - 1) : nil) else {
                note = "手机上找不到这一集"; return
            }
            try? await client.control("pause", version: now.version)
            let series = HGSeries(series_id: id, series_title: d.series_title, cover: d.cover ?? now.cover,
                                  episode_count: d.episodes.count, description: d.description)
            playing = HGPlayerRequest(series: series, episodes: d.episodes, index: i, startAt: (now.position ?? 0) / 1000)
        } catch { note = error.localizedDescription }
    }
}

struct DTVActionsHost: ViewModifier {
    @Bindable var actions: DTVActions
    func body(content: Content) -> some View {
        content
            .hgPresentsPlayer($actions.playing)
            .alert(actions.note ?? "", isPresented: Binding(get: { actions.note != nil }, set: { if !$0 { actions.note = nil } })) { Button("好") {} }
    }
}

struct DTVNowCard: View {
    let status: DTVStatus
    let client: DTVClient
    let actions: DTVActions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HGCachedImage(url: status.cover.flatMap { $0.isEmpty ? nil : URL(string: $0) }) { Rectangle().fill(HGTheme.surfaceHigh) }
                    .frame(width: 54, height: 72).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.paused == true ? "电视已暂停" : "电视正在播").font(.caption).foregroundStyle(HGTheme.textTertiary)
                    Text(status.title ?? "").font(.headline).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                    Text(["第 \(status.episode ?? 0) 集", status.progressText].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.monospacedDigit()).foregroundStyle(HGTheme.textSecondary)
                }
                Spacer(minLength: 0)
            }
            if let d = status.duration, d > 0 {
                ProgressView(value: min(max(status.position ?? 0, 0), d), total: d).tint(HGTheme.accent)
            }
            Button { Task { await actions.pull(status, from: client) } } label: {
                Label(actions.pulling ? "正在接过来…" : "接到手机继续看", systemImage: "iphone.and.arrow.forward")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    .background(HGTheme.accent, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(.white)
            }
            .buttonStyle(.plain).disabled(actions.pulling)
            .accessibilityIdentifier("tvnow.pull")
        }
    }
}

// MARK: - 播放页：投到电视

enum DTVHandoff {
    /// 电视开播同一集，等它起播后跳到手机的进度
    @MainActor static func send(series: HGSeries, index: Int, seconds: Double, to tv: DTVPaired) async -> String {
        let client = DTVFinder().client(tv)
        do {
            _ = try await client.call("/api/play", body: ["id": series.id, "index": index, "cover": series.cover ?? ""], timeout: 15)
            var ready: DTVStatus?
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(400))
                if let s = try? await client.status(), s.id == series.id, s.loading != true, (s.duration ?? 0) > 0 { ready = s; break }
            }
            guard let ready else { return "电视起播超时，已开始播这一集，进度没能接上" }
            if seconds > 3 {
                var body: [String: Any] = ["action": "seek", "position": Int(seconds * 1000)]
                if let v = ready.version { body["version"] = v }
                _ = try await client.call("/api/control", body: body)
            }
            return "已投到 \(tv.name)，从 \(Int(seconds) / 60):\(String(format: "%02d", Int(seconds) % 60)) 接着播"
        } catch { return error.localizedDescription }
    }
}

// MARK: - 扫码登录电视

/// 扫到红果登录码 → 确认后登录电视；其它内容当遥控地址
struct DTVScanHost: ViewModifier {
    @Binding var text: String?
    let connect: (String) -> Void
    @State private var ticket: HGTVLoginTicket?
    @State private var note: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: text, initial: true) { _, t in
                guard let t else { return }
                text = nil
                Task {
                    guard await HGAPI.isLoginQR(t) else { connect(t); return }
                    do { ticket = try await HGAPI.tvLoginScan(t) } catch { note = error.localizedDescription }
                }
            }
            .sheet(item: $ticket) { t in
                HGTVLoginConfirmSheet(ticket: t) { result in ticket = nil; note = result }
                    .presentationDetents([.height(330)])
            }
            .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("好") {} }
    }
}

/// 扫到电视登录码后：「用这个账号登录电视？」确认（红果官方扫码登录同一流程）
private struct HGTVLoginConfirmSheet: View {
    let ticket: HGTVLoginTicket
    let done: (String?) -> Void
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tv.and.mediabox").font(.system(size: 40)).foregroundStyle(HGTheme.textPrimary).padding(.top, 26)
            Text("登录电视上的果多 TV").font(.title3.weight(.bold)).foregroundStyle(HGTheme.textPrimary)
            Text("用手机这个红果账号登录「\(ticket.title)」。登录后电视有自己的会话，手机不受影响。")
                .font(.subheadline).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            if let error { Text(error).font(.footnote).foregroundStyle(HGTheme.accent) }
            HStack(spacing: 12) {
                Button { done(nil) } label: {
                    Text("取消").frame(maxWidth: .infinity, minHeight: 46)
                        .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(HGTheme.textPrimary)
                }
                Button { Task { await confirm() } } label: {
                    Group { if busy { ProgressView().tint(HGTheme.background) } else { Text("确认登录").fontWeight(.semibold) } }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(HGTheme.textPrimary, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(HGTheme.background)
                }
                .disabled(busy)
                .accessibilityIdentifier("hg.tvlogin.confirm")
            }
            .buttonStyle(.plain).padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HGTheme.surface)
    }

    private func confirm() async {
        busy = true; defer { busy = false }
        do { try await HGAPI.tvLoginConfirm(ticket); done("电视已登录，稍等几秒电视会自动进入首页") }
        catch { self.error = error.localizedDescription }
    }
}
