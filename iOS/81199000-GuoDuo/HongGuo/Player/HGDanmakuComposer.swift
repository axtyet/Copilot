import SwiftUI
import UIKit

/// 剧名上面的「弹」：点了弹出发弹幕输入栏，设置 → 弹幕里可以关
enum HGDanmakuEntry {
    static let key = "hg.danmaku.entry.v1"
    static let defaultOn = true
}

struct HGDanmakuEntryButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text("弹").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).contentShape(Circle()).ddMediaGlassCircle()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("发弹幕")
        .accessibilityIdentifier("hg.danmaku.entry")
    }
}

/// 发弹幕输入栏：贴着键盘，一排快捷表情，笑脸键展开全部表情。
/// 单独盖一层，键盘起落不会顶动底下的播放页
struct HGDanmakuComposer: View {
    @Binding var text: String
    @Binding var danmakuOn: Bool
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = HGEmojiInput()
    @State private var showEmoji = false

    private static let limit = 100

    private var count: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).count }
    private var canSend: Bool { count > 0 && count <= Self.limit }

    /// 播放页固定深色，这里跟 App 外观走，和键盘同一个明暗
    private var scheme: ColorScheme {
        let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow
        return w?.traitCollection.userInterfaceStyle == .light ? .light : .dark
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)
            VStack(spacing: 12) {
                inputRow
                HGEmojiQuickRow(input: input)
                if showEmoji { HGEmojiPanel(input: input) }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous)
                    .fill(HGTheme.surface)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.colorScheme, scheme)
        .dyDisableVerticalToolbar()
        .onChange(of: input.focused) { _, on in if on { showEmoji = false } }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { danmakuOn.toggle() } label: {
                Text("弹").font(.system(size: 19, weight: .bold))
                    .foregroundStyle(danmakuOn ? HGTheme.textPrimary : HGTheme.textTertiary)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: danmakuOn ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white, danmakuOn ? HGTheme.accent : HGTheme.textTertiary)
                            .offset(x: 6, y: 3)
                    }
                    .frame(width: 34, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel(danmakuOn ? "关闭弹幕" : "打开弹幕")
            .accessibilityIdentifier("hg.danmaku.composer.toggle")

            HStack(alignment: .bottom, spacing: 2) {
                HGEmojiTextView(text: $text, input: input, onSend: send)
                    .overlay(alignment: .leading) {
                        if text.isEmpty {
                            Text("发条友善的弹幕吧").font(.system(size: 16)).foregroundStyle(HGTheme.textTertiary)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                if count > Self.limit {
                    Text("\(count)/\(Self.limit)").font(.caption2.monospacedDigit()).foregroundStyle(HGTheme.accent)
                        .frame(height: 40)
                }
                Button(action: toggleEmoji) {
                    Image(systemName: showEmoji ? "keyboard" : "face.smiling").font(.system(size: 21))
                        .foregroundStyle(HGTheme.textPrimary)
                        .frame(width: 38, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel(showEmoji ? "键盘" : "表情")
                .accessibilityIdentifier("hg.danmaku.composer.emoji")
            }
            .padding(.leading, 12).padding(.trailing, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(HGTheme.tileOffFill))

            Button(action: send) {
                Text("发表").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 15).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HGTheme.accent.opacity(canSend ? 1 : 0.35)))
                    .frame(height: 40)
            }
            .disabled(!canSend)
            .accessibilityIdentifier("hg.danmaku.composer.send")
        }
        .buttonStyle(.plain)
    }

    private func toggleEmoji() {
        if showEmoji { input.focus() } else { showEmoji = true; input.blur() }
    }

    private func send() {
        guard canSend else { return }
        dismiss()
        onSend()
    }
}

/// 一排快捷表情
struct HGEmojiQuickRow: View {
    let input: HGEmojiInput
    private static let quick = ["捂脸", "笑哭", "偷笑", "送花", "鼓掌", "爱慕", "爽"]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.quick, id: \.self) { HGEmojiKey(name: $0, side: 30, input: input).frame(maxWidth: .infinity) }
        }
        .buttonStyle(.plain)
    }
}

