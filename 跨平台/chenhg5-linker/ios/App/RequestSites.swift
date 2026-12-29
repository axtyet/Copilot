import Foundation

/// The requests of one site: how many, and how much went through which
/// line. iOS does not say which app made a connection, so the site stands
/// in for the desktop's By app (web/src/pages/Requests.tsx, AppList).
struct RequestSite: Identifiable, Equatable {
    struct Line: Equatable {
        var name: String // a node, DIRECT or REJECT
        var bytes: Int64
    }

    /// The registrable domain; "" for connections to an address.
    var site: String
    var active = 0
    var requests = 0
    var bytes: Int64 = 0
    var lines: [Line] = []

    var id: String { site }

    /// The requests summed by site, the most data first; within a site the
    /// lines too.
    static func group(_ requests: [RequestEntry]) -> [RequestSite] {
        var sites: [String: RequestSite] = [:]
        var lines: [String: [String: Int64]] = [:]
        for r in requests {
            let key = r.site ?? ""
            let n = r.upload + r.download
            var s = sites[key] ?? RequestSite(site: key)
            s.requests += 1
            s.active += r.active == true ? 1 : 0
            s.bytes += n
            sites[key] = s
            if !r.line.isEmpty { lines[key, default: [:]][r.line, default: 0] += n }
        }
        return sites.values.map { s in
            var s = s
            s.lines = (lines[s.site] ?? [:]).map { Line(name: $0.key, bytes: $0.value) }
                .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
            return s
        }
        .sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.requests != $1.requests { return $0.requests > $1.requests }
            return $0.site < $1.site
        }
    }
}
