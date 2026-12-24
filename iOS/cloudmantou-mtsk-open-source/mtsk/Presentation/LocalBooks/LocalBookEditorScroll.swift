import SwiftUI
import UIKit

/// Moves the detail scroll view while keeping the text editor in its original card.
@MainActor
final class LocalBookEditorScroll: NSObject, ObservableObject {
    @Published private(set) var maxIntroductionHeight: CGFloat?

    private struct Session {
        let field: LocalBookEditField
        weak var scroll: UIScrollView?
        let offset: CGPoint
        let contentInset: UIEdgeInsets
        let indicatorInset: UIEdgeInsets
    }

    private struct KeyboardMotion {
        let duration: TimeInterval
        let options: UIView.AnimationOptions

        init(_ notification: Notification) {
            let info = notification.userInfo
            let reportedDuration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
            duration = reportedDuration > 0 ? reportedDuration : 0.25
            let curve = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
            options = [.beginFromCurrentState, .allowUserInteraction, UIView.AnimationOptions(rawValue: curve << 16)]
        }

        @MainActor func animate(_ changes: @escaping () -> Void) {
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: duration, delay: 0, options: options, animations: changes)
            } else {
                changes()
            }
        }
    }

    private let anchors = NSMapTable<NSNumber, UIView>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    private var session: Session?
    private var keyboardFrame: CGRect?
    private var motion: KeyboardMotion?
    private var isRestoring = false
    private var layoutUpdateScheduled = false

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidHide(_:)), name: UIResponder.keyboardDidHideNotification, object: nil)
    }

    private func key(for field: LocalBookEditField) -> NSNumber {
        NSNumber(value: field == .title ? 0 : 1)
    }

    func register(_ view: UIView, for field: LocalBookEditField) {
        anchors.setObject(view, forKey: key(for: field))
        anchorDidLayOut(field)
    }

    func begin(_ field: LocalBookEditField) {
        if session?.field == field { return }
        guard let anchor = anchors.object(forKey: key(for: field)), anchor.window != nil else { return }
        var ancestor = anchor.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                if session != nil { completeRestore() }
                session = Session(field: field, scroll: scroll, offset: scroll.contentOffset,
                                  contentInset: scroll.contentInset, indicatorInset: scroll.verticalScrollIndicatorInsets)
                return
            }
            ancestor = view.superview
        }
    }

    func end(_ field: LocalBookEditField) {
        // Software keyboard dismissal is handled by its notifications. Hardware keyboards may have no frame.
        if session?.field == field, keyboardFrame == nil, !isRestoring { completeRestore() }
    }

    func anchorDidLayOut(_ field: LocalBookEditField) {
        guard session?.field == field, !layoutUpdateScheduled, keyboardFrame != nil, !isRestoring else { return }
        layoutUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutUpdateScheduled = false
            self.revealEditor()
        }
    }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard let window = session?.scroll?.window, window.isKeyWindow,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        motion = KeyboardMotion(notification)
        let inWindow = window.convert(frame, from: window.screen.coordinateSpace)
        if inWindow.intersection(window.bounds).height <= 1 || !inWindow.intersects(window.bounds) {
            restore(motion: motion)
        } else {
            isRestoring = false
            keyboardFrame = frame
            revealEditor()
        }
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        guard session != nil else { return }
        restore(motion: KeyboardMotion(notification))
    }

    @objc private func keyboardDidHide(_ notification: Notification) {
        if isRestoring { completeRestore(animated: !UIAccessibility.isReduceMotionEnabled) }
    }

    private func revealEditor() {
        guard !isRestoring, let session, let scroll = session.scroll, let window = scroll.window,
              let keyboardFrame, let anchor = anchors.object(forKey: key(for: session.field)), anchor.window === window else { return }
        let viewport = scroll.convert(scroll.bounds, to: window).intersection(window.bounds.inset(by: window.safeAreaInsets))
        let editor = anchor.convert(anchor.bounds, to: window)
        let keyboard = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
        let overlap = viewport.intersection(keyboard)
        guard !overlap.isNull, editor.maxX > overlap.minX, editor.minX < overlap.maxX,
              overlap.maxY >= viewport.maxY - 1 || editor.intersects(overlap) else { return }

        let bottom = overlap.minY
        if session.field == .introduction {
            // Reserve room for the action row and a small gap. Short introductions keep their measured height.
            let limit = max(18, bottom - viewport.minY - 76)
            if maxIntroductionHeight != limit { maxIntroductionHeight = limit }
        }
        let distance = max(0, editor.maxY + 12 - bottom)
        guard distance > 0 else { return }
        let target = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + distance)
        var inset = session.contentInset
        var indicator = session.indicatorInset
        let systemInset = scroll.adjustedContentInset.bottom - scroll.contentInset.bottom
        let extra = max(0, scroll.convert(scroll.bounds, to: window).maxY - bottom - systemInset - inset.bottom)
        inset.bottom += extra
        indicator.bottom += extra
        perform(motion) {
            scroll.contentInset = inset
            scroll.verticalScrollIndicatorInsets = indicator
            Self.setOffset(target, on: scroll)
        }
    }

    private func restore(motion: KeyboardMotion?) {
        guard let session, let scroll = session.scroll, !isRestoring else { return }
        isRestoring = true
        keyboardFrame = nil
        maxIntroductionHeight = nil
        perform(motion) {
            scroll.contentInset = session.contentInset
            scroll.verticalScrollIndicatorInsets = session.indicatorInset
            Self.setOffset(session.offset, on: scroll)
        }
    }

    private func completeRestore(animated: Bool = false) {
        guard let session else { return }
        self.session = nil
        keyboardFrame = nil
        motion = nil
        isRestoring = false
        maxIntroductionHeight = nil
        if let scroll = session.scroll {
            scroll.contentInset = session.contentInset
            scroll.verticalScrollIndicatorInsets = session.indicatorInset
            Self.setOffset(session.offset, on: scroll, animated: animated)
        }
    }

    private func perform(_ motion: KeyboardMotion?, changes: @escaping () -> Void) {
        if let motion { motion.animate(changes) }
        else { changes() }
    }

    private static func setOffset(_ offset: CGPoint, on scroll: UIScrollView, animated: Bool = false) {
        let minimum = -scroll.adjustedContentInset.top
        let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let target = CGPoint(x: offset.x, y: min(maximum, max(minimum, offset.y)))
        if abs(scroll.contentOffset.y - target.y) > 0.5 { scroll.setContentOffset(target, animated: animated) }
    }
}

struct LocalBookEditorScrollAnchor: UIViewRepresentable {
    let field: LocalBookEditField
    let keyboardScroll: LocalBookEditorScroll

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView(field: field, keyboardScroll: keyboardScroll)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {}

    final class AnchorView: UIView {
        let field: LocalBookEditField
        weak var keyboardScroll: LocalBookEditorScroll?
        private var laidOutSize: CGSize = .zero

        init(field: LocalBookEditField, keyboardScroll: LocalBookEditorScroll) {
            self.field = field
            self.keyboardScroll = keyboardScroll
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { keyboardScroll?.register(self, for: field) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != laidOutSize else { return }
            laidOutSize = bounds.size
            keyboardScroll?.anchorDidLayOut(field)
        }
    }
}
