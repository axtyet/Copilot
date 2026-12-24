import CoreLocation
import SwiftUI
import UIKit

struct LocationSelectionCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let location: LocationTarget?
    let lastLocation: LocationTarget?
    let isFavourite: Bool
    let isAvailable: Bool
    let unavailableReason: String
    let sessionPhase: DeviceSessionPhase
    let isPreviewingWalkingRoute: Bool
    /// 预览的第一步：在等「我的位置」定位。
    let isLocatingRouteOrigin: Bool
    let walkingRouteError: String?
    /// 手动设的路线起点；nil 时按会话状态自动取。
    let routeOrigin: LocationTarget?
    /// 起点离终点多远；「我的位置」还没定到时为 nil。
    let routeOriginDistance: CLLocationDistance?
    /// 当前的移动方式与速度，例如「步行 5.0 km/h」。写在预览按钮上，省得为看一眼还要点进去。
    let movementSummary: String
    /// WLOC 会话的生效状态；非 WLOC 会话传 nil。
    let wlocConfirmed: Bool?
    /// 等待系统采用超时，正在后台自动刷新定位。
    let wlocNeedsLocationRefresh: Bool
    /// 停止模拟后的真实定位恢复状态。
    let wlocRestoringRealLocation: Bool
    let wlocNeedsRestoreRefresh: Bool
    let wlocRealLocationRestoredNotice: Bool
    let onToggleFavourite: () -> Void
    /// 已收藏的点可以改备注。
    let onEditRemark: () -> Void
    let onClearSelection: () -> Void
    let onDismissLast: () -> Void
    let onResumeLast: () -> Void
    let onPreviewWalkingRoute: () -> Void
    let onSetRouteOrigin: () -> Void
    let onClearRouteOrigin: () -> Void
    let onStart: () -> Void
    let onStop: () -> Void
    let onLaunchLocationRefresh: () -> Void

    @State private var didCopyCoordinates = false
    /// 刚复制过的坐标行（按标题区分），短暂显示对勾。
    @State private var copiedCoordinateTitle: String?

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

    @ViewBuilder
    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let location {
                locationHeader(for: location)

                coordinateReadout(for: location)

                actionButtons

                if canPreviewWalkingRoute {
                    VStack(spacing: 0) {
                        routeOriginMenu(destination: location)

                        Divider()

                        Button(action: onPreviewWalkingRoute) {
                            HStack(spacing: 10) {
                                if isPreviewingWalkingRoute {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                                        .foregroundStyle(.wlocAccentDeep)
                                }
                                Text(previewButtonTitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isPreviewingWalkingRoute)
                    }
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if let walkingRouteError {
                    Text(walkingRouteError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if wlocNeedsRestoreRefresh || wlocRestoringRealLocation || wlocRealLocationRestoredNotice {
                    wlocRestoreStatusView
                } else if showsStatusRow, case .active = sessionPhase, let wlocConfirmed {
                    wlocStatusBanner(confirmed: wlocConfirmed)
                } else if showsStatusRow {
                    statusRow
                }

            } else {
                if wlocNeedsRestoreRefresh || wlocRestoringRealLocation || wlocRealLocationRestoredNotice {
                    wlocRestoreStatusView
                } else {
                HStack(spacing: 14) {
                    Image(systemName: "hand.tap")
                        .font(.title2)
                        .foregroundStyle(.wlocAccentDeep)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(routeOrigin == nil ? "选择位置" : "选择终点")
                            .font(.headline)
                        Text(selectionHint)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if routeOrigin != nil {
                    Button("清除起点", action: onClearRouteOrigin)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .frame(maxWidth: .infinity)
                }

                if let lastLocation {
                    resumeLastControls(lastLocation)
                }
                }
            }
        }
    }

    /// 开始 / 更新 / 停止。胶囊按钮：开始用靛蓝，更新用蓝，停止用红，照 Scripting 版底部面板。
    /// 模拟中又选了别的点时，「更新位置」和「停止位置模拟」并排。
    @ViewBuilder
    private var actionButtons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))

        layout {
            Button(action: primaryAction) {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView()
                            .tint(isShowingActiveTarget ? .white : .wlocOnAccent)
                    } else {
                        Image(systemName: primarySymbol)
                    }
                    Text(primaryTitle)
                }
                .frame(maxWidth: .infinity)
                .foregroundStyle(isShowingActiveTarget ? Color.white : Color.wlocOnAccent)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(primaryTint)
            .disabled(isPrimaryDisabled)

            if isActive && !isShowingActiveTarget {
                Button(role: .destructive, action: onStop) {
                    Label("停止位置模拟", systemImage: "location.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(.red)
            }
        }
    }

    /// 状态行：图标加文字，一眼分得出「模拟中 / 失败 / 处理中 / 真实位置」。
    private var statusRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: statusSymbol)
                .font(.subheadline)
                .foregroundStyle(statusTint)
                .accessibilityHidden(true)

            Text(statusMessage)
                .font(.caption)
                .foregroundStyle(isFailure ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// WLOC 会话的状态横幅：刷新中 / 已生效 / 等待。
    @ViewBuilder
    private func wlocStatusBanner(confirmed: Bool) -> some View {
        if wlocNeedsLocationRefresh {
            HStack(spacing: 12) {
                ProgressView()
                    .tint(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在刷新定位")
                        .font(.subheadline.weight(.semibold))
                    Text("后台自动处理，稍候即可生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("手动刷新", action: onLaunchLocationRefresh)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.indigo)
            }
            .padding(12)
            .background(Color.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.indigo.opacity(0.24), lineWidth: 0.75)
            )
        } else if confirmed {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("模拟位置已生效")
                        .font(.subheadline.weight(.semibold))
                    Text("停止即可恢复真实位置\(stopAlsoClosesTunnelSuffix)。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.green.opacity(0.28), lineWidth: 0.75)
            )
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.indigo)
                        .scaleEffect(1.15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在等待系统采用模拟位置")
                            .font(.subheadline.weight(.semibold))
                        Text("通常 1–3 秒；没生效会自动在后台刷新")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                Button(action: onLaunchLocationRefresh) {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.indigo)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.indigo.opacity(0.28), lineWidth: 0.75)
            )
        }
    }

    /// 停止模拟后的真实定位恢复横幅，样式与模拟中的 WLOC 状态横幅保持一致，放在底部面板内。
    @ViewBuilder
    private var wlocRestoreStatusView: some View {
        if wlocNeedsRestoreRefresh {
            HStack(spacing: 12) {
                ProgressView()
                    .tint(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在恢复真实定位")
                        .font(.subheadline.weight(.semibold))
                    Text("后台自动处理，稍候即可恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("手动刷新", action: onLaunchLocationRefresh)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.indigo)
            }
            .padding(12)
            .background(Color.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.indigo.opacity(0.24), lineWidth: 0.75)
            )
        } else if wlocRestoringRealLocation {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.indigo)
                        .scaleEffect(1.15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在等待真实定位恢复")
                            .font(.subheadline.weight(.semibold))
                        Text("通常几秒内恢复；没恢复会自动在后台刷新")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                Button(action: onLaunchLocationRefresh) {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(.indigo)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.indigo.opacity(0.28), lineWidth: 0.75)
            )
        } else {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("真实定位已恢复")
                        .font(.subheadline.weight(.semibold))
                    Text("已切回本机真实定位，可返回任意 App 使用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.green.opacity(0.28), lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private func locationHeader(for location: LocationTarget) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .center, spacing: 10) {
                locationSummary(for: location)
                HStack(spacing: 4) {
                    favouriteButton
                    Spacer()
                    clearSelectionAction
                }
            }
        } else {
            // 照苹果地图的地点卡：标题居中，两侧留出同样的空间；收藏在左上角，清除在右上角。
            ZStack(alignment: .top) {
                locationSummary(for: location)
                    .padding(.horizontal, 44)

                HStack(alignment: .top) {
                    favouriteButton
                    Spacer(minLength: 0)
                    clearSelectionAction
                }
            }
        }
    }

    private func locationSummary(for location: LocationTarget) -> some View {
        VStack(alignment: .center, spacing: 4) {
            Text(location.name)
                .font(.title3.weight(.bold))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)

            HStack(spacing: 7) {
                Text(locationDescription(for: location))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)

                Button {
                    copyLocation(for: location)
                } label: {
                    Image(systemName: didCopyCoordinates ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(didCopyCoordinates ? .green : .wlocAccentDeep)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(didCopyCoordinates ? "位置已复制" : "复制位置")

                remarkButton
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 收藏开关，放在卡片左上角（圆形按钮）。
    private var favouriteButton: some View {
        Button(action: onToggleFavourite) {
            Image(systemName: isFavourite ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(isFavourite ? .pink : .secondary)
                .frame(width: 40, height: 40)
                .background(Color.primary.opacity(0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavourite ? "取消收藏" : "加入收藏")
    }

    /// 已收藏的点可以改备注，放在地址行里，紧挨着复制按钮。
    @ViewBuilder
    private var remarkButton: some View {
        if isFavourite {
            Button(action: onEditRemark) {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.wlocAccentDeep)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("修改备注")
        }
    }

    /// 清除已选位置，放在卡片右上角（圆形按钮）。
    @ViewBuilder
    private var clearSelectionAction: some View {
        if canClearSelection {
            Button(action: onClearSelection) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除已选位置")
        }
    }

    /// 坐标读数。地图上点出来的是地图坐标系（大陆为 GCJ-02），下发给设备、别的定位工具认的是
    /// WGS-84，国内两者差几百米；境外相同，只显示一行。照 Scripting 版底部面板的写法。
    @ViewBuilder
    private func coordinateReadout(for location: LocationTarget) -> some View {
        let device = CoordinateConverter.coordinateForDevice(
            latitude: location.latitude,
            longitude: location.longitude
        )
        let isSame = abs(device.latitude - location.latitude) < 1e-6
            && abs(device.longitude - location.longitude) < 1e-6

        VStack(spacing: 0) {
            if !isSame {
                coordinateRow(title: "GCJ-02", latitude: location.latitude, longitude: location.longitude)
                Divider()
            }
            coordinateRow(title: "WGS-84", latitude: device.latitude, longitude: device.longitude)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: .infinity)
    }

    private func coordinateRow(title: String, latitude: Double, longitude: Double) -> some View {
        let text = String(format: "%.6f, %.6f", latitude, longitude)
        let didCopy = copiedCoordinateTitle == title

        return HStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)

            Text(text)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 4)

            Button {
                UIPasteboard.general.string = text
                copiedCoordinateTitle = title
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if copiedCoordinateTitle == title { copiedCoordinateTitle = nil }
                }
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(didCopy ? .green : .wlocAccentDeep)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(didCopy ? "\(title) 坐标已复制" : "复制 \(title) 坐标")
        }
    }

    @ViewBuilder
    private func resumeLastControls(_ lastLocation: LocationTarget) -> some View {
        let resumeButton = Button(action: onResumeLast) {
            Label("恢复 \(lastLocation.name)", systemImage: "arrow.clockwise")
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.wlocAccent)
        .foregroundStyle(.wlocOnAccent)
        .controlSize(.large)
        .disabled(!isAvailable || isWorking)

        let dismissButton = Button(action: onDismissLast) {
            if dynamicTypeSize.isAccessibilitySize {
                Label("关闭", systemImage: "xmark")
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityLabel("忽略上次位置建议")

        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                resumeButton
                dismissButton.frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 8) {
                resumeButton
                dismissButton
            }
        }
    }

    /// 预览路线的起点。点开可把当前选中的地点设为起点，或改回自动取。
    private func routeOriginMenu(destination: LocationTarget) -> some View {
        Menu {
            Button {
                onSetRouteOrigin()
            } label: {
                Label("把「\(destination.name)」设为起点", systemImage: "flag")
            }

            if routeOrigin != nil {
                Button {
                    onClearRouteOrigin()
                } label: {
                    Label("改用\(automaticOriginTitle)", systemImage: "location")
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "location.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("起点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(routeOrigin?.name ?? automaticOriginTitle)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                Spacer(minLength: 8)
                if let routeOriginDistance {
                    Text("距终点 " + RouteMetricFormat.distance(routeOriginDistance))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .disabled(isPreviewingWalkingRoute)
        .accessibilityLabel("路线起点：\(routeOrigin?.name ?? automaticOriginTitle)")
    }

    /// 没手动设起点时用哪里：模拟中是模拟位置，否则是真实位置。
    private var automaticOriginTitle: String {
        if case .active(let target) = sessionPhase {
            return "模拟位置（\(target.name)）"
        }
        return "我的位置"
    }

    /// 预览用的就是当前的移动方式与速度，直接写在按钮上。
    private var previewButtonTitle: String {
        guard isPreviewingWalkingRoute else {
            return movementSummary.isEmpty ? "预览移动路线" : "预览移动路线 · " + movementSummary
        }
        return isLocatingRouteOrigin ? "正在获取你的位置…" : "正在规划路线…"
    }

    private var selectionHint: String {
        guard let routeOrigin else { return "在上方搜索，或点按地图任意位置。" }
        return "起点：\(routeOrigin.name)。在上方搜索，或点按地图选择终点。"
    }

    private func locationDescription(for location: LocationTarget) -> String {
        let name = location.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = location.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subtitle.isEmpty else { return name }

        if subtitle.lowercased().hasPrefix(name.lowercased()) {
            let remainder = subtitle.dropFirst(name.count)
                .trimmingCharacters(in: CharacterSet(charactersIn: ", "))
            if !remainder.isEmpty {
                return remainder
            }
        }

        return subtitle
    }

    private func copyLocation(for location: LocationTarget) {
        let name = location.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = location.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if subtitle.isEmpty || subtitle.caseInsensitiveCompare(name) == .orderedSame {
            UIPasteboard.general.string = name
        } else if subtitle.lowercased().hasPrefix(name.lowercased()) {
            UIPasteboard.general.string = subtitle
        } else {
            UIPasteboard.general.string = "\(name), \(subtitle)"
        }
        didCopyCoordinates = true

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            didCopyCoordinates = false
        }
    }

    private var isActive: Bool {
        if case .active = sessionPhase { return true }
        return false
    }

    private var isShowingActiveTarget: Bool {
        guard
            let location,
            case .active(let activeTarget) = sessionPhase
        else { return false }
        return location.id == activeTarget.id
    }

    private var isWorking: Bool {
        switch sessionPhase {
        case .openingTunnel, .discovering, .connecting, .stopping:
            true
        case .idle, .active, .failed:
            false
        }
    }

    private var isFailure: Bool {
        if case .failed = sessionPhase { return true }
        return false
    }

    private var primaryTitle: String {
        switch sessionPhase {
        case .openingTunnel:
            "正在启用本机隧道…"
        case .discovering:
            "正在准备 WLOC 代理…"
        case .connecting:
            "正在启动位置模拟…"
        case .active:
            isShowingActiveTarget ? "停止位置模拟" : "更新位置"
        case .stopping:
            "正在停止位置模拟…"
        case .failed:
            "重试"
        case .idle:
            "开始位置模拟"
        }
    }

    private var primarySymbol: String {
        switch sessionPhase {
        case .active: isShowingActiveTarget ? "stop.circle.fill" : "location.fill"
        case .failed: "arrow.clockwise"
        case .idle: "location.fill"
        case .openingTunnel, .discovering, .connecting, .stopping: "hourglass"
        }
    }

    /// 停止用红，其余（开始、更新、重试）用淡黄主题色。
    private var primaryTint: Color {
        if isShowingActiveTarget { return .red }
        return .wlocAccent
    }

    private var isPrimaryDisabled: Bool {
        isWorking || (!isAvailable && !isActive)
    }

    private var canClearSelection: Bool {
        switch sessionPhase {
        case .idle, .failed:
            true
        case .openingTunnel, .discovering, .connecting, .active, .stopping:
            false
        }
    }

    private var canPreviewWalkingRoute: Bool {
        switch sessionPhase {
        case .idle, .active:
            true
        case .openingTunnel, .discovering, .connecting, .stopping, .failed:
            false
        }
    }

    /// 停止时是否顺带关闭 VPN，只在确实会关的时候才这么写。
    ///
    /// 用户自己在设置页开的那条隧道不关（多半是留给别的 sideload 工具共用）。
    /// 只有 wloc 为这次会话拉起来的隧道才会随会话一起收掉。
    private var stopAlsoClosesTunnelSuffix: String {
        guard LocalTunnelController.shared.willStopWithSession else { return "" }
        return "，同时自动关闭 VPN 连接"
    }

    /// 模拟中又选了别的点时，起点行已写明正在用哪里，「更新位置」写明要去哪里，状态行就不再重复。
    private var showsStatusRow: Bool {
        if case .active = sessionPhase, !isShowingActiveTarget { return false }
        return true
    }

    private var statusMessage: String {
        switch sessionPhase {
        case .idle:
            return isAvailable
                ? "开始后，停止即可恢复真实位置。"
                : unavailableReason
        case .openingTunnel:
            return "隧道就绪后会自动继续。"
        case .discovering:
            return "正在准备 WLOC 代理。"
        case .connecting:
            return "正在打开安全位置会话。"
        case .active:
            if let wlocConfirmed {
                return wlocConfirmed
                    ? "模拟位置已生效。停止即可恢复真实位置\(stopAlsoClosesTunnelSuffix)。"
                    : "正在等待系统采用模拟位置…"
            }
            return "正在使用此位置。停止即可恢复真实位置\(stopAlsoClosesTunnelSuffix)。"
        case .stopping:
            return "正在恢复这台 iPhone 的真实位置。"
        case .failed(let message):
            return message
        }
    }

    private var statusSymbol: String {
        switch sessionPhase {
        case .active:
            if wlocNeedsLocationRefresh { return "exclamationmark.triangle.fill" }
            if let wlocConfirmed { return wlocConfirmed ? "checkmark.circle.fill" : "hourglass" }
            return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .openingTunnel, .discovering, .connecting, .stopping: return "hourglass"
        case .idle: return "location.slash"
        }
    }

    private var statusTint: Color {
        switch sessionPhase {
        case .active:
            if wlocNeedsLocationRefresh { return .orange }
            if let wlocConfirmed { return wlocConfirmed ? .green : .orange }
            return .green
        case .failed: return .red
        case .openingTunnel, .discovering, .connecting, .stopping: return .orange
        case .idle: return .secondary
        }
    }

    private func primaryAction() {
        if isShowingActiveTarget {
            onStop()
        } else {
            onStart()
        }
    }
}
