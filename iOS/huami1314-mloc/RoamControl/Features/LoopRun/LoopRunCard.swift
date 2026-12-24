import SwiftUI

/// 跑步环线的底部卡片：选公里数、看预计用时、挑配速、换一条、开始跑。
///
/// 样式与选点卡、路线卡一致（玻璃底、同样的圆角与间距）。点开始之后卡片让位给路线卡，
/// 暂停、停止、进度都在那边。
struct LoopRunCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let planner: LoopRunPlanner
    let isAvailable: Bool
    let isFavourite: Bool
    let onStart: () -> Void
    let onToggleFavourite: () -> Void
    let onClose: () -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.vertical, showsIndicators: false) {
                    cardContent
                }
                .frame(maxHeight: 460)
            } else {
                cardContent
            }
        }
        .padding(18)
        .cardSurface()
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            distanceControls
            metrics
            paceControls
            hint
            actions
        }
    }

    // MARK: - 标题

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "figure.run")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.wlocAccentDeep)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text("跑步路线")
                    .font(.headline)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
            }

            Spacer(minLength: 0)

            Button(action: onToggleFavourite) {
                Image(systemName: isFavourite ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundStyle(isFavourite ? Color.red : Color.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(planner.start == nil)
            .accessibilityLabel(isFavourite ? "取消收藏起点" : "收藏起点")

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭跑步路线")
        }
    }

    private var subtitle: String {
        if planner.isLocatingStart { return "正在获取你的位置…" }
        guard let start = planner.start else { return "选个公里数，自动规划一圈回到起点" }
        return "从「" + start.name + "」出发，跑一圈回到原地"
    }

    // MARK: - 距离

    private var distanceControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", planner.kilometres))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()

                Text("公里")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                ProgressView()
                    .opacity(planner.isPlanning ? 1 : 0)

                Stepper(
                    "目标距离",
                    value: kilometresBinding,
                    in: LoopRunPlanner.kilometreRange,
                    step: LoopRunPlanner.kilometreStep
                )
                .labelsHidden()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LoopRunPlanner.presets) { preset in
                        presetChip(preset)
                    }
                }
            }
        }
    }

    private func presetChip(_ preset: LoopRunPreset) -> some View {
        let isSelected = abs(planner.kilometres - preset.kilometres) < 0.05

        return Button {
            planner.setKilometres(preset.kilometres)
        } label: {
            Text(preset.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? Color.wlocAccentDeep : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(isSelected ? Color.wlocAccent : Color.clear, lineWidth: 1.5)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.spokenTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 数据

    @ViewBuilder
    private var metrics: some View {
        let distance = LoopMetric(
            title: "实际距离",
            value: distanceText,
            symbol: "point.topleft.down.to.point.bottomright.curvepath"
        )
        let duration = LoopMetric(title: "预计用时", value: durationText, symbol: "clock")
        let energy = LoopMetric(title: "消耗（估算）", value: energyText, symbol: "flame")

        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                distance
                duration
                energy
            }
        } else {
            HStack(spacing: 10) {
                distance
                duration
                energy
            }
        }
    }

    private var distanceText: String {
        guard let candidate = planner.candidate else { return "—" }
        return String(format: "%.2f 公里", candidate.distance / 1_000)
    }

    /// 用时按所选配速自己算，与路线卡同一口径。
    private var durationText: String {
        guard let candidate = planner.candidate, planner.speed.metresPerSecond > 0 else { return "—" }
        return RouteMetricFormat.duration(candidate.distance / planner.speed.metresPerSecond)
    }

    private var energyText: String {
        guard let candidate = planner.candidate else { return "—" }
        let kilocalories = LoopRouteGeometry.kilocalories(distance: candidate.distance)
        return "约 " + String(Int(kilocalories.rounded())) + " 千卡"
    }

    // MARK: - 配速

    private var paceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("配速", selection: speedBinding) {
                ForEach(speedOptions) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            Text(paceText)
                .font(.caption)
                .foregroundStyle(.secondary)

            DisclosureGroup("自定义配速") {
                CustomSpeedSlider(mode: .running, speed: speedBinding)
                    .padding(.top, 4)
            }
            .font(.subheadline)
        }
    }

    /// 形如「配速 5'03" / 公里 · 11.9 km/h」。
    private var paceText: String {
        let speed = planner.speed
        guard speed.metresPerSecond > 0 else { return "" }

        let secondsPerKilometre = Int((1_000 / speed.metresPerSecond).rounded())
        let seconds = secondsPerKilometre % 60
        let paddedSeconds = seconds < 10 ? "0" + String(seconds) : String(seconds)
        let pace = String(secondsPerKilometre / 60) + "'" + paddedSeconds + "\""
        let speedText = String(format: "%.1f km/h", speed.kilometresPerHour)
        return "配速 " + pace + " / 公里 · " + speedText
    }

    // MARK: - 提示与按钮

    @ViewBuilder
    private var hint: some View {
        if let message = planner.errorMessage {
            hintText(message, colour: .red)
        } else if let note = candidateNote {
            hintText(note, colour: .secondary)
        } else if !isAvailable {
            hintText("当前系统不支持 WLOC 定位。", colour: .secondary)
        } else {
            hintText("你的位置会沿这条环线、以所选配速移动。", colour: .secondary)
        }
    }

    private func hintText(_ text: String, colour: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(colour)
            .frame(maxWidth: .infinity, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 规划出来的路线有两种值得提醒的情况：离目标太远，或大段路要原路返回。
    private var candidateNote: String? {
        guard let candidate = planner.candidate, !planner.isPlanning else { return nil }

        let target = planner.kilometres * 1_000
        if !LoopRouteGeometry.isAcceptable(length: candidate.distance, of: target) {
            let percent = Int((abs(candidate.distance - target) / target * 100).rounded())
            return "和目标差了约 " + String(percent) + "%，可以点「换一条」试试。"
        }
        if candidate.retraceRatio >= 0.3 {
            let percent = Int((candidate.retraceRatio * 100).rounded())
            return "约 " + String(percent) + "% 的路段要原路返回，可以点「换一条」。"
        }
        return nil
    }

    @ViewBuilder
    private var actions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                startButton
                rerollButton
            }
        } else {
            HStack(spacing: 10) {
                rerollButton
                startButton
            }
        }
    }

    private var rerollButton: some View {
        Button {
            planner.reroll()
        } label: {
            if planner.start == nil {
                Label("重新定位", systemImage: "location")
                    .frame(maxWidth: .infinity)
            } else {
                Label("换一条", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(!planner.canReroll)
    }

    private var startButton: some View {
        Button(action: onStart) {
            Label("开始跑步", systemImage: "figure.run")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.wlocAccent)
        .foregroundStyle(.wlocOnAccent)
        .controlSize(.large)
        .disabled(!planner.canStart || !isAvailable)
    }

    // MARK: - 绑定

    private var kilometresBinding: Binding<Double> {
        Binding(
            get: { planner.kilometres },
            set: { planner.setKilometres($0) }
        )
    }

    private var speedBinding: Binding<MovementSpeed> {
        Binding(
            get: { planner.speed },
            set: { planner.speed = $0 }
        )
    }

    /// 配速分段的选项：三个预设，外加当前自定义档（存在时），否则分段控件选中的是表里没有的 tag。
    private var speedOptions: [MovementSpeed] {
        planner.speed.isCustom ? MovementMode.running.speeds + [planner.speed] : MovementMode.running.speeds
    }
}

private struct LoopMetric: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
    }
}

/// 地图上沿环线放的方向箭头。`bearing` 是它在屏幕上该朝的角度（相对正上方、顺时针），
/// 调用方要把地图当前的旋转角减掉。
struct LoopRunArrow: View {
    let bearing: Double

    var body: some View {
        Image(systemName: "arrowtriangle.up.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(Color.orange, in: Circle())
            .rotationEffect(.degrees(bearing))
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
