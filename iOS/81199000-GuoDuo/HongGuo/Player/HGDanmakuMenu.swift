import SwiftUI
import UIKit

/// 能点的弹幕层：横着飘的、气泡、触控板上的都算
@MainActor protocol DYDanmakuTappable: UIView {
    func danmaku(at p: CGPoint) -> DYDanmaku?
    /// 停住一条，回它现在的位置（本视图坐标）；传 nil 放开
    @discardableResult func hold(_ id: String?) -> CGRect?
}

/// 点了「不喜欢」或举报过的弹幕，以后不再出
enum HGDanmakuHidden {
    private static let key = "hg.danmaku.hidden.v1"
    static var all: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func add(_ id: String) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(Array(list.suffix(1000)), forKey: key)
    }
}

/// 点弹幕弹出的菜单：点赞 / 回复 / 加一 / 不喜欢 / 更多（复制、举报），跟官方 App 一致
@MainActor @Observable final class HGDanmakuMenuModel {
    private(set) var item: DYDanmaku?
    /// 弹幕和手指在窗口里的位置
    private(set) var rect = CGRect.zero
    private(set) var touchX: CGFloat = 0
    private(set) var liked = Set<String>()
    var replyTo: DYDanmaku?
    var moreFor: DYDanmaku?
    var reportFor: DYDanmaku?
    var draft = ""
    @ObservationIgnored private weak var target: (any DYDanmakuTappable)?
    @ObservationIgnored private var probed: (item: DYDanmaku, target: any DYDanmakuTappable, x: CGFloat)?
    @ObservationIgnored private var closeTask: Task<Void, Never>?
    @ObservationIgnored private var busy = Set<String>()

    static let reasons: [(id: Int, name: String)] = [
        (59, "侵害未成年人"), (50, "垃圾广告"), (51, "涉黄低俗"), (52, "攻击谩骂"), (53, "违法有害"),
        (54, "不实信息"), (55, "恶意催更"), (56, "恶意灌水"), (57, "恶意剧透"), (58, "其他问题"),
    ]

    /// 手指刚落下就记住碰到哪条：单击要等双击判定，等完弹幕已经飘走一截
    func touch(_ p: CGPoint, in view: UIView, carry: DYDanmakuCarry) {
        probed = carry.tappables.lazy.compactMap { t in
            guard t.window != nil, t.window === view.window else { return nil }
            return t.danmaku(at: t.convert(p, from: view)).map { ($0, t, view.convert(p, to: nil).x) }
        }.first
    }

