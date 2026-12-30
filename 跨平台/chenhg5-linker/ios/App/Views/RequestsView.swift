import SwiftUI

/// Requests (Settings > Advanced): open connections and the recent closed ones, with search and
/// filters as on the desktop (web/src/pages/Requests.tsx). iOS does not say
/// which app made a connection, so requests group by site instead of by app:
/// a site opens its own requests.
struct RequestsView: View {
    @EnvironmentObject private var model: AppModel
    // Remembered on this device, as on the desktop.
    @AppStorage("linker.req.q") private var query = ""
    @AppStorage("linker.req.state") private var state = "all"
    @AppStorage("linker.req.line") private var line = "all"
    @AppStorage("linker.req.rule") private var rule = "all"
    @AppStorage("linker.req.view") private var view = "list" // list | sites
    /// One site's requests, opened from By site ("" is addresses).
    @State private var site: String?
    @State private var selected: RequestEntry?

    private var all: [RequestEntry] { model.requests }

    private var bySearch: [RequestEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter { r in
            ([r.host, r.destIp ?? "", r.rule] + (r.chain ?? [])).contains { $0.lowercased().contains(needle) }
        }
    }

    private func keep(_ r: RequestEntry, skip: String) -> Bool {
        (skip == "state" || state == "all" || r.state == state)
            && (site == nil || view == "sites" || (r.site ?? "") == site)
            && (skip == "line" || line == "all" || r.line == line)
            && (skip == "rule" || rule == "all" || r.rule == rule)
    }

    /// Each filter counts what the others leave; choices by count.
    private func facet(_ skip: String, _ key: (RequestEntry) -> String) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for r in bySearch where keep(r, skip: skip) {
            counts[key(r), default: 0] += 1
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    }

    private var rows: [RequestEntry] { bySearch.filter { keep($0, skip: "") } }

    private var filtering: Bool {
        !query.isEmpty || state != "all" || line != "all" || rule != "all"
    }

