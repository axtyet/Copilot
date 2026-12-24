import CoreLocation
import SwiftUI

/// 地图上的天气角标：一朵云加当前气温，一小块玻璃，样子照苹果地图。长按弹出天气卡。
struct WeatherBadge: View {
    let snapshot: WeatherSnapshot
    let onLongPress: () -> Void

    @GestureState private var isPressed = false
    @State private var fireCount = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        HStack(spacing: 5) {
            Image(systemName: snapshot.condition.symbol)
                .symbolRenderingMode(.multicolor)
                .font(.title3)
            Text("\(snapshot.temperature)°")
                .font(.title3.weight(.medium))
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // 与左边连接状态徽章等高，两个并排时不一高一矮
        .frame(minHeight: 44)
        .glassEffect(.regular, in: shape)
        .contentShape(shape)
        .scaleEffect(isPressed ? 0.94 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.65), value: isPressed)
        // 用底层的 LongPressGesture，不用 onLongPressGesture：后者在 iOS 18 有过长按失灵的已知问题，
        // 侧栏的长按选择用的也是这一套。按下的状态交给 GestureState，松手或被打断都会自动复位
        .gesture(
            LongPressGesture(minimumDuration: 0.35)
                .updating($isPressed) { value, state, _ in
                    state = value
                }
                .onEnded { _ in
                    fireCount += 1
                    onLongPress()
                }
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: fireCount)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("天气，\(snapshot.condition.text)，\(snapshot.temperature)度")
        .accessibilityHint("长按查看详情")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "查看天气详情", onLongPress)
    }
}

/// 天气卡本体：城市与天气、大号气温、最高最低，下面一行逐小时，底部署名。
struct WeatherCard: View {
    let snapshot: WeatherSnapshot
    let placeName: String
    /// 眼下没有定位（正在连接、停止中），显示的是上一个定位处的天气。
    let isLastKnown: Bool
    let refreshFailed: Bool

    var body: some View {
        VStack(spacing: 16) {
            header

            Rectangle()
                .fill(.primary.opacity(0.14))
                .frame(height: 0.5)

            hourly

            footer
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .accessibilityElement(children: .combine)
    }

    /// 城市名独占第一行，天气与气温在它下面左右分开：名字再长也不会去挤右边的大号气温
    /// （早先两者并排，「中国湖北省恩施土家族苗族自治州」把右栏挤窄，「22°」折成了两行）。
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(placeName)
                .font(.title3.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: snapshot.condition.symbol)
                            .symbolRenderingMode(.multicolor)
                        Text(snapshot.condition.text)
                    }
                    .font(.subheadline)
                    .lineLimit(1)

                    if let rainChance = snapshot.rainChance {
                        Text("降水概率：\(rainChance)%")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                // 右栏按内容定宽、不许折行：气温和最高最低永远完整显示
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(snapshot.temperature)°")
                        .font(.system(size: 60, weight: .thin))
                        .monospacedDigit()
                    Text("最高 \(snapshot.high)° 最低 \(snapshot.low)°")
                        .font(.footnote.weight(.medium))
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var hourly: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(snapshot.slots) { slot in
                VStack(spacing: 9) {
                    Text(slot.label)
                        .font(.footnote.weight(slot.kind == .now ? .bold : .regular))
                        .foregroundStyle(slot.kind == .now ? .primary : .secondary)
                    Image(systemName: slot.condition.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.title3)
                        .frame(height: 26)
                    Text(slot.temperature.map { "\($0)°" } ?? slot.caption ?? "")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if isLastKnown {
                Text("上次定位处的天气")
            } else if refreshFailed {
                Text("刚才没刷新成功，显示的是之前的数据")
            }
            Spacer(minLength: 8)
            Link("天气数据 Open-Meteo.com", destination: URL(string: "https://open-meteo.com/")!)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

/// 天气角标的开关、当前定位同步、天气卡的弹出，都收在这一个修饰符里：
/// `HomeView` 的主体已经很长，少挂几个 `onChange` 能少给编译器添负担。
///
/// 显式标 `@MainActor`：`sync()` 要同步调用主线程隔离的 `WeatherViewModel`，
/// `ViewModifier` 本身未必继承主线程隔离，不标的话 Swift 5 模式下也是硬错误。
@MainActor
private struct WeatherLayer: ViewModifier {
    let weather: WeatherViewModel
    @Binding var isPresented: Bool
    let isEnabled: Bool
    /// 用户当前的定位（地图坐标）：模拟时是模拟的位置，否则是真实位置；
    /// 正在连接、停止中、真实位置还没拿到时是 nil，天气沿用上一个位置。
    let location: CLLocationCoordinate2D?
    let reduceMotion: Bool

    @Environment(\.scenePhase) private var scenePhase

    /// 取整到 0.01°（约 1 公里）当比较用的键：位置在这个范围内晃动不算变了。
    private var locationKey: String? {
        location.map { String(format: "%.2f,%.2f", $0.latitude, $0.longitude) }
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                // 容器常驻、里面的子视图按条件出现：这样暗幕和卡片各带各的 transition 才可靠
                ZStack {
                    if isPresented, isEnabled, let snapshot = weather.snapshot {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea()
                            .onTapGesture(perform: dismiss)
                            .accessibilityHidden(true)
                            .transition(.opacity)

                        WeatherCard(
                            snapshot: snapshot,
                            placeName: weather.placeName ?? "当前位置",
                            isLastKnown: location == nil,
                            refreshFailed: weather.lastRefreshFailed
                        )
                        .padding(.horizontal, 20)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                        .accessibilityAction(.escape, dismiss)
                    }
                }
            }
            .task(id: isEnabled) {
                guard isEnabled else { return }
                sync()
                // 停在前台不动时每刻钟补查一次，别让角标上的气温越放越旧
                while !Task.isCancelled {
                    // 睡着时被取消（开关关了、界面走了）就直接退出，别在取消的瞬间再刷一次
                    do { try await Task.sleep(for: .seconds(15 * 60)) } catch { break }
                    await weather.refreshIfNeeded()
                }
            }
            .onChange(of: locationKey) { _, _ in sync() }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { isPresented = false }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, isEnabled else { return }
                Task { await weather.refreshIfNeeded() }
            }
            .onChange(of: isPresented) { _, presented in
                guard presented else { return }
                Task { await weather.refreshIfNeeded() }
            }
    }

    /// 有当前定位就换锚点；没有（正在连接、停止中）就沿用上一个锚点，只在数据过期时补查。
    private func sync() {
        guard isEnabled else { return }
        if let location {
            weather.updateAnchor(location)
        } else {
            Task { await weather.refreshIfNeeded() }
        }
    }

    private func dismiss() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.88)) {
            isPresented = false
        }
    }
}

extension View {
    /// 挂上天气：角标要靠它同步用户当前的定位，长按弹出的天气卡也画在它的覆盖层里。
    func weatherLayer(
        weather: WeatherViewModel,
        isPresented: Binding<Bool>,
        isEnabled: Bool,
        location: CLLocationCoordinate2D?,
        reduceMotion: Bool
    ) -> some View {
        modifier(WeatherLayer(
            weather: weather,
            isPresented: isPresented,
            isEnabled: isEnabled,
            location: location,
            reduceMotion: reduceMotion
        ))
    }
}
