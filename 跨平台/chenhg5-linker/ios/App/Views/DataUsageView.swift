import Charts
import SwiftUI

/// Data usage, after the desktop's page (web/src/pages/Stats.tsx) with the
/// same API (GET /v1/stats, GET /v1/stats/series): the totals for the range,
/// today (or yesterday) and this month; a chart per hour or day; the sites
/// or lines that used the most; and per month. A Packet Tunnel is not told
/// which app made a connection, so the site stands in for the app, with how
/// much of it went through which line.
struct DataUsageView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.linkerAccent) private var accent
    @State private var range = "7d"
    @State private var by: String
    @State private var askClear = false

    init(by: String = "site") {
        _by = State(initialValue: by)
    }

    var body: some View {
        List {
            Section {
                LinkerSegmented(options: [
                    SegmentOption(value: "today", label: Words.ui("stats.today")),
                    SegmentOption(value: "7d", label: Words.ui("stats.days", ["n": "7"])),
                    SegmentOption(value: "30d", label: Words.ui("stats.days", ["n": "30"])),
                ], selection: range) { range = $0 }
                    .listRowInsets(EdgeInsets(top: Space.s, leading: Space.l, bottom: Space.s, trailing: Space.l))
                    .listRowBackground(Color.clear)
            }

            if let usage = model.usage {
                if usage.days.isEmpty && usage.months.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label(Words.ui("stats.empty"), systemImage: "chart.bar")
                        } description: {
                            Text(Words.ui("stats.emptyHint"))
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        totals(usage)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    Section {
                        LinkerSegmented(options: [
                            SegmentOption(value: "site", label: Words.ui("phone.bySite")),
                            SegmentOption(value: "line", label: Words.ui("stats.byLine")),
                        ], selection: by) { by = $0 }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    if let s = model.usageSeries, s.range == range, s.by == by {
                        chart(s)
                        ranking(s)
                    }
                    if by == "site" { clearSites }
                    months(usage)
                }
            } else {
                PageLoad(error: model.loadErrors["usage"]) { model.loadUsage(range: range, by: by) }
            }
        }
        .linkerList()
        // The range switch right under the title, cards close together.
        .listSectionSpacing(.compact)
        .contentMargins(.top, Space.s, for: .scrollContent)
        .contentMargins(.bottom, tabBarClearance, for: .scrollContent)
        .navigationTitle(Words.ui("stats.title"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { model.loadUsage(range: range, by: by) }
        .onAppear { model.loadUsage(range: range, by: by) }
        .alert(Words.ui("phone.clearSites"), isPresented: $askClear) {
            Button(Words.ui("phone.cancel"), role: .cancel) {}
            Button(Words.ui("phone.clear"), role: .destructive) { model.clearSiteHistory(range: range) }
        } message: {
            Text(Words.ui("phone.clearSitesBody"))
        }
        .onChange(of: by) { _, b in model.loadUsage(range: range, by: b) }
        .onChange(of: range) { _, r in model.loadUsage(range: r, by: by) }
    }

    // MARK: Totals

    private func totals(_ u: UsageInfo) -> some View {
        let n = range == "today" ? 1 : range == "7d" ? 7 : 30
        let since = Self.localDate(1 - n)
        let inRange = u.days.filter { $0.date >= since }.reduce((up: Int64(0), down: Int64(0))) { ($0.up + $1.up, $0.down + $1.down) }
        let today = u.days.first { $0.date == Self.localDate() }
        let yesterday = u.days.first { $0.date == Self.localDate(-1) }
        let month = u.months.last
        let second = range == "today" ? yesterday : today
        return HStack(spacing: Space.s) {
            tile(range == "today" ? Words.ui("stats.today") : Words.ui("stats.inRange", ["n": String(n)]), inRange.up + inRange.down)
            tile(Words.ui(range == "today" ? "stats.yesterday" : "stats.today"), (second?.up ?? 0) + (second?.down ?? 0))
            tile(Words.ui("stats.thisMonth"), (month?.up ?? 0) + (month?.down ?? 0))
        }
    }

    private func tile(_ label: String, _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.lkCaption)
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(formatBytes(bytes))
                .font(.lkNumber(.body, weight: .semibold))
                .foregroundStyle(Palette.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .card(padding: Space.m)
        .accessibilityElement(children: .combine)
    }

    // MARK: Chart

    /// Download in the accent, upload muted, stacked per hour or day.
    private func chart(_ s: UsageSeries) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Words.ui("stats.all")).font(.lkBodyEmphasis).foregroundStyle(Palette.fg)
                    Text(Words.ui(range == "today" ? "stats.perHour" : "stats.perDay")).font(.lkCaption).foregroundStyle(Palette.muted)
                    Spacer()
                    Text(formatBytes(s.up + s.down)).font(.lkNumber(.caption)).foregroundStyle(Palette.muted)
                }
                Chart {
                    ForEach(Array(zip(s.buckets, s.total).enumerated()), id: \.offset) { _, pair in
                        BarMark(x: .value("t", Self.bucketLabel(pair.0)), y: .value("MB", Double(pair.1.down) / 1_048_576))
                            .foregroundStyle(by: .value("k", Words.ui("ov.download")))
                        BarMark(x: .value("t", Self.bucketLabel(pair.0)), y: .value("MB", Double(pair.1.up) / 1_048_576))
                            .foregroundStyle(by: .value("k", Words.ui("ov.upload")))
                    }
                }
                .chartForegroundStyleScale([Words.ui("ov.download"): accent.color, Words.ui("ov.upload"): Palette.soft])
                .chartLegend(position: .bottom, alignment: .leading)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: range == "30d" ? 5 : 6)) { _ in
                        AxisValueLabel().font(.caption2).foregroundStyle(Palette.muted)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(Palette.line)
                        AxisValueLabel {
                            if let mb = v.as(Double.self) { Text(formatBytes(Int64(mb * 1_048_576))) }
                        }
                        .font(.caption2)
                        .foregroundStyle(Palette.muted)
                    }
                }
                .frame(height: 160)
                .accessibilityLabel(Words.ui("stats.all"))
            }
            .padding(.vertical, Space.xs)
        }
        .panelRows()
    }

    // MARK: Ranking

    /// The sites or lines that used the most in the range, with their share.
    private func ranking(_ s: UsageSeries) -> some View {
        let total = max(1, s.up + s.down)
        return Section {
            if s.items.isEmpty {
                Text(Words.ui("stats.none")).font(.lkBody).foregroundStyle(Palette.muted)
            }
            ForEach(Array(s.items.enumerated()), id: \.offset) { _, it in
                let used = it.up + it.down
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: Space.s) {
                        if by == "site" { siteName(it) } else { lineName(it) }
                        Spacer(minLength: Space.s)
                        Text(formatBytes(used))
                            .font(.lkNumber(.caption))
                            .foregroundStyle(Palette.fg)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Palette.fg.opacity(0.06))
                            Capsule().fill(accent.color.opacity(0.7))
                                .frame(width: max(3, g.size.width * CGFloat(Double(used) / Double(total))))
                        }
                    }
                    .frame(height: 4)
                    .accessibilityHidden(true)
                    if let lines = it.lines, !lines.isEmpty {
                        Text(lineShares(lines.map { RequestSite.Line(name: $0.name, bytes: $0.up + $0.down) }, names: model.status?.nicknames))
                            .font(.lkCaption)
                            .foregroundStyle(Palette.muted)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(Words.ui("stats.ranking"))
        }
        .panelRows()
    }

    /// Which sites used data is on this phone only, and can be forgotten.
    private var clearSites: some View {
        Section {
            Button(Words.ui("phone.clearSites"), role: .destructive) { askClear = true }
                .font(.lkBody)
                .disabled(model.busy)
        }
        .panelRows()
    }

    private func siteName(_ it: UsageSeriesItem) -> some View {
        Text(it.other == true ? Words.ui("stats.other") : it.name.isEmpty ? Words.ui("phone.noName") : it.name)
            .font(.lkBody)
            .foregroundStyle(it.other == true ? Palette.muted : Palette.fg)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder
    private func lineName(_ it: UsageSeriesItem) -> some View {
        if it.other == true {
            Text(Words.ui("stats.other")).font(.lkBody).foregroundStyle(Palette.muted)
        } else if it.name == "DIRECT" || it.name == "REJECT" {
            Text(Words.ui(it.name == "DIRECT" ? "req.viaDirect" : "sites.r.reject")).font(.lkBody).foregroundStyle(Palette.fg)
        } else {
            let r = model.regions[it.name]
            let p = placeOf(it.name, country: r?.country, city: r?.city)
            HStack(spacing: Space.s) {
                FlagView(code: p.code, size: .body)
                Text(model.status?.nicknames?[it.name] ?? p.label)
                    .font(.lkBody)
                    .foregroundStyle(Palette.fg)
                    .lineLimit(1)
            }
        }
    }

    // MARK: Months

    /// A table with headings, as on the desktop and Android: month, down, up, total.
    private func months(_ u: UsageInfo) -> some View {
        Section {
            monthRow(
                Text(Words.ui("stats.month")), Text(Words.ui("ov.download")), Text(Words.ui("ov.upload")), Text(Words.ui("stats.total"))
            )
            .font(.lkCaption)
            .foregroundStyle(Palette.muted)
            .accessibilityHidden(true)
            ForEach(u.months.reversed(), id: \.date) { m in
                let down = formatBytes(m.down), up = formatBytes(m.up), total = formatBytes(m.up + m.down)
                monthRow(
                    Text(m.date).foregroundStyle(Palette.fg),
                    Text(down),
                    Text(up),
                    Text(total).fontWeight(.semibold).foregroundStyle(Palette.fg)
                )
                .font(.lkNumber(.caption))
                .foregroundStyle(Palette.muted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(m.date), \(Words.ui("ov.download")) \(down), \(Words.ui("ov.upload")) \(up), \(Words.ui("stats.total")) \(total)")
            }
        } header: {
            Text(Words.ui("stats.perMonth"))
        }
        .panelRows()
    }

    /// Four equal columns. A value never breaks in the middle ("16.02 / GB"):
    /// with large text or a narrow phone it gets smaller instead.
    private func monthRow(_ month: Text, _ down: Text, _ up: Text, _ total: Text) -> some View {
        HStack(spacing: Space.s) {
            month.frame(maxWidth: .infinity, alignment: .leading)
            down.frame(maxWidth: .infinity, alignment: .trailing)
            up.frame(maxWidth: .infinity, alignment: .trailing)
            total.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    // MARK: Dates

    /// A day offset from today, local, as 2006-01-02 (Stats.tsx localDate).
    static func localDate(_ offset: Int = 0) -> String {
        let cal = Calendar.current
        let d = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: .now)) ?? .now
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 2006-01-02T15 -> 15:00, 2006-01-02 -> 01-02.
    static func bucketLabel(_ b: String) -> String {
        if b.contains("T"), b.count >= 13 {
            return String(b.dropFirst(11).prefix(2)) + ":00"
        }
        return String(b.dropFirst(5))
    }
}

/// How much went through each line, the most first: "Tokyo 01 (48 MB) · Direct
/// (1.2 MB)". With one line the row's total says it already, so only the name;
/// a site that moved nothing (blocked, or failed) names its lines only.
func lineShares(_ lines: [RequestSite.Line], names: [String: String]?) -> String {
    let moved = lines.filter { $0.bytes > 0 }
    let shown = moved.isEmpty ? lines : moved
    return shown.map { l in
        let name: String
        switch l.name {
        case "DIRECT": name = Words.ui("req.viaDirect")
        case "REJECT": name = Words.ui("sites.r.reject")
        case "Other": name = Words.ui("stats.other")
        default: name = names?[l.name] ?? placeOf(l.name).label
        }
        return shown.count > 1 && l.bytes > 0 ? "\(name) (\(formatBytes(l.bytes)))" : name
    }.joined(separator: " · ")
}
