import SwiftUI

struct AccelerationOption<Value: Hashable & Sendable>: Identifiable {
    let value: Value
    let title: String
    let note: String

    var id: Value { value }
}

struct AccelerationMenu<Value: Hashable & Sendable>: View {
    var asListRows = false
    let title: String
    let options: [AccelerationOption<Value>]
    @Binding var selection: Value
    let measure: @Sendable (Value) async -> Int?

    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    @ScaledMetric(relativeTo: .footnote) private var latencySlot: CGFloat = 56

    @ScaledMetric(relativeTo: .body) private var valueGap: CGFloat = 6

    @State private var isExpanded = false
    @State private var rowsVisible = false
    @State private var latency: [Value: Measurement] = [:]
    @State private var lastMeasuredAt: Date?

    private enum Measurement: Equatable {
        case testing
        case value(Int)
        case failed
    }

    private var selectedOption: AccelerationOption<Value>? {
        options.first { $0.value == selection }
    }

    private var hPad: CGFloat { asListRows ? 0 : 16 }

    var body: some View {
        if asListRows {
            Group {
                headerRow
                if isExpanded {
                    Group {
                        ForEach(options) { option in
                            optionRow(option)
                        }
                    }
                    .opacity(rowsVisible ? 1 : 0)
                }
            }
            .animation(nil, value: isExpanded)
        } else {
            VStack(spacing: 0) {
                headerRow
                if isExpanded {
                    Group {
                        ForEach(options) { option in
                            Divider()
                                .padding(.leading, 16)
                            optionRow(option)
                        }
                    }
                    .opacity(rowsVisible ? 1 : 0)
                }
            }
            .animation(nil, value: isExpanded)
        }
    }

    private var headerRow: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: valueGap) {
                        Text(title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        selectedTitle
                        chevron
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        HStack(spacing: valueGap) {
                            selectedTitle
                            chevron
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, hPad)
            .frame(minHeight: asListRows ? 0 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selectedOption?.title ?? "")
        .accessibilityHint("展开选择")
    }

    private var selectedTitle: some View {
        Text(selectedOption?.title ?? "")
            .font(.body)
            .foregroundStyle(KazumiPalette.accent(for: colorScheme, theme: settings.themeColor))
            .fixedSize(horizontal: true, vertical: false)
    }

    private var chevron: some View {
        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .font(.body)
            .foregroundStyle(KazumiPalette.accent(for: colorScheme, theme: settings.themeColor))
            .frame(minWidth: 16)
    }

    private func optionRow(_ option: AccelerationOption<Value>) -> some View {
        Button {
            selection = option.value
            rowsVisible = false
            isExpanded = false
        } label: {
            HStack(spacing: 6) {
                Text(option.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(option.note)
                    .font(.footnote)
                    .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    latencyLabel(latency[option.value])
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(
                            KazumiPalette.accent(for: colorScheme, theme: settings.themeColor)
                        )
                        .opacity(option.value == selection ? 1 : 0)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, hPad)
            .frame(minHeight: asListRows ? 0 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.title)，\(option.note)\(spokenLatency(latency[option.value]))")
        .accessibilityAddTraits(option.value == selection ? .isSelected : [])
    }

    private func latencyLabel(_ measurement: Measurement?) -> some View {
        Group {
            switch measurement {
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.system(size: 14, weight: .semibold))
            case .testing:
                Text("…").foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
            case let .value(ms):
                Text("\(ms) ms")
                    .monospacedDigit()
                    .foregroundStyle(ms <= 200 ? .green : (ms <= 600 ? .orange : .red))
            case nil:
                Text("")
            }
        }
        .font(.footnote.weight(.semibold))
        .lineLimit(1)
        .frame(width: latencySlot, alignment: .trailing)
    }

    private func spokenLatency(_ measurement: Measurement?) -> String {
        switch measurement {
        case .testing: return String(localized: "，正在测试")
        case let .value(ms): return String(localized: "，\(String(describing: ms)) 毫秒")
        case .failed: return String(localized: "，连接不上")
        case nil: return ""
        }
    }

    private func toggle() {
        if isExpanded {
            rowsVisible = false
            isExpanded = false
            return
        }
        isExpanded = true
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.2)) { rowsVisible = true }
        }
        measureAll()
    }

    private func measureAll() {
        if let lastMeasuredAt, Date().timeIntervalSince(lastMeasuredAt) < 60,
           !latency.isEmpty {
            return
        }
        lastMeasuredAt = Date()
        latency = Dictionary(uniqueKeysWithValues: options.map { ($0.value, .testing) })
        let measure = measure
        Task {
            await withTaskGroup(of: (Value, Int?).self) { group in
                for option in options {
                    group.addTask {
                        (option.value, await measure(option.value))
                    }
                }
                for await (value, ms) in group {
                    latency[value] = ms.map(Measurement.value) ?? .failed
                }
            }
        }
    }
}

