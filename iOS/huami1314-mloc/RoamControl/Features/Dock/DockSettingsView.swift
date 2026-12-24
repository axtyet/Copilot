import SwiftUI
import UIKit

/// 侧边栏设置。预览固定在顶部，下面的选项分成几组、一次展开一组：
/// 往下调选项时预览始终看得见，调了什么立刻能看到效果。
struct DockSettingsView: View {
    @AppStorage(DockConfiguration.storageKey) private var stored = ""
    @State private var previewOpen = false
    @State private var openGroup: SettingsGroup? = .handle
    @State private var isConfirmingReset = false

    /// 设置的分组。展开哪一组，预览就切到那一组要看的状态：调把手看收起态，调托盘看展开态。
    private enum SettingsGroup: String, CaseIterable, Identifiable {
        case position
        case handle
        case opacity
        case tray
        case entries

        var id: String { rawValue }

        var title: String {
            switch self {
            case .position: return "位置"
            case .handle: return "把手"
            case .opacity: return "透明度"
            case .tray: return "托盘"
            case .entries: return "入口"
            }
        }

        var symbol: String {
            switch self {
            case .position: return "arrow.left.and.right"
            case .handle: return "capsule.portrait"
            case .opacity: return "circle.lefthalf.filled"
            case .tray: return "square.grid.2x2"
            case .entries: return "list.bullet"
            }
        }

        /// 这一组调的是展开后的托盘。
        var showsOpenTray: Bool {
            self == .tray || self == .entries
        }
    }

