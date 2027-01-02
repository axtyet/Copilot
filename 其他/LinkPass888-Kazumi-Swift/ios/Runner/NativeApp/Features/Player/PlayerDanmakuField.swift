import SwiftUI
import UIKit

struct PlayerDanmakuField: View {
    var danmaku: PlayerDanmakuModel
    var surface: PlayerSurfaceModel
    var controllerPhase: PlayerController.Phase
    var danmakuFieldFocused: Binding<Bool>
    var onShowControls: () -> Void
    var onScheduleControlsHide: () -> Void
    var onNoteInteraction: () -> Void
    var onShowControlsBriefly: () -> Void

    var body: some View {
        DanmakuEntryField(
            draft: danmaku.danmakuDraft,
            isEnabled: danmaku.danmakuEnabled,
            canSend: canSendDanmaku,
            isComposing: danmakuFieldFocused.wrappedValue,
            onDraftChange: { danmaku.danmakuDraft = $0 },
            onBegin: beginDanmakuInput,
            onEnd: endDanmakuInput,
            onCancel: cancelDanmakuInput,
            onSend: sendDanmaku
        )
        .frame(height: 33)
    }

    private var canSendDanmaku: Bool {
        danmaku.danmakuEnabled
            && !danmaku.danmakuDraft
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func beginDanmakuInput() {
        danmakuFieldFocused.wrappedValue = true
        onShowControls()
        if surface.isPlaying {
            surface.pause()
            danmaku.pausedForDanmakuInput = true
        }
    }

    private func endDanmakuInput() {
        danmakuFieldFocused.wrappedValue = false
        if danmaku.pausedForDanmakuInput {
            danmaku.pausedForDanmakuInput = false
            let atEnd = surface.duration > 0
                && surface.currentTime >= surface.duration - 0.5
            if controllerPhase == .ready, !atEnd, !surface.isPlaying {
                surface.play()
            }
        }
        onScheduleControlsHide()
    }

    private func cancelDanmakuInput() {
        danmaku.danmakuDraft = ""
        onNoteInteraction()
        onShowControlsBriefly()
    }

    private func sendDanmaku() -> Bool {
        let text = danmaku.danmakuDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard danmaku.danmakuEnabled, !text.isEmpty else { return false }
        surface.danmakuOverlay?.sendLocal(text: text)
        danmaku.danmakuDraft = ""
        onNoteInteraction()
        onShowControlsBriefly()
        return true
    }
}

private struct DanmakuEntryField: UIViewRepresentable {
    var draft: String
    var isEnabled: Bool
    var canSend: Bool
    var isComposing: Bool
    var onDraftChange: (String) -> Void
    var onBegin: () -> Void
    var onEnd: () -> Void
    var onCancel: () -> Void
    var onSend: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let coordinator = context.coordinator
        coordinator.apply(self)

