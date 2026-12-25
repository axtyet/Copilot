import SwiftUI
import UIKit

public struct RichTextView: UIViewRepresentable {
    public let html: String
    public var fontSize: CGFloat = 16
    public var textColor: UIColor = .label
    public var maxLines: Int = 0
    public var showEmoji: Bool = true
    public var isSelectableText: Bool = true
    public var onLinkTap: ((String) -> Void)?
    public var onCardTap: (() -> Void)?

    public init(
        html: String,
        fontSize: CGFloat = 16,
        textColor: UIColor = .label,
        maxLines: Int = 0,
        showEmoji: Bool = true,
        isSelectableText: Bool = true,
        onLinkTap: ((String) -> Void)? = nil,
        onCardTap: (() -> Void)? = nil
    ) {
        self.html = html
        self.fontSize = fontSize
        self.textColor = textColor
        self.maxLines = maxLines
        self.showEmoji = showEmoji
        self.isSelectableText = isSelectableText
        self.onLinkTap = onLinkTap
        self.onCardTap = onCardTap
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onLinkTap: onLinkTap, onCardTap: onCardTap)
    }

    public func makeUIView(context: Context) -> UITextView {
        let view = RichUITextView()
        view.isEditable = false
        view.isSelectable = isSelectableText
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byTruncatingTail
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        if !isSelectableText {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
            view.addGestureRecognizer(tap)
            context.coordinator.tapRecognizer = tap
        }
        return view
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        uiView.isSelectable = isSelectableText
        context.coordinator.onLinkTap = onLinkTap
        context.coordinator.onCardTap = onCardTap
        let coord = context.coordinator
        let needsTextUpdate = coord.lastHTML != html
            || abs(coord.lastFontSize - fontSize) > 0.01
            || coord.lastShowEmoji != showEmoji
            || coord.lastMaxLines != maxLines
            || coord.lastTextColor != textColor
        if needsTextUpdate {
            coord.lastHTML = html
            coord.lastFontSize = fontSize
            coord.lastShowEmoji = showEmoji
            coord.lastMaxLines = maxLines
            coord.lastTextColor = textColor
            coord.cachedSizeWidth = 0
            coord.cachedSize = nil
            if let richView = uiView as? RichUITextView {
                richView.lastTouchLocation = nil
                richView.lastTouchTimestamp = 0
            }
            uiView.textContainer.maximumNumberOfLines = maxLines
            uiView.attributedText = RichTextRenderer.attributedString(
                html: html,
                fontSize: fontSize,
                textColor: textColor,
                showEmoji: showEmoji
            )
        }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 340
        guard width > 0 else { return nil }
        let coord = context.coordinator
        if let cached = coord.cachedSize, abs(coord.cachedSizeWidth - width) < 0.5 {
            return cached
        }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let result = CGSize(width: width, height: ceil(fitted.height))
        coord.cachedSizeWidth = width
        coord.cachedSize = result
        return result
    }

    public static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        uiView.delegate = nil
        uiView.attributedText = nil
        coordinator.onLinkTap = nil
        coordinator.onCardTap = nil
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        var onLinkTap: ((String) -> Void)?
        var onCardTap: (() -> Void)?
        weak var tapRecognizer: UITapGestureRecognizer?
        var lastHTML: String = ""
        var lastFontSize: CGFloat = 0
        var lastShowEmoji: Bool = true
        var lastMaxLines: Int = -1
        var lastTextColor: UIColor?
        var cachedSizeWidth: CGFloat = 0
        var cachedSize: CGSize?

        init(onLinkTap: ((String) -> Void)?, onCardTap: (() -> Void)?) {
            self.onLinkTap = onLinkTap
            self.onCardTap = onCardTap
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let textView = gesture.view as? UITextView else {
                onCardTap?()
                return
            }
            let location = gesture.location(in: textView)
            if let url = linkAt(point: location, in: textView) {
                onLinkTap?(url.absoluteString)
            } else {
                onCardTap?()
            }
        }

        private func linkAt(point: CGPoint, in textView: UITextView) -> URL? {
            guard textView.attributedText.length > 0 else { return nil }
            let adjusted = CGPoint(
                x: point.x - textView.textContainerInset.left,
                y: point.y - textView.textContainerInset.top
            )
            if let position = textView.closestPosition(to: adjusted) {
                let offset = textView.offset(from: textView.beginningOfDocument, to: position)
                let candidates = [offset, max(0, offset - 1)]
                for idx in candidates where idx >= 0 && idx < textView.attributedText.length {
                    var effectiveRange = NSRange(location: NSNotFound, length: 0)
                    if let link = textView.attributedText.attribute(.link, at: idx, effectiveRange: &effectiveRange) {
                        guard isPoint(point, nearRange: effectiveRange, in: textView) else { continue }
                        if let url = link as? URL { return url }
                        if let str = link as? String, let url = URL(string: str) { return url }
                    }
                }
            }
            return nil
        }

        private func isPoint(_ point: CGPoint, nearRange range: NSRange, in textView: UITextView) -> Bool {
            let visibleRange = trimmedVisibleRange(range, in: textView.attributedText)
            guard visibleRange.location != NSNotFound, visibleRange.length > 0 else { return false }

            let containerPoint = CGPoint(
                x: point.x - textView.textContainerInset.left,
                y: point.y - textView.textContainerInset.top
            )

            if let tlm = textView.textLayoutManager {
                let docStart = tlm.documentRange.location
                if let startLoc = tlm.location(docStart, offsetBy: visibleRange.location),
                   let endLoc = tlm.location(startLoc, offsetBy: visibleRange.length),
                   let nsTextRange = NSTextRange(location: startLoc, end: endLoc) {
                    tlm.ensureLayout(for: nsTextRange)
                    var matched = false
                    var foundSegment = false
                    tlm.enumerateTextSegments(in: nsTextRange, type: .standard, options: []) { _, frame, _, _ in
                        guard !frame.isNull, !frame.isEmpty, frame.width > 0.5, frame.height > 0.5 else {
                            return true
                        }
                        foundSegment = true
                        if frame.insetBy(dx: -4, dy: -4).contains(containerPoint) {
                            matched = true
                            return false
                        }
                        return true
                    }
                    if foundSegment {
                        return matched
                    }
                }
            }

            if let start = textView.position(from: textView.beginningOfDocument, offset: visibleRange.location),
               let end = textView.position(from: start, offset: visibleRange.length),
               let textRange = textView.textRange(from: start, to: end) {
                let rects = textView.selectionRects(for: textRange)
                for sel in rects {
                    let converted = textView.convert(sel.rect, from: textView.textInputView)
                    guard !converted.isNull, !converted.isEmpty, converted.width > 0.5, converted.height > 0.5 else {
                        continue
                    }
                    if converted.insetBy(dx: -4, dy: -4).contains(point) {
                        return true
                    }
                }
            }
            return false
        }

        private func trimmedVisibleRange(_ range: NSRange, in attrText: NSAttributedString) -> NSRange {
            guard range.location != NSNotFound,
                  range.length > 0,
                  NSMaxRange(range) <= attrText.length else {
                return NSRange(location: NSNotFound, length: 0)
            }
            let nsText = attrText.string as NSString
            var start = range.location
            var end = NSMaxRange(range)
            let trimSet = CharacterSet.whitespacesAndNewlines
            while start < end {
                if let scalar = UnicodeScalar(nsText.character(at: start)), trimSet.contains(scalar) {
                    start += 1
                } else {
                    break
                }
            }
            while end > start {
                if let scalar = UnicodeScalar(nsText.character(at: end - 1)), trimSet.contains(scalar) {
                    end -= 1
                } else {
                    break
                }
            }
            return NSRange(location: start, length: max(0, end - start))
        }

        private func shouldAllowTextItemInteraction(for textItem: UITextItem, in textView: UITextView) -> Bool {
            guard let richView = textView as? RichUITextView,
                  let touchPoint = richView.lastTouchLocation,
                  ProcessInfo.processInfo.systemUptime - richView.lastTouchTimestamp < 2.0 else {
                return true
            }
            return isPoint(touchPoint, nearRange: textItem.range, in: textView)
        }

        public func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            guard shouldAllowTextItemInteraction(for: textItem, in: textView) else {
                return nil
            }
            if case let .link(url) = textItem.content {
                return UIAction { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.onLinkTap?(url.absoluteString)
                    }
                }
            }
            return defaultAction
        }

        public func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard shouldAllowTextItemInteraction(for: textItem, in: textView) else {
                return nil
            }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
    }
}

private final class RichUITextView: UITextView {
    var lastTouchLocation: CGPoint?
    var lastTouchTimestamp: TimeInterval = 0

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit != nil {
            lastTouchLocation = point
            lastTouchTimestamp = ProcessInfo.processInfo.systemUptime
        }
        return hit
    }
}
