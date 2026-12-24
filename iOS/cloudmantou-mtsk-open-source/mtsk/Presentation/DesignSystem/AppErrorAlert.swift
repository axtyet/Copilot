import SwiftUI

extension View {
    /// 统一的原生单按钮错误提示：消息非空时展示，点「好」或系统关闭时清空绑定。
    func appErrorAlert(
        _ title: LocalizedStringKey,
        message: Binding<String?>
    ) -> some View {
        alert(
            title,
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                message.wrappedValue = nil
            }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
