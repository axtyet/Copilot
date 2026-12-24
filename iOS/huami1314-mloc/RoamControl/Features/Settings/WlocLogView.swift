import SwiftUI

/// 显示隧道扩展里 Go WLOC MITM 代理的日志。
struct WlocLogView: View {
    @State private var logText = "正在读取 WLOC 日志…"

    var body: some View {
        Group {
            if logText.isEmpty {
                ContentUnavailableView(
                    "暂无日志",
                    systemImage: "doc.text",
                    description: Text("开始模拟位置并打开地图触发定位后，这里会出现代理日志。")
                )
            } else {
                ScrollView {
                    Text(logText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("WLOC 日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                ShareLink(item: logText) {
                    Image(systemName: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    clear()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .onAppear {
            reload()
        }
    }

    private func reload() {
        LocalTunnelController.shared.fetchWlocLog { text in
            logText = text
        }
    }

    private func clear() {
        LocalTunnelController.shared.clearWlocLog()
        logText = "已清空 WLOC 日志。"
    }
}