/// 全部表情，右下角退格
struct HGEmojiPanel: View {
    let input: HGEmojiInput
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 10) {
                ForEach(HGEmoji.names, id: \.self) { HGEmojiKey(name: $0, side: 32, input: input) }
            }
            .padding(.bottom, 44)
        }
        .frame(height: 250)
        .overlay(alignment: .bottomTrailing) {
            Button { input.backspace() } label: {
                Image(systemName: "delete.left").font(.system(size: 18)).foregroundStyle(HGTheme.textPrimary)
                    .frame(width: 52, height: 38)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HGTheme.surfaceHigh))
            }
            .accessibilityLabel("删除")
            .accessibilityIdentifier("hg.danmaku.composer.delete")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hg.danmaku.composer.panel")
    }
}

private struct HGEmojiKey: View {
    let name: String
    let side: CGFloat
    let input: HGEmojiInput
    var body: some View {
        if let img = HGEmoji.image(named: name) {
            Button { input.insert("[\(name)]") } label: {
                Image(uiImage: img).resizable().scaledToFit().frame(width: side, height: side)
                    .frame(minWidth: 40, minHeight: 38).contentShape(Rectangle())
            }
            .accessibilityLabel(name)
        }
    }
}

/// 输入框的遥控：插表情、退格、收放键盘
@MainActor @Observable final class HGEmojiInput {
    fileprivate(set) var focused = false
    @ObservationIgnored fileprivate weak var view: UITextView?

    func focus() { view?.becomeFirstResponder() }
    func blur() { view?.resignFirstResponder() }

    func insert(_ token: String) {
        guard let v = view else { return }
        v.unmarkText()
        let piece = HGEmoji.attributed(token, font: HGEmojiTextView.font, attributes: HGEmojiTextView.attributes)
        let at = v.selectedRange
        v.textStorage.replaceCharacters(in: at, with: piece)
        v.selectedRange = NSRange(location: at.location + piece.length, length: 0)
        v.typingAttributes = HGEmojiTextView.attributes
        v.delegate?.textViewDidChange?(v)
        v.scrollRangeToVisible(v.selectedRange)
    }

    func backspace() {
        guard let v = view else { return }
        v.deleteBackward()
        v.delegate?.textViewDidChange?(v)
    }
}

/// 能显示表情图的输入框；对外的文字里表情仍是 [捂脸] 这种记号
struct HGEmojiTextView: UIViewRepresentable {
    @Binding var text: String
    let input: HGEmojiInput
    var label = "弹幕内容"
    var autoFocus = true
    let onSend: () -> Void

    static let font = UIFont.systemFont(ofSize: 16)
    static var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: UIColor.label] }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = AutoFocusTextView()
        v.done = !autoFocus
        v.backgroundColor = .clear
        v.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        v.textContainer.lineFragmentPadding = 0
        v.showsVerticalScrollIndicator = false
        v.returnKeyType = .send
        v.enablesReturnKeyAutomatically = true
        v.tintColor = UIColor(HGTheme.accent)
        v.attributedText = HGEmoji.attributed(text, font: Self.font, attributes: Self.attributes)
        v.typingAttributes = Self.attributes
        v.delegate = context.coordinator
        v.accessibilityIdentifier = "hg.danmaku.send.field"
        v.accessibilityLabel = label
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        input.view = v
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) { context.coordinator.parent = self }

    /// 一行起步，最多长到三行，再多就在框里滚
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        let h = uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        return CGSize(width: w, height: min(max(40, ceil(h)), 80))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: HGEmojiTextView
        init(_ p: HGEmojiTextView) { parent = p }

        func textViewDidChange(_ v: UITextView) {
            if v.markedTextRange == nil { v.typingAttributes = HGEmojiTextView.attributes }
            let plain = HGEmoji.plain(v.attributedText)
            if parent.text != plain { parent.text = plain }
        }
        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText t: String) -> Bool {
            if t == "\n" { parent.onSend(); return false }
            return true
        }
        func textViewDidBeginEditing(_ v: UITextView) { parent.input.focused = true }
        func textViewDidEndEditing(_ v: UITextView) { parent.input.focused = false }
    }

    /// 一进窗口就弹键盘，只弹一次
    private final class AutoFocusTextView: UITextView {
        var done = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !done else { return }
            done = true
            DispatchQueue.main.async { [weak self] in self?.becomeFirstResponder() }
        }
    }
}
