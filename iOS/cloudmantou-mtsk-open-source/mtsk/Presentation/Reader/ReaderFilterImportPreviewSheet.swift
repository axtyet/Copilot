import SwiftUI

struct ReaderFilterImportPreviewSheet: View {
    let preview: ReaderFilterRuleCodec.ImportPreview
    var isImporting = false
    let onCancel: () -> Void
    let onImport: () -> Void

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    Text("识别到 \(preview.rules.count) 条文字或正则规则。")
                    ForEach(preview.skipMessages, id: \.self) { message in
                        Text(message).foregroundStyle(.secondary)
                    }
                }
                if !preview.rules.isEmpty {
                    Section("规则") {
                        ForEach(preview.rules) { rule in
                            Text(rule.displayName).lineLimit(2)
                        }
                    }
                }
            }
            .navigationTitle("规则导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(preview.rules.isEmpty ? "关闭" : "取消", action: onCancel)
                        .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !preview.rules.isEmpty {
                        Button("确认导入", action: onImport)
                            .disabled(isImporting)
                            .accessibilityIdentifier("reader.filter.importConfirm")
                    }
                }
            }
            .interactiveDismissDisabled(isImporting)
        }
    }
}
