import SwiftUI
import UIKit

public final class CoolapkEmojiAttachment: NSTextAttachment {
    public let token: String

    public init(token: String, image: UIImage, font: UIFont) {
        self.token = token
        super.init(data: nil, ofType: nil)
        self.image = image
        updateMetrics(for: font)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updateMetrics(for font: UIFont) {
        let size = round(font.pointSize * 1.18)
        let yOffset = round((font.capHeight - size) / 2)
        self.bounds = CGRect(x: 0, y: yOffset, width: size, height: size)
    }
}

@MainActor
public final class RichEmojiTextEditorController {
    weak var textView: RichEmojiUITextView?
    weak var coordinator: RichEmojiTextEditor.Coordinator?
    var fallbackInsert: ((String) -> Void)?
    public var isComposing: Bool = false

    public init() {}

    public func insert(_ insertion: String) {
        guard !insertion.isEmpty else { return }
        if let coordinator, let textView {
            coordinator.insertAtSelection(insertion, in: textView)
        } else {
            fallbackInsert?(insertion)
        }
    }

    public func focus() {
        textView?.becomeFirstResponder()
    }

    public func resignFocus() {
        textView?.resignFirstResponder()
    }
}

public struct RichEmojiTextEditor: UIViewRepresentable {
    public let placeholder: String
    @Binding public var text: String
    @Binding public var isFocused: Bool
    public var controller: RichEmojiTextEditorController?
    public var textStyle: UIFont.TextStyle
    public var fontSize: CGFloat?
    public var minLines: Int
    public var maxLines: Int
    public var maxLength: Int?
    public var returnKeyType: UIReturnKeyType

    public init(
        _ placeholder: String,
        text: Binding<String>,
        isFocused: Binding<Bool>,
        controller: RichEmojiTextEditorController? = nil,
        textStyle: UIFont.TextStyle = .body,
        fontSize: CGFloat? = nil,
        minLines: Int = 1,
        maxLines: Int = 5,
        maxLength: Int? = nil,
        returnKeyType: UIReturnKeyType = .default
    ) {
        self.placeholder = placeholder
        self._text = text
        self._isFocused = isFocused
        self.controller = controller
        self.textStyle = textStyle
        self.fontSize = fontSize
        self.minLines = max(1, minLines)
        self.maxLines = max(self.minLines, maxLines)
        self.maxLength = maxLength
        self.returnKeyType = returnKeyType
    }

    private var resolvedFont: UIFont {
        if let fontSize {
            return UIFont.systemFont(ofSize: fontSize)
        }
        return UIFont.preferredFont(forTextStyle: textStyle)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> RichEmojiUITextView {
        let view = RichEmojiUITextView()
        let font = resolvedFont
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = font
        view.textColor = .label
        view.tintColor = nil
        view.typingAttributes = [
            .font: font,
            .foregroundColor: UIColor.label
        ]
        view.returnKeyType = returnKeyType
        view.adjustsFontForContentSizeCategory = (fontSize == nil)
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = true
        view.showsHorizontalScrollIndicator = false
        view.alwaysBounceVertical = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)

        view.placeholderText = placeholder
        view.editorFont = font
        view.delegate = context.coordinator

        let coord = context.coordinator
        view.onAttributedMutation = { [weak coord] textView in
            coord?.handleProgrammaticMutation(in: textView)
        }

        coord.bind(controller: controller, to: view)
        coord.applyPlainText(text, to: view, preserveSelection: false)
        coord.updateScrollability(in: view)

        if isFocused {
            Task { @MainActor [weak view] in
                guard let view, view.window != nil, !view.isFirstResponder else { return }
                view.becomeFirstResponder()
            }
        }
        return view
    }

