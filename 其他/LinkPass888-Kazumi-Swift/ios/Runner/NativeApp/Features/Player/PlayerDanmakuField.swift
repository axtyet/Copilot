//
//  PlayerDanmakuField.swift
//  Kazumi
//
//  宽栏底栏里的弹幕输入入口与键盘附件栏输入条
//  （LP 2026-12-11 定：点底栏输入框不再抬升，键盘正上方
//  直接显示输入框，右侧取消，回车发送；LP 2026-12-12
//  底栏输入框右侧的发送按钮恢复，与附件栏取消/回车
//  发送共存）。
//
//  入口与附件栏整套走 UIKit，不用 SwiftUI 的
//  .toolbar(.keyboard)：播放状态每 250ms 刷新一拍 SwiftUI
//  视图，键盘附件栏里的 SwiftUI 按钮会被反复重建，点按
//  落在重建间隙就被吞，真机表现为「取消要点很多次才收
//  键盘」——和当年菜单换 UIKit（见 SystemMenuButton）是
//  同一个原因。UIKit 的 UITextField + inputAccessoryView
//  由系统持有，不随 SwiftUI 刷新重建，点一次必中。
//
//  第一响应者只有一个，就是底栏入口输入框本身，绝不转移：
//  上一版点入口后下一拍把第一响应者转给附件栏输入框，
//  但那一拍附件栏还没进窗口层级，becomeFirstResponder
//  落空、入口却已被系统 resign，没有任何第一响应者，
//  键盘直接不出来（LP 2026-12-12 真机）。现在输入全程
//  在入口框里进行，附件栏里的输入框只是草稿镜像显示，
//  不接受触摸、不抢焦点；点入口键盘一次必出。
//
//  附件栏样式恢复上一版（LP 2026-12-12 定）：强制深色
//  材质、半透白底输入框、白字，右侧取消按钮白字。附件栏
//  只挂在入口输入框上，五弹窗、跳秒对话框的输入框弹键盘时
//  不串出弹幕输入条。输入中状态由 PlayerScreen 的普通
//  @State 以 Binding 传入，控制层显隐、键盘期间冻结
//  几何、点画面收键盘都读它；不用 @FocusState，免得
//  SwiftUI 焦点系统和 UIKit 第一响应者打架。聚焦暂停/
//  收起续播、草稿同一份、弹幕关闭时入口禁用，口径不变。
//

import SwiftUI
import UIKit

/// 横屏底栏里的发弹幕入口：白 38% 底、圆角、13 号，
/// 右侧一颗「发送」（黑 18% 底段，删除前口径恢复）。
/// 点输入框弹键盘，键盘上方附件栏输入框镜像草稿，
/// 右侧取消；点发送发草稿并收键盘，空草稿置灰不可点。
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

    /// 能否发送（删除前口径）：弹幕开且草稿非空。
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

    /// 附件栏取消：清空草稿并取消输入（收键盘由入口
    /// 输入框 resign 第一响应者完成，续播在
    /// endDanmakuInput 里统一处理）。
    private func cancelDanmakuInput() {
        danmaku.danmakuDraft = ""
        onNoteInteraction()
        onShowControlsBriefly()
    }

    /// 回车/发送按钮发送：发完清空草稿并收键盘。草稿为空
    /// 时不发送也不收键盘，留在输入态（返回 false）。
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

/// UIKit 入口（输入框 + 右侧发送按钮）+ 键盘附件栏
/// （镜像输入框 + 取消）。发送按钮同走 UIKit，免得
/// SwiftUI 4Hz 刷新重建吞点按。
/// 控件只建一次，SwiftUI 每 250ms 刷新只更新
/// 草稿镜像与回调，不重建控件，点按不会被吞。
private struct DanmakuEntryField: UIViewRepresentable {
    var draft: String
    var isEnabled: Bool
    var canSend: Bool
    /// PlayerScreen 侧的「弹幕输入中」。点画面空白收键盘
    /// 时它先变 false，这里据此 resign 第一响应者。
    var isComposing: Bool
    var onDraftChange: (String) -> Void
    var onBegin: () -> Void
    var onEnd: () -> Void
    var onCancel: () -> Void
    /// 返回 true 表示已发送，收键盘；false 留在输入态。
    var onSend: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let coordinator = context.coordinator
        coordinator.apply(self)

