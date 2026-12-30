import Foundation

/// POST /v1/diagnostics/speedcheck: is Linker what makes the network feel
/// slow? The tunnel measures it, so "direct" goes past Linker.
struct LinkerCheck: Decodable, Equatable {
    struct Probe: Decodable, Equatable {
        var samples: Int?
        var lost: Int?
        var avgMs: Int?
        var jitterMs: Int?
    }

    struct Memory: Decodable, Equatable {
        var used: Int64?
        var limit: Int64?
        /// An old sample: the tunnel did not answer, or Linker is off.
        var stale: Bool?
    }

    /// ok, linker, line, network, offline, off (Linker is off: only the
    /// phone's network was measured), unknown
    var verdict: String
    /// The verdict with a detail, such as "line.down".
    var reasonCode: String?
    /// The line in use.
    var node: String?
    var direct: Probe?
    var line: Probe?
    /// What Linker adds to a new connection.
    var addedMs: Int?
    var dnsMs: Int?
    var dnsFailed: Bool?
    var memory: Memory?

    /// The verdict in one sentence, and what to do next when there is
    /// something. A reason code without words of its own has the verdict's.
    var words: (says: String, next: String?) {
        let codes = [reasonCode ?? "", verdict]
        func first(_ prefix: String) -> String? {
            codes.lazy.compactMap { Words.text(prefix + $0) }.first
        }
        // Without words: a verdict this app does not know.
        return (first("phone.check.v.") ?? Words.ui("phone.check.v.unknown"), first("phone.check.next."))
    }

    /// A measured number under the verdict.
    struct Row: Equatable {
        var title: String
        /// Which line, for the line's row.
        var name: String?
        var value: String
        /// Jitter and loss.
        var detail: String?
    }

    /// What was measured; what was not has no row.
    func rows(bytes: (Int64) -> String) -> [Row] {
        var out: [Row] = []
        if let ms = addedMs { out.append(Row(title: "phone.check.added", value: "\(ms) ms")) }
        if dnsFailed == true {
            out.append(Row(title: "phone.check.dns", value: Words.ui("net.noReply")))
        } else if let ms = dnsMs {
            out.append(Row(title: "phone.check.dns", value: "\(ms) ms"))
        }
        if let p = direct { out.append(row("net.local", nil, p)) }
        if let p = line { out.append(row("net.line", node, p)) }
        // Only what the tunnel uses now.
        if verdict != "off", let m = memory, m.stale != true, let used = m.used, used > 0 {
            let limit = m.limit ?? 0
            let value = limit > 0 ? Words.ui("phone.check.of", ["used": bytes(used), "limit": bytes(limit)]) : bytes(used)
            out.append(Row(title: "phone.check.memory", value: value))
        }
        return out
    }

    private func row(_ title: String, _ name: String?, _ p: Probe) -> Row {
        let n = p.samples ?? 0, lost = p.lost ?? 0
        guard n > lost else { return Row(title: title, name: name, value: Words.ui("net.noReply")) }
        let detail = Words.ui("net.detail", ["j": String(p.jitterMs ?? 0), "lost": String(lost), "n": String(n)])
        return Row(title: title, name: name, value: "\(p.avgMs ?? 0) ms", detail: detail)
    }
}
