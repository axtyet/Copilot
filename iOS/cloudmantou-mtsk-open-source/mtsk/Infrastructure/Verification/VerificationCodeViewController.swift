//
//  VerificationCodeViewController.swift
//  mtsk
//
//  对齐 Android VerificationCodeDialog + VerificationCodeActivity
//  增强版验证码输入对话框：
//  - 实际显示验证码图片（UIImageView + URLSession 下载）
//  - 输入框 + 确定/取消按钮
//  - 禁用书源/删除书源操作菜单
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 验证码对话框结果回调类型
typealias VerificationCodeCompletion = (_ code: String, _ action: VerificationCodeAction) -> Void

/// 验证码对话框用户操作
enum VerificationCodeAction {
    case confirm          // 用户确认提交验证码
    case cancel           // 用户取消
    case disableSource    // 禁用当前书源
    case deleteSource     // 删除当前书源
}

#if canImport(UIKit)

/// 增强版验证码输入视图控制器 —— 对齐 Android VerificationCodeDialog
///
/// 特性（对标 Android）：
/// 1. 使用 UIImageView 显示实际下载的验证码图片（Android 用 Glide 加载）
/// 2. UITextField 输入验证码
/// 3. UIAlertController 风格的 action sheet 菜单：禁用/删除书源
/// 4. 通过 completion 回传结果给 JSRuntime 的 park/unpark 机制
final class VerificationCodeViewController: UIViewController {

    private let imageURL: String
    private let sourceKey: String?
    private let sourceName: String?
    private let completion: VerificationCodeCompletion

    private var imageView: UIImageView!
    private var textField: UITextField!
    private var activityIndicator: UIActivityIndicatorView!

    init(imageURL: String, sourceKey: String? = nil, sourceName: String? = nil, completion: @escaping VerificationCodeCompletion) {
        self.imageURL = imageURL
        self.sourceKey = sourceKey
        self.sourceName = sourceName
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        setupUI()
        loadImage()
    }

    // MARK: - UI 构建

