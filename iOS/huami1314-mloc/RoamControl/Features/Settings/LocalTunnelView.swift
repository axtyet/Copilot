import SwiftUI

/// 内置本机隧道的设置页。
///
/// 只在含隧道扩展的版本里可达——标准版的设置页不显示入口。
struct LocalTunnelView: View {
    /// 控制器取自单例，但要延迟到 `.task` 里读：`@State` 的默认值在非 MainActor
    /// 上下文求值，而控制器受 MainActor 隔离，写成默认值编译不过。
    /// 用单例是为了和快捷指令那侧操作同一份状态。
    @State private var controller: LocalTunnelController?
    @State private var interfaceInput = ""
    @State private var peerInput = ""
    @State private var addressError: String?
    @State private var isEditingAddresses = false

    var body: some View {
        List {
            if let controller {
                tunnelSection(controller)
                addressSection(controller)
            } else {
                HStack {
                    ProgressView()
                    Text("正在读取隧道配置…")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("本机隧道")
        .task {
            let controller = LocalTunnelController.shared
            self.controller = controller
            await controller.prepare()
            syncInputs(from: controller)
        }
    }

    // MARK: - 区块

    @ViewBuilder
    private func tunnelSection(_ controller: LocalTunnelController) -> some View {
        Section {
            Toggle(isOn: tunnelBinding(controller)) {
                Label("启用本机隧道", systemImage: "point.forward.to.point.capsulepath")
            }
            .disabled(isBusy(controller))

            LabeledContent("状态") {
                HStack(spacing: 6) {
                    if isBusy(controller) {
                        ProgressView().controlSize(.small)
                    }
                    Text(statusText(controller))
                        .foregroundStyle(statusColour(controller))
                }
            }
        } header: {
            Text("隧道")
        } footer: {
            Text("WLOC 代理运行在 WlocTunnel 扩展内，必须启用本机隧道才能工作。iOS 同时只允许一条 VPN 生效，启用后会顶掉正在运行的代理应用，关闭后需手动重开。")
        }
    }

    @ViewBuilder
    private func addressSection(_ controller: LocalTunnelController) -> some View {
        Section {
            if isEditingAddresses {
                TextField("本机地址", text: $interfaceInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                TextField("对端地址", text: $peerInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)

                if let addressError {
                    Text(addressError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack {
                    Button("保存") { saveAddresses(controller) }
                        .disabled(interfaceInput.isEmpty || peerInput.isEmpty)
                    Spacer()
                    Button("恢复默认", role: .destructive) {
                        controller.resetAddresses()
                        syncInputs(from: controller)
                        addressError = nil
                    }
                }
            } else {
                LabeledContent("本机地址", value: controller.interfaceAddress)
                LabeledContent("对端地址", value: controller.peerAddress)
                Button("修改地址") {
                    syncInputs(from: controller)
                    addressError = nil
                    isEditingAddresses = true
                }
            }
        } header: {
            Text("地址")
        } footer: {
            Text("本机地址与对端地址通常无需改动，改动在下次启用时生效。")
        }
    }

    // MARK: - 状态

    private func tunnelBinding(_ controller: LocalTunnelController) -> Binding<Bool> {
        Binding(
            get: { controller.status == .connected },
            set: { shouldEnable in
                if shouldEnable {
                    Task { await controller.start() }
                } else {
                    controller.stop()
                }
            }
        )
    }

    private func isBusy(_ controller: LocalTunnelController) -> Bool {
        controller.status == .connecting || controller.status == .disconnecting
    }

    private func statusText(_ controller: LocalTunnelController) -> String {
        switch controller.status {
        case .unavailable: return "当前版本不含隧道扩展"
        case .notConfigured: return "未配置"
        case .disconnected: return "已停止"
        case .connecting: return "正在启动…"
        case .connected: return "运行中"
        case .disconnecting: return "正在停止…"
        case .failed(let message): return message
        }
    }

    private func statusColour(_ controller: LocalTunnelController) -> Color {
        switch controller.status {
        case .connected: return .green
        case .failed: return .red
        default: return .secondary
        }
    }

    private func syncInputs(from controller: LocalTunnelController) {
        interfaceInput = controller.interfaceAddress
        peerInput = controller.peerAddress
    }

    private func saveAddresses(_ controller: LocalTunnelController) {
        addressError = controller.updateAddresses(
            interface: interfaceInput,
            peer: peerInput
        )
        if addressError == nil {
            isEditingAddresses = false
        }
    }
}