    /// 整份配置的绑定。读时解码，写时先夹回范围再存，滑杆拖到哪都不会存进非法值。
    private var configuration: Binding<DockConfiguration> {
        Binding(
            get: { DockConfiguration(json: stored) },
            set: { stored = $0.sanitized().json }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            previewCard

            Form {
                ForEach(SettingsGroup.allCases) { group in
                    section(for: group)
                }

                Section {
                    Button("恢复默认", role: .destructive) {
                        isConfirmingReset = true
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("侧边栏")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("恢复侧边栏的默认设置？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                stored = ""
            }
        }
    }

    // MARK: - 预览

    /// 固定在顶部的预览。用的是真的 `SideDock`，所以手感与首页完全一致，也能直接拉。
    /// 它不在列表里，所以不会被列表的滚动抢走手势，也不会滑出屏幕。
    /// 高度随状态变：收起时矮，展开时刚好装下整个托盘。
    private var previewCard: some View {
        let layout = DockLayout(configuration: configuration.wrappedValue, availableHeight: 10_000)
        let closedHeight = max(layout.handleLength + 100, 190)
        let openHeight = min(layout.trayHeight + 2 * DockLayout.edgeMargin, 420)

        return VStack(spacing: 10) {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.74, green: 0.86, blue: 0.78),
                        Color(red: 0.62, green: 0.78, blue: 0.92),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                SideDock(isOpen: $previewOpen, showsIntroPeek: false, onSelect: { _ in })
            }
            .frame(height: previewOpen ? openHeight : closedHeight)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            Picker("预览状态", selection: previewStateBinding) {
                Text("收起").tag(false)
                Text("展开").tag(true)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    /// 分段控件切换也走弹簧，预览里才能看到回弹。
    private var previewStateBinding: Binding<Bool> {
        Binding(
            get: { previewOpen },
            set: { opened in
                withAnimation(.spring(response: 0.46, dampingFraction: 0.68)) {
                    previewOpen = opened
                }
            }
        )
    }

    // MARK: - 分组

    private func section(for group: SettingsGroup) -> some View {
        Section {
            groupHeader(group)
            if openGroup == group {
                rows(for: group)
            }
        }
    }

    private func groupHeader(_ group: SettingsGroup) -> some View {
        Button {
            toggle(group)
        } label: {
            HStack {
                Label(group.title, systemImage: group.symbol)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(openGroup == group ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ group: SettingsGroup) {
        let willOpen = openGroup != group
        withAnimation(.snappy) {
            openGroup = willOpen ? group : nil
        }
        // 展开哪一组，预览就切到那一组要看的状态
        guard willOpen else { return }
        withAnimation(.spring(response: 0.46, dampingFraction: 0.68)) {
            previewOpen = group.showsOpenTray
        }
    }

    @ViewBuilder
    private func rows(for group: SettingsGroup) -> some View {
        switch group {
        case .position: positionRows
        case .handle: handleRows
        case .opacity: opacityRows
        case .tray: trayRows
        case .entries: entryRows
        }
    }

    // MARK: - 各组的内容

    @ViewBuilder
    private var positionRows: some View {
        Picker("停靠边", selection: configuration.side) {
            ForEach(DockSide.allCases) { side in
                Text(side.title).tag(side)
            }
        }
        .pickerStyle(.segmented)

        sliderRow(
            "上下位置",
            value: configuration.verticalPosition,
            range: DockConfiguration.Limits.position,
            step: 0.01
        ) { "\(Int(($0 * 100).rounded()))%" }
    }

    @ViewBuilder
    private var handleRows: some View {
        Picker("样式", selection: configuration.handleStyle) {
            ForEach(DockHandleStyle.allCases) { style in
                Text(style.title).tag(style)
            }
        }
        .pickerStyle(.segmented)

        sliderRow(
            "凸出宽度",
            value: configuration.handleReach,
            range: DockConfiguration.Limits.reach,
            step: 1
        ) { "\(Int($0.rounded())) pt" }

        sliderRow(
            "长度",
            value: configuration.handleLength,
            range: DockConfiguration.Limits.length,
            step: 2
        ) { "\(Int($0.rounded())) pt" }

        if configuration.wrappedValue.handleStyle == .capsule {
            sliderRow(
                "圆角",
                value: configuration.capsuleCornerScale,
                range: DockConfiguration.Limits.cornerScale,
                step: 0.01
            ) { "\(Int(($0 * 100).rounded()))%" }
        }

        sliderRow(
            "柔和度",
            value: configuration.softness,
            range: DockConfiguration.Limits.softness,
            step: 0.05
        ) { "\(Int(($0 * 100).rounded()))%" }

        ColorPicker("光条颜色", selection: barTintBinding, supportsOpacity: false)

        note(
            configuration.wrappedValue.handleStyle == .capsule
                ? "胶囊的圆角默认照参考图把手的圆钝角，调小顶边更平更方，调到最大接近正半圆；柔和度管拉出来时它和屏幕边缘之间那截水滴颈的长短。"
                : "水滴样式下，柔和度越大，把手和屏幕边缘连得越平缓。"
        )
    }

    @ViewBuilder
    private var opacityRows: some View {
        sliderRow(
            "平时的透明度",
            value: configuration.idleOpacity,
            range: DockConfiguration.Limits.idleOpacity,
            step: 0.05
        ) { "\(Int(($0 * 100).rounded()))%" }

        Toggle("停手后自动淡化", isOn: configuration.autoFade)

        if configuration.wrappedValue.autoFade {
            sliderRow(
                "停手多久后淡化",
                value: configuration.fadeDelay,
                range: DockConfiguration.Limits.fadeDelay,
                step: 1
            ) { "\(Int($0.rounded())) 秒" }

            sliderRow(
                "淡化后的透明度",
                value: configuration.fadedOpacity,
                range: DockConfiguration.Limits.fadedOpacity,
                step: 0.05
            ) { "\(Int(($0 * 100).rounded()))%" }
        }

        note("停手一阵后，收起的把手会慢慢淡到很淡，不挡视线；手一碰就亮回来。")
    }

    @ViewBuilder
    private var trayRows: some View {
        sliderRow(
            "图标大小",
            value: configuration.iconSize,
            range: DockConfiguration.Limits.icon,
            step: 1
        ) { "\(Int($0.rounded())) pt" }

        sliderRow(
            "图标间距",
            value: configuration.iconSpacing,
            range: DockConfiguration.Limits.spacing,
            step: 1
        ) { "\(Int($0.rounded())) pt" }

        Toggle("图标玻璃底座", isOn: configuration.iconFrame)

        Picker("材质", selection: configuration.surface) {
            ForEach(DockSurface.allCases) { surface in
                Text(surface.title).tag(surface)
            }
        }

        note("展开后，长按某个图标再上下滑，一块玻璃镜片会跟着手指走，松手选中，拖出托盘外松手则取消。屏幕不够高时，图标区可以上下滑动。")
    }

    @ViewBuilder
    private var entryRows: some View {
        let order = configuration.wrappedValue.order
        ForEach(Array(order.enumerated()), id: \.element) { index, entry in
            entryRow(entry, index: index, count: order.count)
        }

        note("关掉的入口不会出现在侧边栏里，用箭头调整先后。设置入口固定保留，不然就没地方改回来了。")
    }

    // MARK: - 行

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: (Double) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value.wrappedValue))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
        .padding(.vertical, 2)
    }

    private func entryRow(_ entry: DockEntry, index: Int, count: Int) -> some View {
        HStack(spacing: 14) {
            // 与侧边栏里一模一样的扁平图标，所见即所得
            DockTile(entry: entry, size: 28, framed: false)
            Text(entry.title)
            Spacer()

            Button {
                move(entry, by: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0)
            .accessibilityLabel("上移")

            Button {
                move(entry, by: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index == count - 1)
            .accessibilityLabel("下移")

            Toggle(entry.title, isOn: visibilityBinding(entry))
                .labelsHidden()
                .disabled(!entry.isHideable)
        }
        // 必须 borderless：List 一行默认整行是一个点击目标，
        // 不然同一行里多个按钮只有最后一个会响应。
        .buttonStyle(.borderless)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    // MARK: - 绑定与操作

    private var barTintBinding: Binding<Color> {
        Binding(
            get: { TintPalette.color(for: configuration.wrappedValue.barTint) },
            set: { color in
                var updated = configuration.wrappedValue
                updated.barTint = TintPalette.storageValue(for: color)
                configuration.wrappedValue = updated
            }
        )
    }

    private func visibilityBinding(_ entry: DockEntry) -> Binding<Bool> {
        Binding(
            get: { !configuration.wrappedValue.hidden.contains(entry) },
            set: { visible in
                var updated = configuration.wrappedValue
                if visible {
                    updated.hidden.remove(entry)
                } else {
                    updated.hidden.insert(entry)
                }
                configuration.wrappedValue = updated
            }
        )
    }

    private func move(_ entry: DockEntry, by offset: Int) {
        var updated = configuration.wrappedValue
        guard let index = updated.order.firstIndex(of: entry) else { return }
        let target = index + offset
        guard updated.order.indices.contains(target) else { return }
        updated.order.swapAt(index, target)
        configuration.wrappedValue = updated
    }
}
