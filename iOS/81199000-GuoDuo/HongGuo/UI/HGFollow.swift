import SwiftUI
import Observation

/// 关注状态：详情页作者、演职员、个人主页共用一份，在哪点了其他地方一起变
@MainActor @Observable
final class HGFollowStore {
    static let shared = HGFollowStore()
    private var states: [String: Bool] = [:]
    func isFollowed(_ id: String) -> Bool { states[id] ?? false }
    func set(_ id: String, _ on: Bool) { if states[id] != on { states[id] = on } }
    /// 用户点关注 / 换号都算一次改动：改动前发出去的查询，回来就作废
    @ObservationIgnored private var edits = 0
    func edit(_ id: String, _ on: Bool) { edits += 1; set(id, on) }
    /// 换号 / 退出：上个账号的关注不能留着
    func clear() { edits += 1; states = [:] }

    /// 逐个用个人资料接口核对关注状态（演职员列表给的不准），4 个一批
    func verify(_ people: [(id: String, listed: Bool?)]) async {
        var rest = people[...]
        while !rest.isEmpty, !Task.isCancelled {
            let batch = rest.prefix(4); rest = rest.dropFirst(4)
            let mark = edits
            await withTaskGroup(of: (String, Bool?, Bool?).self) { g in
                for p in batch { g.addTask { (p.id, p.listed, (try? await HGAPI.authorProfile(p.id))?.followed) } }
                for await (id, listed, real) in g {
                    HGTrace.log("author 核对 \(id) 列表=\(listed.map { "\($0)" } ?? "无") 资料=\(real.map { "\($0)" } ?? "无")")
                    if let real, mark == edits { set(id, real) }
                }
            }
        }
    }
}

/// 关注按钮：没登录先弹登录，取消关注要确认，失败弹原因
struct HGFollowButton: View {
    enum Size { case small, row, large }
    let id: String
    let name: String
    var size: Size = .row
    /// 登录完回来（刷新真实关注状态）
    var onLogin: () -> Void = {}
    @State private var store = HGFollowStore.shared
    @State private var busy = false
    @State private var showLogin = false
    @State private var confirm = false
    @State private var note: String?

    var body: some View {
        let on = store.isFollowed(id)
        Button { Task { await tap() } } label: {
            Text(on ? "已关注" : size == .small ? "+ 关注" : "关注")
                .font(size == .large ? .subheadline.weight(.semibold) : size == .row ? .caption.weight(.semibold) : .caption2.weight(.semibold))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, size == .large ? 18 : size == .row ? 12 : 7)
                .padding(.vertical, size == .large ? 8 : size == .row ? 6 : 3)
                .background(on ? HGTheme.surfaceHigh : HGTheme.accent, in: Capsule())
                .foregroundStyle(on ? HGTheme.textSecondary : .white)
                .opacity(busy ? 0.5 : 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(busy)
        .accessibilityLabel(on ? "已关注\(name)" : "关注\(name)")
        .accessibilityIdentifier("hg.follow")
        .sheet(isPresented: $showLogin, onDismiss: onLogin) {
            HGLoginSheet { showLogin = false }.presentationDetents([.large])
        }
        .confirmationDialog("不再关注「\(name)」？", isPresented: $confirm, titleVisibility: .visible) {
            Button("取消关注", role: .destructive) { Task { await apply(false) } }
            Button("再想想", role: .cancel) {}
        }
        .alert(note ?? "", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("好") {} }
    }

    private func tap() async {
        guard !busy else { return }
        guard (try? await HGAPI.accountStatus())?.signedIn == true else { showLogin = true; return }
        if store.isFollowed(id) { confirm = true } else { await apply(true) }
    }

    private func apply(_ on: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let r = try await HGAPI.followAuthor(id, follow: on)
            guard r.signedIn else { showLogin = true; return }
            store.edit(id, on)
            HGTrace.log("author follow \(on ? "+" : "-") confirmed=\(r.confirmed ?? false)")
        } catch {
            note = error.localizedDescription
            HGTrace.log("author follow \(on ? "+" : "-") 失败 build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") hot=\(HGCoreUpdater.activeVersion)：\(error.localizedDescription)")
        }
    }
}
