import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ReaderDictionaryRulesView: View {
    @ObservedObject private var store = ReaderDictionaryRuleStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var preview: ReaderDictionaryRule.Preview?
    @State private var error: String?

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    Button("导入 Legado 词典规则") { importing = true }
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("支持 HTTPS 查询地址、选词占位符和 CSS 文本选择器。查词时会将所选内容发送给你点选的词典。")
                }
                ForEach($store.rules) { $rule in
                    Toggle(isOn: $rule.enabled) {
                        VStack(alignment: .leading) {
                            Text(rule.name)
                            Text(rule.site).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { store.rules.remove(atOffsets: $0) }
            }
            .navigationTitle("词典规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= ReaderFilterURLImporter.maxPayloadBytes else {
                    throw LocalBookImportError.invalid("词典规则文件过大或无法读取。")
                }
                preview = try ReaderDictionaryRule.preview(Data(contentsOf: url))
                error = nil
            } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $preview) { preview in
            CompatibleNavigationRoot {
                List {
                    if preview.skipped > 0 { Text("跳过 \(preview.skipped) 条无效、重复或不支持的规则。") }
                    ForEach(preview.rules) { rule in
                        VStack(alignment: .leading) {
                            Text(rule.name)
                            Text(rule.site).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("词典规则导入预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { self.preview = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确认导入") {
                            store.importRules(preview.rules)
                            self.preview = nil
                        }
                        .disabled(preview.rules.isEmpty)
                    }
                }
            }
        }
    }
}

@MainActor
enum ReaderDictionaryPresenter {
    /// `contextText` 来自调用方（选区菜单所在的 UIKit 容器），已经用
    /// `ReadingAIContextBuilder.boundedPrecedingContext` 截断到选区为止——传 nil 时
    /// AI 解释入口不会出现（没有可用上下文，强行调用意义不大）。
    static func present(term: String, contextText: String? = nil, from presenter: UIViewController) {
        let rules = ReaderDictionaryRuleStore.shared.rules.filter(\.enabled)
        let offersAI = contextText != nil && OnDeviceReadingAIService.isAvailable
        if rules.isEmpty && !offersAI {
            presenter.present(UIReferenceLibraryViewController(term: term), animated: true)
        } else {
            presenter.present(
                UIHostingController(rootView: ReaderDictionaryLookupView(
                    term: term, rules: rules, contextText: offersAI ? contextText : nil
                )),
                animated: true
            )
        }
    }
}

private struct ReaderDictionaryLookupView: View {
    private enum LookupSource: Identifiable {
        case rule(ReaderDictionaryRule)
        case ai

        var id: String {
            switch self {
            case .rule(let rule): return "rule-\(rule.id)"
            case .ai: return "ai"
            }
        }
    }

    let term: String
    let rules: [ReaderDictionaryRule]
    /// 结合上文解释用的上下文；nil 时不显示 AI 入口。
    let contextText: String?
    @Environment(\.dismiss) private var dismiss
    @State private var selected: LookupSource?
    @State private var response: String?
    @State private var isLoading = false
    @State private var showsNative = false

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    Button("系统词典") { showsNative = true }
                    if let contextText {
                        Button {
                            response = nil
                            selected = .ai
                        } label: {
                            Label("AI 解释（结合上文）", systemImage: "sparkles")
                        }
                        .accessibilityIdentifier("reader.dictionary.ai")
                        .disabled(contextText.isEmpty)
                    }
                    ForEach(rules) { rule in
                        Button {
                            response = nil
                            selected = .rule(rule)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(rule.name)
                                Text(rule.site).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("选中词典后会将所选内容发送给该站点；AI 解释仅使用本机已读取的上下文，完全在设备端运行。")
                }
                if isLoading { ProgressView() }
                if let response { Text(response).textSelection(.enabled) }
            }
            .navigationTitle("词典")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .sheet(isPresented: $showsNative) { NativeDictionary(term: term) }
        .task(id: selected?.id) {
            guard let lookup = selected else { return }
            isLoading = true
            defer { if selected?.id == lookup.id { isLoading = false } }
            do {
                let text: String
                switch lookup {
                case .rule(let rule):
                    text = try await rule.lookup(word: term)
                case .ai:
                    text = try await OnDeviceReadingAIService.explainTerm(term, context: contextText ?? "")
                }
                if !Task.isCancelled, selected?.id == lookup.id { response = text }
            } catch {
                if !Task.isCancelled, selected?.id == lookup.id { response = error.localizedDescription }
            }
        }
    }
}

private struct NativeDictionary: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
