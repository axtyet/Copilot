import SwiftUI
import UIKit

enum LocalBookEditField: Hashable { case title, introduction }

struct LocalBookEditAction: ViewModifier {
    let field: LocalBookEditField
    @Binding var active: LocalBookEditField?
    let viewModel: BookDetailViewModel
    @ObservedObject var keyboardScroll: LocalBookEditorScroll
    var titleFont: UIFont = .preferredFont(forTextStyle: .headline)
    var titleColor: Color = .primary
    var titleAlignment: NSTextAlignment = .natural
    @State private var textHeight: CGFloat = 0

    private struct Target {
        let initialText: String
        let isLocalBook: Bool
    }

    /// 书名只允许修改本地书；简介对本地书和书架内在线书使用同一套原位编辑器。
    private var target: Target? {
        if let book = viewModel.localBook {
            return Target(
                initialText: field == .title ? book.title : (book.introduction ?? ""),
                isLocalBook: true
            )
        }
        guard field == .introduction, viewModel.isInBookshelf,
              let detail = viewModel.displayDetail else { return nil }
        return Target(initialText: detail.desc ?? "", isLocalBook: false)
    }

    private var accessibilityPrefix: String {
        target?.isLocalBook == false ? "detail.online" : "detail.local"
    }

    func body(content: Content) -> some View {
        if let target {
            Group {
                if active == field {
                    LocalBookInlineEditor(
                        field: field, active: $active, initialText: target.initialText,
                        textHeight: textHeight, keyboardScroll: keyboardScroll,
                        identifierPrefix: target.isLocalBook ? "detail.local" : "detail.online",
                        titleFont: titleFont, titleColor: titleColor, titleAlignment: titleAlignment
                    ) { text in
                        switch field {
                        case .title:
                            try await viewModel.renameLocalBook(to: text)
                        case .introduction:
                            if target.isLocalBook {
                                try await viewModel.updateLocalIntroduction(text)
                            } else {
                                try await viewModel.updateOnlineIntroduction(text)
                            }
                        }
                    }
                } else {
                    Button {
                        keyboardScroll.begin(field)
                        active = field
                    } label: {
                        content
                            .background {
                                GeometryReader { geometry in
                                    Color.clear
                                        .onAppear { textHeight = geometry.size.height }
                                        .onChangeCompat(of: geometry.size.height) { textHeight = $0 }
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(active != nil)
                    .accessibilityHint(field == .title ? "修改书名" : "编辑简介")
                    .accessibilityIdentifier(field == .title ? "\(accessibilityPrefix).editTitle" : "\(accessibilityPrefix).editIntroduction")
                }
            }
            .background { LocalBookEditorScrollAnchor(field: field, keyboardScroll: keyboardScroll) }
        } else {
            content
        }
    }
}

private struct LocalBookInlineEditor: View {
    let field: LocalBookEditField
    @Binding var active: LocalBookEditField?
    let initialText: String
    let textHeight: CGFloat
    @ObservedObject var keyboardScroll: LocalBookEditorScroll
    let identifierPrefix: String
    let titleFont: UIFont
    let titleColor: Color
    let titleAlignment: NSTextAlignment
    let onSave: @MainActor (String) async throws -> Void
    @State private var draft = InlineDraft()
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if field == .title {
                TitleTextField(initialText: initialText, draft: draft,
                               identifier: "\(identifierPrefix).titleText",
                               font: titleFont, color: UIColor(titleColor), alignment: titleAlignment,
                               onFocus: { keyboardScroll.begin(.title) }, onSubmit: save,
                               onEnd: { if !saving, active == .title { close() } })
                    .frame(height: max(textHeight, titleFont.lineHeight))
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(!saving)
            } else {
                let originalHeight = textHeight > 0 ? textHeight : UIFont.preferredFont(forTextStyle: .body).lineHeight
                IntroductionTextView(initialText: initialText, draft: draft,
                                     identifier: "\(identifierPrefix).introductionText",
                                     onFocus: { keyboardScroll.begin(.introduction) })
                    .frame(height: min(originalHeight, keyboardScroll.maxIntroductionHeight ?? originalHeight))
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(!saving)
            }
            if let message {
                Text(verbatim: message).font(.footnote).foregroundStyle(.red)
            }
            if field == .introduction {
                HStack(spacing: 4) {
                    Button("取消", action: close)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                    Spacer(minLength: 0)
                    Button(action: save) {
                        Text("保存").opacity(saving ? 0 : 1)
                            .overlay { if saving { ProgressView().tint(.white) } }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .disabled(saving)
            }
        }
    }

    private func close() {
        active = nil
        draft.editor?.resignFirstResponder()
        keyboardScroll.end(field)
    }

    private func save() {
        guard !saving, let editor = draft.editor else { return }
        guard editor.markedTextRange == nil else {
            message = String(localized: "请先完成输入法选词，再保存。")
            return
        }
        guard let range = editor.textRange(from: editor.beginningOfDocument, to: editor.endOfDocument),
              var text = range.isEmpty ? "" : editor.text(in: range) else {
            message = String(localized: "无法读取输入内容，请重试。")
            return
        }
        if field == .title {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { message = String(localized: "书名不能为空。"); return }
            if text == initialText { close(); return }
        }
        message = nil
        saving = true
        Task { @MainActor in
            do {
                try await onSave(text)
                close()
            } catch {
                saving = false
                message = error.localizedDescription
            }
        }
    }
}

@MainActor private final class InlineDraft {
    weak var editor: (UIView & UITextInput)?
}

private struct TitleTextField: UIViewRepresentable {
    let initialText: String
    let draft: InlineDraft
    let identifier: String
    let font: UIFont
    let color: UIColor
    let alignment: NSTextAlignment
    let onFocus: @MainActor () -> Void
    let onSubmit: @MainActor () -> Void
    let onEnd: @MainActor () -> Void

    func makeUIView(context: Context) -> UITextField {
        let editor = UITextField()
        editor.text = initialText
        editor.placeholder = String(localized: "书名")
        editor.accessibilityIdentifier = identifier
        editor.borderStyle = .none
        editor.backgroundColor = .clear
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.returnKeyType = .done
        editor.delegate = context.coordinator
        draft.editor = editor
        DispatchQueue.main.async { [weak editor] in editor?.becomeFirstResponder() }
        return editor
    }

    func updateUIView(_ editor: UITextField, context: Context) {
        if editor.font != font { editor.font = font }
        if editor.textColor != color { editor.textColor = color }
        if editor.textAlignment != alignment { editor.textAlignment = alignment }
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: TitleTextField
        init(_ parent: TitleTextField) { self.parent = parent }

        func textFieldDidBeginEditing(_ textField: UITextField) { parent.onFocus() }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            // Return can belong to the current input method while a candidate is still marked.
            guard textField.markedTextRange == nil else { return true }
            parent.onSubmit()
            return false
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            DispatchQueue.main.async { [weak self] in self?.parent.onEnd() }
        }
    }
}

/// UITextView owns the draft so SwiftUI updates do not overwrite marked text or reset the caret.
private struct IntroductionTextView: UIViewRepresentable {
    let initialText: String
    let draft: InlineDraft
    let identifier: String
    let onFocus: @MainActor () -> Void

    func makeUIView(context: Context) -> UITextView {
        let editor = UITextView()
        editor.backgroundColor = .clear
        editor.font = .preferredFont(forTextStyle: .subheadline)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = .zero
        editor.textContainer.lineFragmentPadding = 0
        editor.keyboardDismissMode = .interactive
        editor.alwaysBounceVertical = true
        editor.text = initialText
        editor.accessibilityLabel = String(localized: "书籍简介")
        editor.accessibilityIdentifier = identifier
        editor.delegate = context.coordinator
        draft.editor = editor
        DispatchQueue.main.async { [weak editor] in editor?.becomeFirstResponder() }
        return editor
    }

    func updateUIView(_ editor: UITextView, context: Context) { context.coordinator.onFocus = onFocus }

    func makeCoordinator() -> Coordinator { Coordinator(onFocus: onFocus) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onFocus: @MainActor () -> Void
        init(onFocus: @escaping @MainActor () -> Void) { self.onFocus = onFocus }
        func textViewDidBeginEditing(_ textView: UITextView) { onFocus() }
    }
}