    var body: some View {
        let shown = rows
        List {
            if filtering || !all.isEmpty {
                Section {
                    VStack(spacing: Space.s) {
                        LinkerSegmented(options: [
                            SegmentOption(value: "list", label: Words.ui("req.viewList")),
                            SegmentOption(value: "sites", label: Words.ui("phone.bySite")),
                        ], selection: view) {
                            view = $0
                            site = nil
                        }
                        stateFilter
                    }
                    .listRowInsets(EdgeInsets(top: Space.s, leading: Space.l, bottom: Space.s, trailing: Space.l))
                    if view == "list", let site {
                        HStack {
                            Text(site.isEmpty ? Words.ui("phone.noName") : site)
                                .font(.lkBodyEmphasis)
                                .foregroundStyle(Palette.fg)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            // Back to By site, where it was opened.
                            Button(Words.ui("stats.showAll")) {
                                self.site = nil
                                view = "sites"
                            }
                            .font(.footnote.weight(.medium))
                        }
                    }
                } footer: {
                    if filtering {
                        HStack {
                            Text(Words.ui("req.shown", ["n": String(shown.count), "total": String(all.count)]))
                                .monospacedDigit()
                            Spacer()
                            Button(Words.ui("loc.clear")) { clear() }
                                .font(.footnote.weight(.medium))
                        }
                    }
                }
                .panelRows()
            }
            Section {
                if view == "sites" {
                    ForEach(RequestSite.group(shown)) { s in
                        Button {
                            site = s.site
                            view = "list"
                        } label: {
                            SiteRow(s: s, names: model.status?.nicknames)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ForEach(shown) { r in
                        Button {
                            selected = r
                        } label: {
                            RequestRow(r: r)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .panelRows()
        }
        .linkerList()
        .overlay {
            if shown.isEmpty {
                if all.isEmpty {
                    ContentUnavailableView(Words.ui("req.empty"), systemImage: "dot.radiowaves.left.and.right",
                                           description: Text(Words.ui(model.running ? "req.emptyOn" : "req.emptyOff")))
                } else {
                    ContentUnavailableView(Words.ui("req.noMatch"), systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text(Words.ui("req.noMatchHint")))
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Words.ui("req.filter"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    filterMenus
                } label: {
                    Label(Words.ui("phone.filter"), systemImage: line == "all" && rule == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
        .contentMargins(.bottom, tabBarClearance, for: .scrollContent)
        .navigationTitle(Words.ui("req.title"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.loadRequests() }
        // The history outlives the core: shown even when Linker is off.
        .task {
            while !Task.isCancelled {
                model.loadRequests()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(item: $selected) { r in
            RequestDetail(r: model.requests.first { $0.id == r.id } ?? r)
                .presentationDetents([.medium, .large])
        }
    }

    /// All / Open / Ended / Failed with counts, as the desktop's chips
    /// (ui-standard.md §5.5).
    private var stateFilter: some View {
        let states = Dictionary(uniqueKeysWithValues: facet("state", \.state))
        let total = states.values.reduce(0, +)
        let options = [SegmentOption(value: "all", label: "\(Words.ui("req.all")) \(total)")]
            + ["active", "closed", "failed"].map { SegmentOption(value: $0, label: "\(stateLabel($0)) \(states[$0] ?? 0)") }
        return LinkerSegmented(options: options, selection: state) { state = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Words.ui("req.fState"))
    }

    /// Line and rule, in the toolbar's filter menu.
    @ViewBuilder private var filterMenus: some View {
        FilterPicker(label: Words.ui("req.fLine"), value: $line,
                     options: facet("line", \.line).map { (key: $0.0, label: lineName($0.0), count: $0.1) })
        FilterPicker(label: Words.ui("req.fRule"), value: $rule,
                     options: facet("rule", \.rule).map { (key: $0.0, label: $0.0.isEmpty ? "—" : $0.0, count: $0.1) })
    }

    private func clear() {
        query = ""
        state = "all"
        line = "all"
        rule = "all"
    }
}

/// One filter: "All", or one choice with how many requests it has.
private struct FilterPicker: View {
    let label: String
    @Binding var value: String
    let options: [(key: String, label: String, count: Int)]

    var body: some View {
        Picker(label, selection: $value) {
            Text(Words.ui("req.all")).tag("all")
            ForEach(options, id: \.key) { o in
                Text("\(o.label) (\(o.count))").tag(o.key)
            }
            // A remembered choice that no request has now stays selectable.
            if value != "all" && !options.contains(where: { $0.key == value }) {
                Text(value).tag(value)
            }
        }
        .pickerStyle(.menu)
    }
}

/// One site: its open connections and requests, its data, and how much of
/// it went through which line.
private struct SiteRow: View {
    let s: RequestSite
    let names: [String: String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Space.s) {
                Text(s.site.isEmpty ? Words.ui("phone.noName") : s.site)
                    .font(.lkBodyEmphasis)
                    .foregroundStyle(Palette.fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Space.xs)
                Text(formatBytes(s.bytes))
                    .font(.lkNumber(.caption))
                    .foregroundStyle(Palette.fg)
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.soft)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                if s.active > 0 {
                    Circle().fill(Palette.good).frame(width: 7, height: 7).accessibilityHidden(true)
                }
                Text(Words.ui("req.appCounts", ["open": String(s.active), "n": String(s.requests)]))
                    .lineLimit(1)
            }
            .font(.lkCaption)
            .foregroundStyle(Palette.muted)
            if !s.lines.isEmpty {
                Text(lineShares(s.lines, names: names))
                    .font(.lkCaption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct RequestRow: View {
    let r: RequestEntry

    /// Open in green, failed in red, ended in grey: the desktop's dots.
    private var dot: Color {
        if r.state == "failed" { return Palette.bad }
        return r.active == true ? Palette.good : Palette.soft
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 5 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.host.isEmpty ? (r.destIp ?? "—") : r.host)
                        .font(.lkBodyEmphasis)
                        .foregroundStyle(Palette.fg)
                        .lineLimit(1)
                    Spacer(minLength: Space.xs)
                    if r.state == "failed" {
                        Badge(text: Words.ui("req.failed"), tone: .bad)
                    }
                }
                Text("\(r.rule) → \(lineName(r.line))")
                    .font(.lkCaption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                Text("↑ \(formatBytes(r.upload))  ↓ \(formatBytes(r.download))")
                    .font(.lkNumber(.caption2))
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Where a request's site goes from now on, for good or for a while, and
/// the way back from a temporary choice.
private struct RequestRoute: View {
    @EnvironmentObject private var model: AppModel
    let site: String
    @State private var duration = RouteDuration.always

    /// The person's own rule for the site; "off" is none.
    private var route: String {
        let own = (model.sites?.sites ?? []).filter { $0.domain == site }
        return (own.first { $0.exact != true } ?? own.first)?.route ?? "off"
    }

    private var temporary: TempRuleInfo? {
        model.temporary.first { $0.subject == "site:\(site)" && ($0.ends ?? .distantPast) > Date() }
    }

    var body: some View {
        Section {
            if let temporary { row(temporary) }
            Picker(Words.ui("dur.label"), selection: $duration) {
                ForEach(RouteDuration.choices(), id: \.self) { d in
                    Text(Words.ui("dur.\(d.rawValue)")).tag(d)
                }
            }
            .pickerStyle(.menu)
            HStack {
                Text(Words.ui("route.goes"))
                Spacer(minLength: Space.s)
                // Going back to Default cannot be for a while.
                RouteMenu(route: route, kind: duration == .always ? .category : .site, what: site) { via in
                    model.routeRequestSite(site, via: via, lasting: duration)
                }
            }
        } header: {
            Text(Words.ui("req.siteFrom", ["site": site])).textCase(nil)
        } footer: {
            Text(hint)
        }
        .panelRows()
    }

    /// Global and Direct set the rules aside: said first.
    private var hint: String {
        switch model.status?.mode {
        case "global": return Words.ui("sites.modeNotice.global")
        case "direct": return Words.ui("sites.modeNotice.direct")
        default: return Words.ui(duration == .always ? "req.siteHint" : "dur.tempHint")
        }
    }

    /// The temporary choice in force: where to, how long still, and its
    /// two buttons.
    private func row(_ rule: TempRuleInfo) -> some View {
        let ends = rule.ends ?? Date()
        let left = TempRuleInfo.left(until: ends)
        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: "timer").foregroundStyle(Palette.muted).accessibilityHidden(true)
                Text(lineName(rule.via)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Space.xs)
                Text(Words.ui("temp.left", ["left": Words.ui(left.key, left.values)]))
                    .font(.lkCaption)
                    .foregroundStyle(Palette.muted)
            }
            HStack(spacing: Space.s) {
                Button(Words.ui("temp.extend")) { model.extendTemporary(rule) }
                    .accessibilityLabel(Words.ui("temp.extendAria", ["what": site]))
                Button(Words.ui("temp.remove")) { model.endTemporary(rule) }
                    .accessibilityLabel(Words.ui("temp.removeAria", ["what": site]))
            }
            // Bordered, so each is its own target in the row.
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.busy)
        }
        .padding(.vertical, 2)
    }
}

/// A request's details, as the desktop's side panel.
struct RequestDetail: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let r: RequestEntry

    var body: some View {
        NavigationStack {
            List {
                // An address has no site to route.
                if let site = r.site, !site.isEmpty { RequestRoute(site: site) }
                Section {
                    LabeledContent(Words.ui("req.rule"), value: r.rule)
                    LabeledContent(Words.ui("req.fLine"), value: (r.chain ?? []).map(lineName).joined(separator: " → "))
                    LabeledContent(Words.ui("req.state"), value: Words.ui(r.active == true ? "req.openFor" : "req.closedAfter", ["d": r.duration]))
                    if let start = r.start { LabeledContent(Words.ui("req.started"), value: clock(start)) }
                    if let end = r.end { LabeledContent(Words.ui("req.ended"), value: clock(end)) }
                    LabeledContent(Words.ui("req.traffic"), value: "↑ \(formatBytes(r.upload))  ↓ \(formatBytes(r.download))")
                    LabeledContent(Words.ui("req.target"), value: target)
                    if let inbound = r.inbound, !inbound.isEmpty { LabeledContent(Words.ui("req.inbound"), value: inbound) }
                    if let error = Words.requestFailure(r) {
                        LabeledContent(Words.ui("req.error")) { Text(error).foregroundStyle(Palette.bad) }
                    }
                }
                .panelRows()
                if r.active == true {
                    Section {
                        Button(Words.ui("req.close"), role: .destructive) {
                            model.closeConnection(r.id)
                            dismiss()
                        }
                        .foregroundStyle(Palette.bad)
                    }
                    .panelRows()
                }
            }
            .linkerList()
            .navigationTitle(address)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button {
                    UIPasteboard.general.string = address
                    model.notice = Words.ui("share.copied")
                } label: {
                    Label(Words.ui("share.copy"), systemImage: "doc.on.doc")
                }
            }
            .task {
                model.loadSites()
                model.loadTemporary()
            }
        }
        .toastHost()
    }

    private var address: String { r.host.isEmpty ? (r.destIp ?? "") : r.host }

    private var target: String {
        let addr = [r.destIp, r.destPort].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":")
        return (addr.isEmpty ? "—" : addr) + (r.network.map { " · \($0)" } ?? "")
    }
}

private func stateLabel(_ s: String) -> String {
    switch s {
    case "active": return Words.ui("req.active")
    case "failed": return Words.ui("req.failed")
    default: return Words.ui("req.closed")
    }
}

/// DIRECT and REJECT in words, as the desktop shows them.
private func lineName(_ n: String) -> String {
    switch n {
    case "DIRECT": return Words.ui("req.viaDirect")
    case "REJECT": return Words.ui("sites.r.reject")
    case "": return "—"
    default: return n
    }
}

private func clock(_ iso: String) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let d = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return iso }
    return d.formatted(date: .omitted, time: .standard)
}