        let container = UIView()
        container.backgroundColor = UIColor.white.withAlphaComponent(0.38)
        container.layer.cornerRadius = 10
        container.layer.cornerCurve = .continuous
        container.clipsToBounds = true
        container.setContentHuggingPriority(.defaultLow, for: .horizontal)
        container.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let entry = UITextField()
        entry.font = .systemFont(ofSize: 13)
        entry.textColor = .white
        entry.tintColor = .white
        entry.backgroundColor = .clear
        entry.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        entry.leftViewMode = .always
        entry.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        entry.rightViewMode = .always
        entry.attributedPlaceholder = NSAttributedString(
            string: String(localized: "发个友善的弹幕见证当下"),
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.7)]
        )
        entry.returnKeyType = .send
        entry.keyboardAppearance = .dark
        entry.accessibilityLabel = String(localized: "发送弹幕")
        entry.setContentHuggingPriority(.defaultLow, for: .horizontal)
        entry.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        entry.delegate = coordinator
        entry.addTarget(
            coordinator,
            action: #selector(Coordinator.draftChanged(_:)),
            for: .editingChanged
        )
        entry.inputAccessoryView = coordinator.makeAccessoryBar()
        entry.translatesAutoresizingMaskIntoConstraints = false

        var sendConfiguration = UIButton.Configuration.plain()
        sendConfiguration.title = String(localized: "发送")
        sendConfiguration.baseForegroundColor = .white
        sendConfiguration.background.backgroundColor =
            UIColor.black.withAlphaComponent(0.18)
        sendConfiguration.background.cornerRadius = 0
        sendConfiguration.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: 12, bottom: 0, trailing: 12
        )
        sendConfiguration.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .systemFont(ofSize: 13, weight: .semibold)
                return attributes
            }
        let send = UIButton(configuration: sendConfiguration)
        send.accessibilityLabel = String(localized: "发送弹幕")
        send.translatesAutoresizingMaskIntoConstraints = false
        send.setContentHuggingPriority(.required, for: .horizontal)
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        send.configurationUpdateHandler = { button in
            var configuration = button.configuration
            configuration?.baseForegroundColor = button.isEnabled
                ? .white
                : UIColor.white.withAlphaComponent(0.55)
            button.configuration = configuration
        }
        send.addAction(
            UIAction { [weak coordinator] _ in
                MainActor.assumeIsolated {
                    coordinator?.sendTapped()
                }
            },
            for: .touchUpInside
        )

        container.addSubview(entry)
        container.addSubview(send)
        NSLayoutConstraint.activate([
            entry.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            entry.topAnchor.constraint(equalTo: container.topAnchor),
            entry.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            entry.trailingAnchor.constraint(equalTo: send.leadingAnchor),
            send.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            send.topAnchor.constraint(equalTo: container.topAnchor),
            send.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        coordinator.entryField = entry
        coordinator.sendButton = send
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.apply(self)
        guard let entry = coordinator.entryField else { return }

        entry.isEnabled = isEnabled
        container.backgroundColor = UIColor.white
            .withAlphaComponent(isEnabled ? 0.38 : 0.18)
        coordinator.refreshSendButton(isEnabled: isEnabled, canSend: canSend)
        if !entry.isFirstResponder, entry.text != draft {
            entry.text = draft
        }
        if let mirror = coordinator.mirrorField, mirror.text != draft {
            mirror.text = draft
        }
        coordinator.refreshAccessorySafeAreaInsets()
        if !isComposing {
            coordinator.resignIfComposing()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        weak var entryField: UITextField?
        weak var sendButton: UIButton?
        private(set) weak var mirrorField: UITextField?
        private weak var accessoryBar: UIView?
        private var accessoryLeadingConstraint: NSLayoutConstraint?
        private var accessoryTrailingConstraint: NSLayoutConstraint?

        private var onDraftChange: (String) -> Void = { _ in }
        private var onBegin: () -> Void = {}
        private var onEnd: () -> Void = {}
        private var onCancel: () -> Void = {}
        private var onSend: () -> Bool = { false }

        private var isComposing = false
        private var isEnabled = true

        func apply(_ field: DanmakuEntryField) {
            isEnabled = field.isEnabled
            onDraftChange = field.onDraftChange
            onBegin = field.onBegin
            onEnd = field.onEnd
            onCancel = field.onCancel
            onSend = field.onSend
        }

        func makeAccessoryBar() -> UIView {
            let bar = DanmakuAccessoryBar()
            let screenBounds = Self.hostScreenBounds()
            bar.frame = CGRect(
                x: 0, y: 0,
                width: max(screenBounds.width, screenBounds.height),
                height: 56
            )
            bar.autoresizingMask = .flexibleWidth
            bar.clipsToBounds = false
            bar.overrideUserInterfaceStyle = .dark

            let mirror = UITextField()
            mirror.font = .systemFont(ofSize: 15)
            mirror.textColor = .white
            mirror.tintColor = .white
            mirror.keyboardAppearance = .dark
            mirror.backgroundColor = UIColor.white.withAlphaComponent(0.08)
            mirror.layer.cornerRadius = 10
            mirror.layer.cornerCurve = .continuous
            mirror.clipsToBounds = true
            mirror.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
            mirror.leftViewMode = .always
            mirror.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
            mirror.rightViewMode = .always
            mirror.attributedPlaceholder = NSAttributedString(
                string: String(localized: "发个友善的弹幕见证当下"),
                attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.55)]
            )
            mirror.isUserInteractionEnabled = false
            mirror.accessibilityElementsHidden = true
            mirror.setContentHuggingPriority(.defaultLow, for: .horizontal)
            mirror.setContentCompressionResistancePriority(
                .defaultLow, for: .horizontal
            )
            mirror.translatesAutoresizingMaskIntoConstraints = false

            var cancelConfiguration = UIButton.Configuration.plain()
            cancelConfiguration.title = String(localized: "取消")
            cancelConfiguration.baseForegroundColor = .white
            let cancel = UIButton(configuration: cancelConfiguration)
            cancel.setContentHuggingPriority(.required, for: .horizontal)
            cancel.setContentCompressionResistancePriority(
                .required, for: .horizontal
            )
            cancel.translatesAutoresizingMaskIntoConstraints = false
            cancel.addAction(
                UIAction { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.cancelTapped()
                    }
                },
                for: .touchUpInside
            )

            bar.addSubview(mirror)
            bar.addSubview(cancel)
            let leading = mirror.leadingAnchor.constraint(
                equalTo: bar.leadingAnchor, constant: 12
            )
            let trailing = cancel.trailingAnchor.constraint(
                equalTo: bar.trailingAnchor, constant: -4
            )
            NSLayoutConstraint.activate([
                leading,
                mirror.centerYAnchor.constraint(
                    equalTo: bar.centerYAnchor
                ),
                mirror.heightAnchor.constraint(equalToConstant: 36),
                cancel.leadingAnchor.constraint(
                    equalTo: mirror.trailingAnchor, constant: 4
                ),
                trailing,
                cancel.centerYAnchor.constraint(
                    equalTo: bar.centerYAnchor
                ),
                cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
                cancel.heightAnchor.constraint(equalToConstant: 44),
            ])
            accessoryBar = bar
            accessoryLeadingConstraint = leading
            accessoryTrailingConstraint = trailing
            mirrorField = mirror
            return bar
        }

        /// 取当前窗口所在屏幕的尺寸，替代已废弃的 `UIScreen.main`。
        private static func hostScreenBounds() -> CGRect {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            if let bounds = scene?.screen.bounds, bounds.width > 0, bounds.height > 0 {
                return bounds
            }
            if let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first,
               window.bounds.width > 0 {
                return window.bounds
            }
            return CGRect(x: 0, y: 0, width: 390, height: 844)
        }

        func refreshAccessorySafeAreaInsets() {
            let windowInsets = entryField?.window?.safeAreaInsets ?? .zero
            let barInsets = accessoryBar?.safeAreaInsets ?? .zero
            accessoryLeadingConstraint?.constant =
                12 + max(windowInsets.left, barInsets.left)
            accessoryTrailingConstraint?.constant =
                -(4 + max(windowInsets.right, barInsets.right))
        }

        func refreshSendButton(isEnabled: Bool, canSend: Bool) {
            guard let sendButton else { return }
            sendButton.isEnabled = canSend
            var configuration = sendButton.configuration
            configuration?.background.backgroundColor = UIColor.black
                .withAlphaComponent(isEnabled ? 0.18 : 0.10)
            sendButton.configuration = configuration
        }

        func sendTapped() {
            guard onSend() else { return }
            mirrorField?.text = ""
            entryField?.text = ""
            entryField?.resignFirstResponder()
        }

        func resignIfComposing() {
            guard isComposing, entryField?.isFirstResponder == true else { return }
            entryField?.resignFirstResponder()
        }

        @objc func draftChanged(_ sender: UITextField) {
            mirrorField?.text = sender.text
            let text = (sender.text ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            refreshSendButton(
                isEnabled: isEnabled,
                canSend: isEnabled && !text.isEmpty
            )
            onDraftChange(sender.text ?? "")
        }

        private func cancelTapped() {
            onCancel()
            mirrorField?.text = ""
            entryField?.text = ""
            entryField?.resignFirstResponder()
        }

        // MARK: - UITextFieldDelegate

        func textFieldShouldBeginEditing(_ textField: UITextField) -> Bool {
            if let accessoryBar, let window = textField.window {
                accessoryBar.frame.size.width = window.bounds.width
                accessoryBar.layoutIfNeeded()
            }
            refreshAccessorySafeAreaInsets()
            return true
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            refreshAccessorySafeAreaInsets()
            guard !isComposing else { return }
            isComposing = true
            onBegin()
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            guard isComposing else { return }
            isComposing = false
            onEnd()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if onSend() {
                mirrorField?.text = ""
                textField.text = ""
                textField.resignFirstResponder()
            }
            return false
        }
    }
}