    public func updateUIView(_ uiView: RichEmojiUITextView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        coord.bind(controller: controller, to: uiView)

        let font = resolvedFont
        let fontChanged = abs((uiView.font?.pointSize ?? 0) - font.pointSize) > 0.1
        if fontChanged {
            uiView.font = font
            uiView.editorFont = font
            uiView.typingAttributes = [
                .font: font,
                .foregroundColor: UIColor.label
            ]
            coord.refreshAttachmentMetrics(in: uiView, font: font)
        }

        if uiView.placeholderText != placeholder {
            uiView.placeholderText = placeholder
        }
        if uiView.returnKeyType != returnKeyType {
            uiView.returnKeyType = returnKeyType
        }

        if coord.lastSyncedPlainText != text, Self.plainText(from: uiView.attributedText) != text {
            coord.lastSyncedPlainText = text
            coord.applyPlainText(text, to: uiView, preserveSelection: false)
        }

        uiView.updatePlaceholderVisibility()
        coord.updateScrollability(in: uiView)

        if !coord.isChangingFocus {
            if isFocused && !uiView.isFirstResponder {
                Task { @MainActor [weak uiView, weak coord] in
                    guard let uiView, let coord,
                          coord.parent.isFocused,
                          uiView.window != nil,
                          !uiView.isFirstResponder else { return }
                    uiView.becomeFirstResponder()
                }
            } else if !isFocused && uiView.isFirstResponder {
                Task { @MainActor [weak uiView, weak coord] in
                    guard let uiView, let coord,
                          !coord.parent.isFocused,
                          uiView.isFirstResponder else { return }
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: RichEmojiUITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let font = resolvedFont
        let lineHeight = ceil(font.lineHeight)
        let minHeight = lineHeight * CGFloat(minLines)
        let maxHeight = lineHeight * CGFloat(maxLines)
        let measured = ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let clamped = max(minHeight, min(measured, maxHeight))
        return CGSize(width: width, height: clamped)
    }

    public static func dismantleUIView(_ uiView: RichEmojiUITextView, coordinator: Coordinator) {
        uiView.delegate = nil
        uiView.onAttributedMutation = nil
        if coordinator.boundController?.textView === uiView {
            coordinator.boundController?.textView = nil
            coordinator.boundController?.coordinator = nil
        }
    }

    // MARK: - Plain <-> Attributed Helpers

    @MainActor
    public static func plainText(from attributed: NSAttributedString?) -> String {
        guard let attributed, attributed.length > 0 else { return "" }
        let raw = attributed.string as NSString
        var output = ""
        output.reserveCapacity(attributed.length)
        attributed.enumerateAttributes(
            in: NSRange(location: 0, length: attributed.length),
            options: []
        ) { attrs, range, _ in
            if let emoji = attrs[.attachment] as? CoolapkEmojiAttachment {
                output += emoji.token
            } else {
                let piece = raw.substring(with: range)
                if piece != "\u{FFFC}" {
                    output += piece
                }
            }
        }
        return output
    }

    @MainActor
    public static func attributedString(
        from plain: String,
        font: UIFont,
        textColor: UIColor = .label
    ) -> NSAttributedString {
        guard !plain.isEmpty else {
            return NSAttributedString(string: "", attributes: [
                .font: font,
                .foregroundColor: textColor
            ])
        }

        let result = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        var index = plain.startIndex

        while index < plain.endIndex {
            let ch = plain[index]
            if ch == "[" || ch == "(" {
                let closing: Character = (ch == "[") ? "]" : ")"
                if let close = plain[index...].firstIndex(of: closing),
                   plain.distance(from: index, to: close) <= 20 {
                    let token = String(plain[index...close])
                    if !token.contains("\n"),
                       EmojiBundleStore.isSupportedEmojiToken(token),
                       let image = EmojiBundleStore.image(named: token) {
                        let attachment = CoolapkEmojiAttachment(token: token, image: image, font: font)
                        let attr = NSMutableAttributedString(attachment: attachment)
                        attr.addAttributes(baseAttrs, range: NSRange(location: 0, length: attr.length))
                        result.append(attr)
                        index = plain.index(after: close)
                        continue
                    }
                }
            }

            var end = plain.index(after: index)
            while end < plain.endIndex, plain[end] != "[", plain[end] != "(" {
                end = plain.index(after: end)
            }
            let chunk = String(plain[index..<end])
            result.append(NSAttributedString(string: chunk, attributes: baseAttrs))
            index = end
        }

        return result
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RichEmojiTextEditor
        weak var boundController: RichEmojiTextEditorController?
        var lastSyncedPlainText: String
        var isChangingFocus = false
        var lastKnownSelection = NSRange(location: 0, length: 0)

        init(parent: RichEmojiTextEditor) {
            self.parent = parent
            self.lastSyncedPlainText = parent.text
        }

        func bind(controller: RichEmojiTextEditorController?, to textView: RichEmojiUITextView) {
            boundController = controller
            controller?.textView = textView
            controller?.coordinator = self
            controller?.fallbackInsert = { [weak self] insertion in
                guard let self else { return }
                self.parent.text += insertion
            }
        }

        func applyPlainText(_ plain: String, to textView: RichEmojiUITextView, preserveSelection: Bool) {
            let font = parent.resolvedFont
            let attr = RichEmojiTextEditor.attributedString(from: plain, font: font, textColor: .label)
            let previousSelection = textView.selectedRange
            textView.attributedText = attr
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: UIColor.label
            ]
            let newLength = (textView.attributedText?.length ?? 0)
            let targetLocation: Int
            if preserveSelection {
                targetLocation = min(previousSelection.location, newLength)
            } else {
                targetLocation = newLength
            }
            let clampedRange = NSRange(location: targetLocation, length: 0)
            textView.selectedRange = clampedRange
            lastKnownSelection = clampedRange
            textView.updatePlaceholderVisibility()
        }

        func refreshAttachmentMetrics(in textView: RichEmojiUITextView, font: UIFont) {
            let storage = textView.textStorage
            let fullRange = NSRange(location: 0, length: storage.length)
            guard fullRange.length > 0 else { return }
            storage.beginEditing()
            storage.addAttribute(.font, value: font, range: fullRange)
            storage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
                if let attachment = value as? CoolapkEmojiAttachment {
                    attachment.updateMetrics(for: font)
                }
            }
            storage.endEditing()
            textView.invalidateIntrinsicContentSize()
        }

        func insertAtSelection(_ insertion: String, in textView: RichEmojiUITextView) {
            let font = parent.resolvedFont
            let currentLength = textView.textStorage.length
            var targetRange = textView.isFirstResponder ? textView.selectedRange : lastKnownSelection
            if targetRange.location == NSNotFound || targetRange.location > currentLength {
                targetRange = NSRange(location: currentLength, length: 0)
            } else if targetRange.location + targetRange.length > currentLength {
                targetRange.length = max(0, currentLength - targetRange.location)
            }

            if let maxLength = parent.maxLength {
                let currentPlainCount = RichEmojiTextEditor.plainText(from: textView.attributedText).count
                let selectedPlainCount = RichEmojiTextEditor.plainText(
                    from: textView.attributedText.attributedSubstring(from: targetRange)
                ).count
                if currentPlainCount - selectedPlainCount + insertion.count > maxLength {
                    return
                }
            }

            let insertedAttr = RichEmojiTextEditor.attributedString(from: insertion, font: font, textColor: .label)
            textView.textStorage.beginEditing()
            textView.textStorage.replaceCharacters(in: targetRange, with: insertedAttr)
            textView.textStorage.endEditing()

            let newCaret = NSRange(location: targetRange.location + insertedAttr.length, length: 0)
            textView.selectedRange = newCaret
            lastKnownSelection = newCaret
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: UIColor.label
            ]

            syncAfterMutation(in: textView)
            textView.scrollRangeToVisible(newCaret)
        }

        func handleProgrammaticMutation(in textView: RichEmojiUITextView) {
            lastKnownSelection = textView.selectedRange
            syncAfterMutation(in: textView)
        }

        public func textViewDidBeginEditing(_ textView: UITextView) {
            isChangingFocus = true
            if !parent.isFocused {
                parent.isFocused = true
            }
            Task { @MainActor [weak self] in
                self?.isChangingFocus = false
            }
        }

        public func textViewDidEndEditing(_ textView: UITextView) {
            boundController?.isComposing = false
            lastKnownSelection = textView.selectedRange
            isChangingFocus = true
            if parent.isFocused {
                parent.isFocused = false
            }
            Task { @MainActor [weak self] in
                self?.isChangingFocus = false
            }
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            lastKnownSelection = textView.selectedRange
        }

        public func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText replacement: String
        ) -> Bool {
            guard let maxLength = parent.maxLength else { return true }
            let currentPlainCount = RichEmojiTextEditor.plainText(from: textView.attributedText).count
            let replacedPlainCount = RichEmojiTextEditor.plainText(
                from: textView.attributedText.attributedSubstring(from: range)
            ).count
            return currentPlainCount - replacedPlainCount + replacement.count <= maxLength
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard let richView = textView as? RichEmojiUITextView else { return }
            lastKnownSelection = richView.selectedRange

            let composing = richView.markedTextRange != nil
            boundController?.isComposing = composing
            if !composing {
                convertEmojiTokensInStorage(of: richView)
            }

            syncAfterMutation(in: richView)
        }

