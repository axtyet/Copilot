//
//  AccelerationMenu.swift
//  Kazumi
//
//  「访问加速」五项共用的展开式延迟菜单：点一下就地展开，不推页、不弹面板
//  （原 RulesMirrorMenu，Colo 规格 2026-11-02）。展开那一刻并行测各选项延迟，
//  只在这里测，不轮询、不在收起状态偷偷测（Ato 6230）。
//  设置 → 网络设置 →「访问加速」和引导页第二屏共用。
//

import SwiftUI

/// 菜单里的一条选项：短名 + 灰字说明，延迟与勾由菜单统一画。
struct AccelerationOption<Value: Hashable & Sendable>: Identifiable {
    let value: Value
    let title: String
    let note: String

    var id: Value { value }
}

struct AccelerationMenu<Value: Hashable & Sendable>: View {
    /// 放在 Form 的 Section 里时用兄弟行（Ato 6281）：折叠那行一行，展开的选项各自一行，
    /// 不拿 VStack 包在一起。引导页那张是自绘卡片，不是列表，照旧走 VStack。
    var asListRows = false
    let title: String
    let options: [AccelerationOption<Value>]
    @Binding var selection: Value
    /// 测一条选项的延迟（毫秒）；测不通返回 nil，菜单画失败态。
    let measure: @Sendable (Value) async -> Int?

    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    /// 延迟槽固定 56（Colo 6243：44 装不下「807 ms」，四位数要 52），跟字号一起放大。
    @ScaledMetric(relativeTo: .footnote) private var latencySlot: CGFloat = 56

    /// 短名和箭头之间的间距。写死 6 点时最大字号下短名跟箭头粘成一个词
    /// （Ato 6592，跟标签名和数字那条同源）；跟着字号放大就有空隙。
    @ScaledMetric(relativeTo: .body) private var valueGap: CGFloat = 6

    @State private var isExpanded = false
    /// 选项整块淡入用：插入不动高度，只有选项行自己淡进来（Ato 6275）。
    @State private var rowsVisible = false
    /// 最近一次展开测到的延迟；没测过就空着。
    @State private var latency: [Value: Measurement] = [:]
    /// 上次开测的时间。60 秒内重复展开直接复用上次结果，不再发探针：
    /// 五项菜单挨个开合就是几十个真请求，公益镜像扛不住、还会被限流
    /// 到测什么都红三角。
    @State private var lastMeasuredAt: Date?

    private enum Measurement: Equatable {
        case testing
        case value(Int)
        case failed
    }

    private var selectedOption: AccelerationOption<Value>? {
        options.first { $0.value == selection }
    }

    /// 列表模式下行的左右留白交给 Form（系统默认 16），自己不再加一层，免得两边叠成 32。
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
            // 展开、收起只换高度，别给高度隐式动画——行会上下抖（LP 6280）。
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
                // 大字号下标题和短名并排装不下，短名会从中间断开。
                // 装不下就上下排（Colo 6540），短名保持一整行。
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

    /// 收起那行只显短名和箭头，不显延迟（LP）。箭头固定 16 pt 槽，换符号不动布局。
    /// 这一行右侧整体一个色：短名和箭头都是主题色（Ato 6276）。
    /// 一颗原生单箭头：收起朝下、展开朝上，不缩不放（Ato 6306、LP 6310）。
    /// 不用 .symbolEffect(.replace)：它自带一下缩放，小图标看着像抖（Colo 6279）。
    private var chevron: some View {
        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .font(.body)
            .foregroundStyle(KazumiPalette.accent(for: colorScheme, theme: settings.themeColor))
            // 箭头槽只保底 16 pt：大字号下箭头自己会变大，写死 16 会把字挤进左边
            // 的间距里，短名和箭头又粘上（Ato 6592）。
            .frame(minWidth: 16)
    }

    private func optionRow(_ option: AccelerationOption<Value>) -> some View {
        Button {
            selection = option.value
            // 显式动画 .animation(nil, value:) 管不住（Colo 6287），收起就不带动画。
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

    /// 延迟：测着「…」，通了「24 ms」，连不上是一颗红三角。名字和勾不上色。
    private func latencyLabel(_ measurement: Measurement?) -> some View {
        Group {
            switch measurement {
            case .failed:
                // LP 6244：连不上用警告三角，跟数字同字号同粗细、同属红色那档。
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

    /// 读屏补一句延迟，念出来的是「32 毫秒」而不是「32 ms」。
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
            // 收起：高度不带动画，整块直接收。
            rowsVisible = false
            isExpanded = false
            return
        }
        // 高度瞬间到位，只有选项整块淡入；箭头自己 0.2 秒换符号（Ato 6275）。
        isExpanded = true
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.2)) { rowsVisible = true }
        }
        measureAll()
    }

    /// 全部一起发出（不排队），回来一个填一个。60 秒内测过就复用。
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

/// 番剧条目加速：三家都有的 v0 公开接口（详情 / 关联 / 角色 / 制作人员 / 剧集）。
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

/// 时间表与榜单加速：api.kazumi.fyi 独有的 p1 与热门季度缓存，或直连官方 next 域。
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

/// 搜索加速：搜索 / 收藏榜 / 综合排名的无令牌 POST；带令牌搜索永远直连官方。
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

/// 图片加速：行为不变（直连 lain.bgm.tv / 镜像 wsrv.nl 改写），只换同款菜单。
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

    /// 测图片域名通不通：只取根路径开头，3 秒不上就算不通。
    /// 走带代理的那份 session，和图片实际加载的路一致。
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

/// 规则仓库加速：选项与行为不变，换同款菜单。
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