    /// 单击：点中弹幕就开菜单，菜单开着点别处就收起。返回 true = 这一下已经用掉，不再暂停
    func tap() -> Bool {
        let hit = probed
        probed = nil
        let wasOpen = item != nil
        close()
        guard let hit, let r = hit.target.hold(hit.item.id) else { return wasOpen }
        target = hit.target
        rect = hit.target.convert(r, to: nil)
        touchX = hit.x
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.15)) { item = hit.item }
        closeSoon(6)
        return true
    }

    func close() {
        closeTask?.cancel(); closeTask = nil
        target?.hold(nil); target = nil
        if item != nil { withAnimation(.easeOut(duration: 0.15)) { item = nil } }
    }

    private func closeSoon(_ seconds: Double) {
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.close() }
        }
    }

    // MARK: 动作

    typealias Flash = (String) -> Void

    private func signedIn(_ flash: Flash) async -> Bool {
        if HGLibrary.shared.accountID != nil { return true }
        if (try? await HGAPI.accountStatus())?.signedIn == true { return true }
        flash("登录红果账号后才能操作弹幕（我的 → 登录）")
        return false
    }

    /// 同一条的同一个动作没回来之前不重复发
    private func run(_ key: String, _ flash: @escaping Flash, _ work: @escaping () async throws -> Void, failed: @escaping () -> Void = {}) {
        guard busy.insert(key).inserted else { return }
        Task {
            defer { busy.remove(key) }
            guard await signedIn(flash) else { failed(); return }
            do { try await work() } catch {
                HGTrace.log("弹幕操作失败 \(key.prefix(8))：\(error.localizedDescription)")
                failed(); flash(error.localizedDescription)
            }
        }
    }

    func like(_ d: DYDanmaku, _ s: HGPlaybackSession, _ flash: @escaping Flash) {
        guard let cid = d.cid, !busy.contains("like-\(cid)") else { return }
        let on = !liked.contains(cid), sid = s.series.series_id, vid = s.episode.vid
        if on { liked.insert(cid) } else { liked.remove(cid) }
        closeSoon(0.8)
        run("like-\(cid)", flash) {
            try await HGAPI.danmakuAct("like", on: on, danmaku: d, series: sid, vid: vid)
        } failed: { [weak self] in
            if on { self?.liked.remove(cid) } else { self?.liked.insert(cid) }
        }
    }

    func addOne(_ d: DYDanmaku, _ s: HGPlaybackSession, _ flash: @escaping Flash) {
        guard let cid = d.cid else { return }
        close()
        let sid = s.series.series_id, vid = s.episode.vid, at = Int(s.position * 1000)
        run("addone-\(cid)", flash) {
            let r = try await HGAPI.postDanmaku(series: sid, vid: vid, text: d.text, offsetMs: at, addOneParent: cid)
            Self.showMine(d.text, id: r.commentId, vid: vid, in: s)
            flash("已加一")
            // 弹幕已经发出去了，给原弹幕记数失败不算加一失败
            do { try await HGAPI.danmakuAct("addOne", danmaku: d, series: sid, vid: vid, extra: ["mineId": r.commentId ?? ""]) }
            catch { HGTrace.log("弹幕加一记数失败：\(error.localizedDescription)") }
        }
    }

    func dislike(_ d: DYDanmaku, _ s: HGPlaybackSession, _ flash: @escaping Flash) {
        guard let cid = d.cid else { return }
        close()
        let sid = s.series.series_id, vid = s.episode.vid
        run("dislike-\(cid)", flash) {
            try await HGAPI.danmakuAct("dislike", danmaku: d, series: sid, vid: vid)
            Self.hide(cid, in: s)
            flash("这条弹幕不再显示")
        }
    }

    func report(_ d: DYDanmaku, reason: (id: Int, name: String), _ s: HGPlaybackSession, _ flash: @escaping Flash) {
        guard let cid = d.cid else { return }
        let sid = s.series.series_id, vid = s.episode.vid
        run("report-\(cid)", flash) {
            try await HGAPI.danmakuAct("report", danmaku: d, series: sid, vid: vid, extra: ["reasonId": reason.id, "reason": reason.name])
            Self.hide(cid, in: s)
            flash("已举报，这条弹幕不再显示")
        }
    }

    func reply(_ d: DYDanmaku, _ s: HGPlaybackSession, _ flash: @escaping Flash) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cid = d.cid, !text.isEmpty else { return }
        guard text.count <= 100 else { flash("回复最多 100 字"); return }
        let sid = s.series.series_id, vid = s.episode.vid, at = Int(s.position * 1000)
        run("reply-\(cid)", flash) { [weak self] in
            try await HGAPI.danmakuAct("reply", danmaku: d, series: sid, vid: vid,
                                       extra: ["text": text, "offsetMs": at, "userId": d.uid ?? ""])
            self?.draft = ""
            Self.showMine(text, id: nil, vid: vid, in: s)
            flash("已回复")
        }
    }

    /// 自己发的马上在屏上出一次
    static func showMine(_ text: String, id: String?, vid: String, in s: HGPlaybackSession) {
        guard s.episode.vid == vid else { return }
        let mine = DYDanmaku(id: "mine-\(Int(Date().timeIntervalSince1970 * 1000))", text: text, offset: s.position + 0.3,
                             cid: id.flatMap { $0.isEmpty ? nil : $0 }, mine: true)
        s.danmaku = DYDanmaku.merged(s.danmaku, [mine])
    }

    private static func hide(_ cid: String, in s: HGPlaybackSession) {
        HGDanmakuHidden.add(cid)
        s.danmaku.removeAll { $0.cid == cid }
        s.danmakuCarry.tappables.forEach { ($0 as? DYDanmakuEngineView)?.drop(cid); ($0 as? HGSideDanmakuView)?.drop(cid) }
    }
}

struct HGDanmakuMenuHost: ViewModifier {
    @Bindable var menu: HGDanmakuMenuModel
    let session: HGPlaybackSession
    let flash: (String) -> Void