private final class DanmakuAccessoryBar: UIView {
    private static let contentHeight: CGFloat = 56
    private static let cornerExtension: CGFloat = 28

    private let backdrop = UIVisualEffectView(
        effect: UIBlurEffect(style: .systemMaterial)
    )
    private let shapeMask = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        backdrop.isUserInteractionEnabled = false
        backdrop.clipsToBounds = false
        layer.mask = shapeMask
        addSubview(backdrop)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.contentHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let height = Self.contentHeight
        let ext = Self.cornerExtension
        backdrop.frame = CGRect(x: 0, y: 0, width: width, height: height + ext)
        shapeMask.frame = backdrop.frame
        shapeMask.path = Self.backdropPath(width: width).cgPath
    }

    private static func backdropPath(width: CGFloat) -> UIBezierPath {
        let height = contentHeight
        let ext = cornerExtension
        let path = UIBezierPath(
            rect: CGRect(x: 0, y: 0, width: width, height: height)
        )
        guard width > ext * 2 else { return path }
        let left = UIBezierPath()
        left.move(to: CGPoint(x: 0, y: height))
        left.addLine(to: CGPoint(x: ext, y: height))
        left.addArc(
            withCenter: CGPoint(x: ext, y: height + ext),
            radius: ext,
            startAngle: -.pi / 2,
            endAngle: .pi,
            clockwise: false
        )
        left.close()
        path.append(left)
        let right = UIBezierPath()
        right.move(to: CGPoint(x: width - ext, y: height))
        right.addLine(to: CGPoint(x: width, y: height))
        right.addLine(to: CGPoint(x: width, y: height + ext))
        right.addArc(
            withCenter: CGPoint(x: width - ext, y: height + ext),
            radius: ext,
            startAngle: 0,
            endAngle: -.pi / 2,
            clockwise: false
        )
        right.close()
        path.append(right)
        return path
    }
}