        // 容器承载整条底：白 38% 底、圆角 10（删除前
        // SwiftUI 版是 HStack 外包这层底），输入框透明，
        // 发送按钮黑 18% 右段贴容器右缘，容器裁圆角。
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
        // 键盘与附件栏一律强制深色，与五弹窗/选集抽屉一致，
        // 不跟 App/系统浅色走（LP 2026-12-12）。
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

        // 发送按钮（LP 2026-12-12 恢复，删除前口径）：
        // footnote semibold 白字、左右内边距 12、黑 18%
        // 底段；空草稿白 55% 置灰不可点，弹幕关闭时底
        // 降到黑 10%。聚焦态也显示「发送」（附件栏已有
        // 取消），点它发送并收键盘。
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
        // 草稿镜像：附件栏输入框同步显示；入口正在编辑时
        // 不回写入口，免得光标被打回。
        if !entry.isFirstResponder, entry.text != draft {
            entry.text = draft
        }
        if let mirror = coordinator.mirrorField, mirror.text != draft {
            mirror.text = draft
        }
        // 附件栏安全区随窗口/转屏刷新（SwiftUI 4Hz 刷新
        // 顺带校准，转屏后下一拍即对齐）。
        coordinator.refreshAccessorySafeAreaInsets()
        // PlayerScreen 侧收键盘（点画面空白）：resign 第一
        // 响应者，结束逻辑走 delegate 统一处理。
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

        /// 已进入输入态（begin 已报、end 未报），防重复报。
        private var isComposing = false
        /// 弹幕开关（apply 时同步），打字即时刷新发送钮用。
        private var isEnabled = true

        func apply(_ field: DanmakuEntryField) {
            isEnabled = field.isEnabled
            onDraftChange = field.onDraftChange
            onBegin = field.onBegin
            onEnd = field.onEnd
            onCancel = field.onCancel
            onSend = field.onSend
        }