        private func syncAfterMutation(in textView: RichEmojiUITextView) {
            let plain = RichEmojiTextEditor.plainText(from: textView.attributedText)
            lastSyncedPlainText = plain
            if parent.text != plain {
                parent.text = plain
            }
            textView.updatePlaceholderVisibility()
            updateScrollability(in: textView)
            textView.invalidateIntrinsicContentSize()
        }

        func updateScrollability(in textView: RichEmojiUITextView) {
            let targetWidth = textView.bounds.width
            guard targetWidth > 0 else { return }
            let font = parent.resolvedFont
            let maxHeight = ceil(font.lineHeight) * CGFloat(parent.maxLines)
            let measured = ceil(textView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude)).height)
            let shouldScroll = measured > maxHeight + 1
            if textView.isScrollEnabled != shouldScroll {
                textView.isScrollEnabled = shouldScroll
            }
        }

        private func convertEmojiTokensInStorage(of textView: RichEmojiUITextView) {
            let storage = textView.textStorage
            guard storage.length > 0 else { return }

            let font = parent.resolvedFont
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.label
            ]

            let fullNSString = storage.string as NSString
            let openChars = CharacterSet(charactersIn: "[(")
            var replacements: [(range: NSRange, attachment: CoolapkEmojiAttachment)] = []

            var searchLocation = 0
            while searchLocation < fullNSString.length {
                let openRange = fullNSString.rangeOfCharacter(
                    from: openChars,
                    options: [],
                    range: NSRange(location: searchLocation, length: fullNSString.length - searchLocation)
                )
                guard openRange.location != NSNotFound else { break }

                let afterOpen = openRange.location + openRange.length
                let maxSearchLength = min(20, fullNSString.length - afterOpen)
                guard maxSearchLength > 0 else { break }

                let closingSymbol = fullNSString.substring(with: openRange) == "[" ? "]" : ")"
                let closeRange = fullNSString.range(
                    of: closingSymbol,
                    options: [],
                    range: NSRange(location: afterOpen, length: maxSearchLength)
                )
                guard closeRange.location != NSNotFound else {
                    searchLocation = afterOpen
                    continue
                }

                let tokenRange = NSRange(
                    location: openRange.location,
                    length: (closeRange.location + closeRange.length) - openRange.location
                )
                let candidate = fullNSString.substring(with: tokenRange)
                if !candidate.contains("\n"),
                   !candidate.contains("\u{FFFC}"),
                   EmojiBundleStore.isSupportedEmojiToken(candidate),
                   let image = EmojiBundleStore.image(named: candidate) {
                    let attachment = CoolapkEmojiAttachment(token: candidate, image: image, font: font)
                    replacements.append((tokenRange, attachment))
                    searchLocation = tokenRange.location + tokenRange.length
                } else {
                    searchLocation = afterOpen
                }
            }

            guard !replacements.isEmpty else { return }

            var selected = textView.selectedRange
            storage.beginEditing()
            for item in replacements.reversed() {
                let attr = NSMutableAttributedString(attachment: item.attachment)
                attr.addAttributes(baseAttrs, range: NSRange(location: 0, length: attr.length))
                storage.replaceCharacters(in: item.range, with: attr)

                let delta = attr.length - item.range.length
                let tokenEnd = item.range.location + item.range.length
                if selected.location >= tokenEnd {
                    selected.location = max(0, selected.location + delta)
                } else if selected.location > item.range.location {
                    selected.location = item.range.location + attr.length
                    selected.length = 0
                }
            }
            storage.endEditing()

            let clampedLocation = min(selected.location, storage.length)
            let clampedLength = min(selected.length, max(0, storage.length - clampedLocation))
            let newRange = NSRange(location: clampedLocation, length: clampedLength)
            textView.selectedRange = newRange
            lastKnownSelection = newRange
            textView.typingAttributes = baseAttrs
        }
    }
}

