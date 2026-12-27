import Foundation

/// Which subscription troubles the person has seen. The Settings tab's red
/// badge counts only the others: once Settings was open it goes away, and
/// comes back for a new trouble or another kind of it. The count on the
/// Subscriptions row (AppModel.subscriptionTroubles) stays while the trouble
/// is there.
enum SubscriptionTroubles {
    /// UserDefaults key: the troubles seen, "kind:subscription".
    static let key = "linker.subs.seenTroubles"

    private static let alerts: Set<String> = ["expired", "exhausted", "expiring", "low"]

    /// What is wrong with s, as the desktop's dot in the sidebar
    /// (web/src/subs.ts): a plan alert, or updates that keep failing.
    static func of(_ s: SubscriptionInfo) -> Set<String> {
        var out: Set<String> = []
        if let a = s.usage?.alert, alerts.contains(a) { out.insert("\(a):\(s.name)") }
        if (s.failures ?? 0) >= 3, !(s.lastError ?? "").isEmpty { out.insert("failing:\(s.name)") }
        return out
    }

    /// The troubles seen from now on: all there are while the person looks
    /// at Settings; else those seen before that still apply, so one that
    /// went away and comes back counts as new.
    static func seen(_ before: Set<String>, in subs: [SubscriptionInfo], looking: Bool) -> Set<String> {
        let now = subs.reduce(into: Set<String>()) { $0.formUnion(of($1)) }
        return looking ? now : before.intersection(now)
    }

    /// How many subscriptions have a trouble not seen yet.
    static func unseen(in subs: [SubscriptionInfo], seen: Set<String>) -> Int {
        subs.filter { !of($0).isSubset(of: seen) }.count
    }
}
