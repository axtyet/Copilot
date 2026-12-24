import SwiftUI

/// 自定义速度滑杆：在三个预设档之外做无级调速，拖动即把速度切成「自定义」。
///
/// 范围按移动方式各不相同（步行拉到 200 km/h 没有意义）。路线预览卡与摇杆工具
/// 两处共用——选中预设时滑杆也停在对应 km/h，从那儿拖动就平滑过渡到自定义。
struct CustomSpeedSlider: View {
    let mode: MovementMode
    @Binding var speed: MovementSpeed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("自定义", systemImage: "slider.horizontal.3")
                    .font(.subheadline)
                    .foregroundStyle(speed.isCustom ? Color.wlocAccent : .secondary)
                Spacer(minLength: 8)
                Text(String(format: "%.1f km/h", speed.kilometresPerHour))
                    .font(.caption)
                    .fontWeight(speed.isCustom ? .semibold : .regular)
                    .foregroundStyle(speed.isCustom ? Color.wlocAccent : .secondary)
                    .monospacedDigit()
            }
            Slider(value: kmhBinding, in: mode.customSpeedRange, step: mode.customSpeedStep)
                .accessibilityLabel("自定义速度")
                .accessibilityValue(String(format: "%.1f 公里每小时", speed.kilometresPerHour))
        }
    }

    /// 滑杆绑定 km/h：读时把当前速度夹进本方式范围，写时切成自定义档。
    private var kmhBinding: Binding<Double> {
        Binding(
            get: {
                min(
                    mode.customSpeedRange.upperBound,
                    max(mode.customSpeedRange.lowerBound, speed.kilometresPerHour)
                )
            },
            set: { speed = MovementMode.customSpeed(kmh: $0) }
        )
    }
}