    func body(content: Content) -> some View {
        content
            .overlay { bubble }
            .onChange(of: session.index) { _, _ in menu.close() }
            .onDisappear { menu.close() }
            .alert("回复弹幕", isPresented: shown(\.replyTo), presenting: menu.replyTo) { d in
                TextField("说点什么", text: $menu.draft).accessibilityIdentifier("hg.danmaku.reply.field")
                Button("取消", role: .cancel) {}
                Button("发送") { menu.reply(d, session, flash) }
            } message: { Text($0.text) }
            .confirmationDialog("弹幕", isPresented: shown(\.moreFor), titleVisibility: .hidden, presenting: menu.moreFor) { d in
                Button("复制") { UIPasteboard.general.string = d.text; flash("已复制") }
                Button("举报", role: .destructive) {
                    // 等这个面板收完再出下一个，否则弹不出来
                    Task { try? await Task.sleep(for: .milliseconds(400)); menu.reportFor = d }
                }
            } message: { Text($0.text) }
            .confirmationDialog("举报这条弹幕", isPresented: shown(\.reportFor), titleVisibility: .visible, presenting: menu.reportFor) { d in
                ForEach(HGDanmakuMenuModel.reasons, id: \.id) { r in
                    Button(r.name) { menu.report(d, reason: r, session, flash) }
                }
            }
    }

    private func shown(_ key: ReferenceWritableKeyPath<HGDanmakuMenuModel, DYDanmaku?>) -> Binding<Bool> {
        Binding(get: { menu[keyPath: key] != nil }, set: { if !$0 { menu[keyPath: key] = nil } })
    }

    private static let size = CGSize(width: 296, height: 62)

    private var bubble: some View {
        GeometryReader { g in
            if let d = menu.item {
                let origin = g.frame(in: .global).origin
                let r = menu.rect.offsetBy(dx: -origin.x, dy: -origin.y), size = Self.size
                let x = max(10, min(g.size.width - size.width - 10, menu.touchX - origin.x - size.width / 2))
                // 弹幕在上半屏菜单放下面，在下半屏放上面
                let below = r.midY < g.size.height * 0.5
                let y = below ? r.maxY + 9 : r.minY - size.height - 9
                let arrow = max(18, min(size.width - 18, menu.touchX - origin.x - x))
                buttons(d)
                    .frame(width: size.width, height: size.height)
                    .background { HGDanmakuMenuShape(arrowX: arrow, up: below).fill(Color(white: 0.27).opacity(0.97)) }
                    .offset(x: x, y: y)
                    .transition(.opacity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("hg.danmaku.menu")
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in menu.close() }
    }

    private func buttons(_ d: DYDanmaku) -> some View {
        let on = d.cid.map { menu.liked.contains($0) } ?? false
        let likes = d.likes + (on ? 1 : 0)
        return HStack(spacing: 0) {
            key(on ? "heart.fill" : "heart", likes > 0 ? "点赞 \(HGDanmakuMenuHost.short(likes))" : "点赞", "like", tint: on ? HGTheme.accent : .white) { menu.like(d, session, flash) }
            key("bubble.left", "回复", "reply") { menu.close(); menu.draft = ""; menu.replyTo = d }
            key("plus.bubble", "加一", "addone") { menu.addOne(d, session, flash) }
            key("heart.slash", "不喜欢", "dislike") { menu.dislike(d, session, flash) }
            key("ellipsis", "更多", "more") { menu.close(); menu.moreFor = d }
        }
        .padding(.horizontal, 6)
    }

    private static func short(_ n: Int) -> String { n >= 10000 ? String(format: "%.1f万", Double(n) / 10000) : "\(n)" }

    private func key(_ icon: String, _ title: String, _ id: String, tint: Color = .white, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 19)).foregroundStyle(tint).frame(height: 22)
                Text(title).font(.system(size: 12)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hg.danmaku.menu.\(id)")
    }
}

/// 圆角块加一个指着弹幕的小三角
private struct HGDanmakuMenuShape: Shape {
    let arrowX: CGFloat
    let up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: 14, style: .continuous)
        let base = up ? r.minY + 0.5 : r.maxY - 0.5, tip = up ? r.minY - 7 : r.maxY + 7
        var t = Path()
        t.move(to: CGPoint(x: arrowX - 8, y: base)); t.addLine(to: CGPoint(x: arrowX, y: tip)); t.addLine(to: CGPoint(x: arrowX + 8, y: base)); t.closeSubpath()
        p = p.union(t)
        return p
    }
}