        /// 键盘正上方的附件栏：强制深色材质、半透白底
        /// 圆角输入框镜像草稿（白字，不接受触摸、不抢
        /// 焦点），右侧取消按钮白字、热区 64×44 点一次
        /// 必中。整条由系统 inputAccessoryView 持有，
        /// 随键盘同进同退。
        func makeAccessoryBar() -> UIView {
            let bar = DanmakuAccessoryBar()
            // 初始宽度必须给满屏宽，不能给 0：系统首次呈现
            // 附件栏时若 frame 宽为 0，会按内容固有宽（镜像
            // 输入框占位宽 + 取消钮）定尺寸，第一次拉起整条
            // 很窄、取消钮跑到中间，后续拉起才被系统校正为
            // 键盘宽（LP 2026-12-12 真机）。给满屏宽后系统
            // 再按键盘实际宽 autoresizing 收放，首拉即全宽；
            // 开始编辑前还会按窗口宽再校准一次（见
            // textFieldShouldBeginEditing）。
            let screenBounds = UIScreen.main.bounds
            bar.frame = CGRect(
                x: 0, y: 0,
                width: max(screenBounds.width, screenBounds.height),
                height: 56
            )
            bar.autoresizingMask = .flexibleWidth
            // 背景层向下延伸盖键盘顶部圆角外缝隙，延伸部分
            // 超出附件栏 bounds，容器绝不能裁剪。
            bar.clipsToBounds = false
            // 附件栏强制深色（LP 2026-12-12）：材质、输入框、
            // 文字、占位、取消全按深色口径，与五弹窗/选集抽屉
            // 一致，App 浅色时也深色。override 只罩附件栏自身，
            // 键盘靠 keyboardAppearance 钉深色。
            bar.overrideUserInterfaceStyle = .dark

            let mirror = UITextField()
            mirror.font = .systemFont(ofSize: 15)
            mirror.textColor = .white
            mirror.tintColor = .white
            mirror.keyboardAppearance = .dark
            // 半透白底，与抽屉 glassSurface（白 8%）同口径，
            // 不用随外观变的 tertiarySystemFill。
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
            // 只镜像显示：触摸穿透回键盘/附件栏，焦点永远
            // 在入口框，第一响应者不转移。
            mirror.isUserInteractionEnabled = false
            mirror.accessibilityElementsHidden = true
            // 镜像框是链条里唯一可伸缩的一环：hugging 与
            // 抗压缩都放低，附件栏变宽时它必须吃掉全部
            // 余宽把取消钮顶到右缘，不能停在占位固有宽。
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
            // 附件栏本身铺满键盘宽度，内容按左右安全区内缩
            // （LP 2026-12-12 真机：横屏时输入框/取消会被
            // 摄像头挡）。左右约束存下来，安全区数值在
            // updateUIView 与开始编辑时按窗口真实值刷新，
            // 横屏左右两向（岛在左/右）都避。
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

        /// 附件栏内容左右避让：安全区取入口所在窗口的真实值
        /// （与 PlayerScreen 控制层同一口径，不受 SwiftUI
        /// ignoresSafeArea 影响），与附件栏自身 safeAreaInsets
        /// 逐边取大。原边距（左 12、右 4）叠在安全区之外，
        /// 无侧边安全区时与改前一致。
        func refreshAccessorySafeAreaInsets() {
            let windowInsets = entryField?.window?.safeAreaInsets ?? .zero
            let barInsets = accessoryBar?.safeAreaInsets ?? .zero
            accessoryLeadingConstraint?.constant =
                12 + max(windowInsets.left, barInsets.left)
            accessoryTrailingConstraint?.constant =
                -(4 + max(windowInsets.right, barInsets.right))
        }

        /// 发送按钮状态：空草稿/弹幕关闭置灰不可点，
        /// 弹幕关闭时黑底段降到 10%（删除前口径）。
        func refreshSendButton(isEnabled: Bool, canSend: Bool) {
            guard let sendButton else { return }
            sendButton.isEnabled = canSend
            var configuration = sendButton.configuration
            configuration?.background.backgroundColor = UIColor.black
                .withAlphaComponent(isEnabled ? 0.18 : 0.10)
            sendButton.configuration = configuration
        }

        /// 点发送按钮：发送草稿并收键盘（续播在
        /// endDanmakuInput 统一处理）；未在输入态时
        /// （点画面收键盘后草稿还在）同样可发。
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
            // 键盘呈现前把附件栏宽校准到窗口宽并立即布局：
            // 首拉时系统若拿旧 frame/固有宽定尺寸，整条会
            // 窄一截、取消钮不在右缘。校准后系统再按键盘
            // 实际宽 autoresizing，浮动键盘也不受影响。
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

/// 键盘附件栏容器：高 56 的内容区 + 背景层向下延伸
/// 28pt 盖住键盘顶部左右圆角外的缝隙（LP 2026-12-12
/// 真机：键盘左上/右上 R 角外漏风，能看见后面画面）。
///
/// 延伸只盖两角圆角外的缺口形状，不整幅下压：整幅
/// 延伸会盖住键盘顶行按键。背景是同一块
/// systemMaterial 材质（强制深色由容器的
/// overrideUserInterfaceStyle 罩住），frame 比容器高
/// 28pt，容器 layer.mask 裁成「内容区整幅 + 两角
/// 缺口」（mask 挂容器不挂材质层，免得遮罩破坏毛
/// 玻璃效果），与附件栏本体同材质无接缝。延伸部分
/// 超出容器 bounds 且不接受触摸，不挡键盘按键命中；
/// 内容（镜像框/取消钮）位置不变。
///
/// 延伸量 28pt：键盘顶部圆角半径量级约 20–28pt，
/// 缺口在屏幕极边处最深、约等于半径，28 可盖满；
/// 若实际半径更小，多出的部分只是缺口形状内一小片
/// 同材质压在键盘背景上，不碰按键。
private final class DanmakuAccessoryBar: UIView {
    /// 内容区高度（镜像框 36 居中、取消热区 44）。
    private static let contentHeight: CGFloat = 56
    /// 背景向下延伸量，盖键盘顶部圆角外缺口。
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

    /// 宽度交给系统按键盘宽定（无固有宽），高度钉 56：
    /// 免得系统首拉按内容固有尺寸把整条定窄。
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

    /// 背景形状：内容区整幅矩形 + 底部两角圆角外缺口。
    /// 缺口是边长 ext 的方角减去键盘圆角的四分之一圆，
    /// 圆心在缺口内侧下角、半径 ext。
    private static func backdropPath(width: CGFloat) -> UIBezierPath {
        let height = contentHeight
        let ext = cornerExtension
        let path = UIBezierPath(
            rect: CGRect(x: 0, y: 0, width: width, height: height)
        )
        guard width > ext * 2 else { return path }
        // 左角缺口：(0,height) → (ext,height) 沿圆弧到
        // (0,height+ext)，圆心 (ext,height+ext)。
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
        // 右角缺口：(width-ext,height) → (width,height) →
        // (width,height+ext) 沿圆弧回起点，圆心
        // (width-ext,height+ext)。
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