    private func setupUI() {
        let container = UIView()
        container.backgroundColor = .systemBackground
        container.layer.cornerRadius = 12
        container.clipsToBounds = true
        view.addSubview(container)
        container.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            container.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            container.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])

        // 标题
        let titleLabel = UILabel()
        titleLabel.text = "验证码"
        titleLabel.font = .boldSystemFont(ofSize: 17)
        titleLabel.textAlignment = .center
        container.addSubview(titleLabel)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        // 图片容器（带边框和圆角）
        let imageContainer = UIView()
        imageContainer.layer.borderWidth = 1
        imageContainer.layer.borderColor = UIColor.separator.cgColor
        imageContainer.layer.cornerRadius = 8
        imageContainer.clipsToBounds = true
        container.addSubview(imageContainer)
        imageContainer.translatesAutoresizingMaskIntoConstraints = false

        imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .secondarySystemBackground
        imageContainer.addSubview(imageView)
        imageView.translatesAutoresizingMaskIntoConstraints = false

        // 加载指示器
        activityIndicator = UIActivityIndicatorView(style: .medium)
        activityIndicator.hidesWhenStopped = true
        activityIndicator.startAnimating()
        imageContainer.addSubview(activityIndicator)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        // URL 标签（显示图片 URL，方便长按复制）
        let urlLabel = UILabel()
        urlLabel.text = imageURL
        urlLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        urlLabel.textColor = .secondaryLabel
        urlLabel.textAlignment = .center
        urlLabel.numberOfLines = 2
        urlLabel.isUserInteractionEnabled = true
        container.addSubview(urlLabel)
        urlLabel.translatesAutoresizingMaskIntoConstraints = false

        // 添加长按复制手势
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(copyURL(_:)))
        urlLabel.addGestureRecognizer(longPress)

        // 输入框
        textField = UITextField()
        textField.placeholder = "输入验证码"
        textField.borderStyle = .roundedRect
        textField.font = .systemFont(ofSize: 16)
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.returnKeyType = .done
        textField.delegate = self
        textField.addTarget(self, action: #selector(textFieldDidChange), for: .editingChanged)
        container.addSubview(textField)
        textField.translatesAutoresizingMaskIntoConstraints = false

        // 按钮区域
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.distribution = .fillEqually
        stackView.spacing = 10
        container.addSubview(stackView)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        // 取消按钮
        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        stackView.addArrangedSubview(cancelButton)

        // 更多操作按钮（禁用/删除书源）
        if sourceKey != nil {
            let moreButton = UIButton(type: .system)
            moreButton.setTitle("更多", for: .normal)
            moreButton.titleLabel?.font = .systemFont(ofSize: 16)
            moreButton.tintColor = .secondaryLabel
            moreButton.addTarget(self, action: #selector(moreOptionsTapped), for: .touchUpInside)
            stackView.addArrangedSubview(moreButton)
        }

        // 确定按钮
        let confirmButton = UIButton(type: .system)
        confirmButton.setTitle("确定", for: .normal)
        confirmButton.titleLabel?.font = .boldSystemFont(ofSize: 16)
        confirmButton.tintColor = .systemBlue
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        stackView.addArrangedSubview(confirmButton)

        // Auto Layout
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

            imageContainer.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            imageContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            imageContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            imageContainer.heightAnchor.constraint(equalToConstant: 120),

            imageView.topAnchor.constraint(equalTo: imageContainer.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor),

            activityIndicator.centerXAnchor.constraint(equalTo: imageContainer.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: imageContainer.centerYAnchor),

            urlLabel.topAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: 6),
            urlLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            urlLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

            textField.topAnchor.constraint(equalTo: urlLabel.bottomAnchor, constant: 12),
            textField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            textField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

            stackView.topAnchor.constraint(equalTo: textField.bottomAnchor, constant: 16),
            stackView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            stackView.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    // MARK: - 图片加载

    private func loadImage() {
        guard let url = URL(string: imageURL) else {
            showImageError("无效 URL")
            return
        }

        let task = URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.activityIndicator.stopAnimating()
                if let error {
                    self?.showImageError(error.localizedDescription)
                    return
                }
                guard let httpResponse = response as? HTTPURLResponse,
                      (200...299).contains(httpResponse.statusCode) else {
                    self?.showImageError("HTTP 错误")
                    return
                }
                guard let data else {
                    self?.showImageError("无数据")
                    return
                }
                self?.imageView.image = UIImage(data: data)
            }
        }
        task.resume()
    }

    private func showImageError(_ message: String) {
        imageView.image = nil
        imageView.contentMode = .center
        let errorLabel = UILabel()
        errorLabel.text = message
        errorLabel.textColor = .tertiaryLabel
        errorLabel.font = .systemFont(ofSize: 13)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        imageView.addSubview(errorLabel)
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            errorLabel.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: imageView.centerYAnchor)
        ])
    }

    // MARK: - 用户交互

    @objc private func confirmTapped() {
        let code = textField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        dismiss(animated: true) { [self] in
            completion(code, .confirm)
        }
    }

    @objc private func cancelTapped() {
        dismiss(animated: true) { [self] in
            completion("", .cancel)
        }
    }

    /// 更多操作：禁用/删除书源菜单 —— 对标 Android WebViewActivity menu_disable_source / menu_delete_source
    @objc private func moreOptionsTapped() {
        let alert = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)

        alert.addAction(UIAlertAction(title: "禁用此书源", style: .default) { [weak self] _ in
            guard let self else { return }
            dismiss(animated: true) {
                self.completion("", .disableSource)
            }
        })

        alert.addAction(UIAlertAction(title: "删除此书源", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let confirm = UIAlertController(
                title: "确认删除",
                message: "确定要删除「\(sourceName ?? "此书源")」吗？\n此操作不可撤销。",
                preferredStyle: .alert
            )
            confirm.addAction(UIAlertAction(title: "取消", style: .cancel))
            confirm.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.completion("", .deleteSource)
                }
            })
            self.present(confirm, animated: true)
        })

        alert.addAction(UIAlertAction(title: "取消", style: .cancel))

        // iPad 需要 popover
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        present(alert, animated: true)
    }

    @objc private func copyURL(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .ended else { return }
        UIPasteboard.general.string = imageURL
        showCopiedToast()
    }

    private func showCopiedToast() {
        let toast = UILabel()
        toast.text = "已复制图片地址"
        toast.textColor = .white
        toast.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        toast.textAlignment = .center
        toast.font = .systemFont(ofSize: 13)
        toast.layer.cornerRadius = 8
        toast.clipsToBounds = true
        toast.alpha = 0
        view.addSubview(toast)
        toast.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -30),
            toast.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            toast.heightAnchor.constraint(equalToConstant: 28)
        ])
        UIView.animate(withDuration: 0.25) {
            toast.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 1.5) {
                toast.alpha = 0
            } completion: { _ in
                toast.removeFromSuperview()
            }
        }
    }

    @objc private func textFieldDidChange() {
        // 回车键触发确认
    }
}

extension VerificationCodeViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        confirmTapped()
        return true
    }
}

#endif