public final class RichEmojiUITextView: UITextView {
    private let placeholderLabel = UILabel()
    var onAttributedMutation: ((RichEmojiUITextView) -> Void)?

    var placeholderText: String = "" {
        didSet {
            placeholderLabel.text = placeholderText
            setNeedsLayout()
        }
    }

    var editorFont: UIFont = UIFont.preferredFont(forTextStyle: .body) {
        didSet {
            placeholderLabel.font = editorFont
            setNeedsLayout()
        }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupPlaceholder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupPlaceholder() {
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.font = editorFont
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
        updatePlaceholderVisibility()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let x = textContainerInset.left + textContainer.lineFragmentPadding
        let y = textContainerInset.top
        let width = max(0, bounds.width - x - textContainerInset.right - textContainer.lineFragmentPadding)
        let height = ceil(editorFont.lineHeight)
        placeholderLabel.frame = CGRect(x: x, y: y, width: width, height: height)
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = attributedText.length > 0
    }

    public override func copy(_ sender: Any?) {
        let range = selectedRange
        guard range.length > 0, range.location + range.length <= attributedText.length else {
            super.copy(sender)
            return
        }
        let sub = attributedText.attributedSubstring(from: range)
        UIPasteboard.general.string = RichEmojiTextEditor.plainText(from: sub)
    }

    public override func cut(_ sender: Any?) {
        let range = selectedRange
        guard range.length > 0, range.location + range.length <= attributedText.length else {
            super.cut(sender)
            return
        }
        let sub = attributedText.attributedSubstring(from: range)
        UIPasteboard.general.string = RichEmojiTextEditor.plainText(from: sub)
        textStorage.beginEditing()
        textStorage.replaceCharacters(in: range, with: NSAttributedString(string: ""))
        textStorage.endEditing()
        selectedRange = NSRange(location: range.location, length: 0)
        onAttributedMutation?(self)
    }
}