// MARK: - 访问加速五项

struct BangumiSubjectAccelerationMenu: View {
    var asListRows = false
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        AccelerationMenu(
            asListRows: asListRows,
            title: String(localized: "番剧条目加速"),
            options: [
                AccelerationOption(
                    value: BangumiRoute.direct,
                    title: BangumiRoute.direct.shortTitle,
                    note: String(localized: "官方 api.bgm.tv")
                ),
                AccelerationOption(
                    value: BangumiRoute.kazumi,
                    title: BangumiRoute.kazumi.shortTitle,
                    note: String(localized: "默认镜像")
                ),
                AccelerationOption(
                    value: BangumiRoute.agm,
                    title: BangumiRoute.agm.shortTitle,
                    note: String(localized: "公益镜像")
                ),
                AccelerationOption(
                    value: BangumiRoute.chii,
                    title: BangumiRoute.chii.shortTitle,
                    note: String(localized: "公益镜像")
                ),
            ],
            selection: Binding(
                get: { settings.bangumiSubjectRoute },
                set: { settings.bangumiSubjectRoute = $0 }
            ),
            measure: { await BangumiAPI.measureLatency(service: .subject, route: $0) }
        )
    }
}

struct BangumiTimelineAccelerationMenu: View {
    var asListRows = false
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        AccelerationMenu(
            asListRows: asListRows,
            title: String(localized: "时间表与榜单加速"),
            options: [
                AccelerationOption(
                    value: BangumiRoute.direct,
                    title: BangumiRoute.direct.shortTitle,
                    note: String(localized: "官方 next.bgm.tv")
                ),
                AccelerationOption(
                    value: BangumiRoute.kazumi,
                    title: BangumiRoute.kazumi.shortTitle,
                    note: String(localized: "默认镜像")
                ),
            ],
            selection: Binding(
                get: { settings.bangumiTimelineRoute },
                set: { settings.bangumiTimelineRoute = $0 }
            ),
            measure: { await BangumiAPI.measureLatency(service: .timeline, route: $0) }
        )
    }
}

struct BangumiSearchAccelerationMenu: View {
    var asListRows = false
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        AccelerationMenu(
            asListRows: asListRows,
            title: String(localized: "搜索加速"),
            options: [
                AccelerationOption(
                    value: BangumiRoute.direct,
                    title: BangumiRoute.direct.shortTitle,
                    note: String(localized: "官方 api.bgm.tv")
                ),
                AccelerationOption(
                    value: BangumiRoute.agm,
                    title: BangumiRoute.agm.shortTitle,
                    note: String(localized: "推荐公益镜像")
                ),
                AccelerationOption(
                    value: BangumiRoute.chii,
                    title: BangumiRoute.chii.shortTitle,
                    note: String(localized: "公益镜像")
                ),
            ],
            selection: Binding(
                get: { settings.bangumiSearchRoute },
                set: { settings.bangumiSearchRoute = $0 }
            ),
            measure: { await BangumiAPI.measureLatency(service: .search, route: $0) }
        )
    }
}

struct ImageAccelerationMenu: View {
    var asListRows = false
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        AccelerationMenu(
            asListRows: asListRows,
            title: String(localized: "图片加速"),
            options: [
                AccelerationOption(
                    value: ImageAcceleration.direct,
                    title: String(localized: "直连"),
                    note: "lain.bgm.tv"
                ),
                AccelerationOption(
                    value: ImageAcceleration.mirror,
                    title: String(localized: "镜像"),
                    note: "wsrv.nl"
                ),
            ],
            selection: Binding(
                get: { ImageAcceleration(rawValue: settings.imageAcceleration) ?? .direct },
                set: { settings.imageAcceleration = $0.rawValue }
            ),
            measure: { await Self.measureLatency(for: $0) }
        )
    }

    private static func measureLatency(for acceleration: ImageAcceleration) async -> Int? {
        let urlString = acceleration == .mirror ? "https://wsrv.nl/" : "https://lain.bgm.tv/"
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "range")
        request.timeoutInterval = 3
        let start = Date()
        do {
            let (_, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode) else { return nil }
            return Int(Date().timeIntervalSince(start) * 1000)
        } catch {
            return nil
        }
    }
}

struct RulesMirrorMenu: View {
    var asListRows = false
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        AccelerationMenu(
            asListRows: asListRows,
            title: String(localized: "规则仓库加速"),
            options: RulesMirror.allCases.map {
                AccelerationOption(value: $0, title: $0.shortTitle, note: $0.note)
            },
            selection: Binding(
                get: { RulesMirror(rawValue: settings.rulesMirror) ?? .ghProxy },
                set: { settings.rulesMirror = $0.rawValue }
            ),
            measure: { await RulesRepoClient.shared.measureLatency(for: $0) }
        )
    }
}
