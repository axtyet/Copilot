// 原生开关：陌生人会话列表与新私信横幅改走原生私信接口（只读）。
import Foundation
import UIKit

@MainActor
enum DYNativeStrangers {
    /// 陌生人会话 → 列表行（失败返回 nil，由调用方退回网页面板）
    static func rows() async -> [DYConversationRow]? {
        guard let bridge = DouyinBridge.primary else { return nil }
        let list: [DYIMStranger]
        do { list = try await DYNativeIM.shared.strangerConversations().items } catch {
            DYLiveModel.log("DDSTRANGER native fail \(error) fallback=web")
            return nil
        }
        let users = await DYNativeIM.shared.users(list.map { ($0.peerUID, $0.peerSec) }, bridge: bridge)
        return list.map { s in
            let u = users[String(s.peerUID)]
            let sec = s.last.map { Double($0.createdMS) / 1000 }
            var row = DYConversationRow(
                id: "conversation:" + s.id, name: u?.name ?? "抖音用户", avatar: u?.avatar,
                preview: s.last?.preview ?? "", time: sec.map(DYNativeConversationSync.timeLabel) ?? "",
                badge: s.unread > 0 ? (s.unread > 99 ? "99+" : String(s.unread)) : "",
                index: "0", stranger: true, kind: 1, sec: s.peerSec.isEmpty ? u?.sec : s.peerSec)
            row.observedAt = Date().timeIntervalSince1970
            row.lastMessageTime = sec
            row.lastMessageID = s.last.map(\.id)
            return row
        }.sorted(by: DYConversationRow.byTimeDesc)
    }
}

/// 新私信横幅（原生）：比对两次原生会话同步之间「别人发来的最后一条」有没有变新，变了就弹横幅。
/// 只看原生列表数据，不碰网页 DOM；节奏跟着会话同步走（约 20 秒一轮），比网页监听慢。
@MainActor
enum DYNativeDMBanner {
    private static var seen: [String: UInt64] = [:]
    private static var scope = ""

    /// senders：会话行 id → 最后一条消息的发送者 uid（自己发的不弹）
    static func observe(_ rows: [DYConversationRow], senders: [String: UInt64], account: String) {
        guard DYNativeSwitch.dmBanner.on else { seen = [:]; return }
        let latest = Dictionary(rows.compactMap { r -> (String, UInt64)? in
            guard let id = r.lastMessageID, let n = UInt64(id), n > 0 else { return nil }
            return (r.id, n)
        }, uniquingKeysWith: { a, b in max(a, b) })
        defer { seen = latest; scope = account }
        // 第一轮只记基线；换账号也重新记
        guard scope == account, !seen.isEmpty else { return }
        let me = DYNativeIM.shared.selfUID
        let fresh = rows.filter { r in
            guard let n = latest[r.id], n > (seen[r.id] ?? 0), r.muted != true, !r.badge.isEmpty else { return false }
            return senders[r.id] != me
        }
        guard let first = fresh.first else { return }
        let shown = DYDMBannerCenter.shared.noteIncoming(generation: DYMessageCache.shared.scopeGeneration,
            epoch: DYChatWebSession.shared.navigationEpoch, aliasOnly: false,
            kind: first.kind ?? 1, name: first.name, avatar: first.avatar ?? "")
        DYLiveModel.log("DDDM native-banner new=\(fresh.count) shown=\(shown)")
    }
}
