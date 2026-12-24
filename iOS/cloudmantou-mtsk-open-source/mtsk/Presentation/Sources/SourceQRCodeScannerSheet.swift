import SwiftUI
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(PhotosUI)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// 书源二维码扫描页：支持摄像头实时扫码 + 从相册选取二维码图片识别。
struct SourceQRCodeScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onScanned: (String) -> Void

    @State private var cameraStatus: CameraPermissionState = .checking
    @State private var isTorchOn = false
    @State private var isPhotoPickerPresented = false
    @State private var statusMessage: String?
    @State private var didDeliverResult = false

    private enum CameraPermissionState {
        case checking
        case authorized
        case denied
        case unavailable
    }

    var body: some View {
        CompatibleNavigationRoot {
            ZStack {
                Color.black.ignoresSafeArea()

                switch cameraStatus {
                case .authorized:
                    #if canImport(AVFoundation) && canImport(UIKit)
                    QRCodeCameraPreview(
                        isTorchOn: $isTorchOn,
                        isPaused: isPhotoPickerPresented || didDeliverResult,
                        onDetect: { code in
                            deliverScannedCode(code)
                        },
                        onUnavailable: {
                            cameraStatus = .unavailable
                        }
                    )
                    .ignoresSafeArea()
                    #endif
                    scannerReticleOverlay
                case .checking:
                    ProgressView("正在准备相机…")
                        .tint(.white)
                        .foregroundStyle(.white)
                case .denied:
                    permissionFallbackView(
                        title: "未开启相机权限",
                        message: "请在系统设置中允许访问相机，或直接点击下方按钮从相册选择书源二维码图片。",
                        showsSettingsButton: true
                    )
                case .unavailable:
                    permissionFallbackView(
                        title: "当前设备无法使用相机",
                        message: "你可以直接从相册选择包含书源链接的二维码图片进行导入。",
                        showsSettingsButton: false
                    )
                }
            }
            .navigationTitle("扫码导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("相册") { isPhotoPickerPresented = true }
                        .accessibilityIdentifier("sources.qr.photoButton")
                }
            }
            .task {
                await checkCameraPermission()
            }
            #if canImport(PhotosUI) && canImport(UIKit)
            .sheet(isPresented: $isPhotoPickerPresented) {
                QRCodePhotoPicker { result in
                    isPhotoPickerPresented = false
                    switch result {
                    case .cancelled:
                        break
                    case .failed:
                        statusMessage = "无法读取所选图片，请重试"
                    case .image(let image):
                        if let decoded = Self.decodeQRCode(from: image) {
                            deliverScannedCode(decoded)
                        } else {
                            statusMessage = "未在所选图片中识别到二维码"
                        }
                    }
                }
            }
            #endif
        }
    }

    private var scannerReticleOverlay: some View {
        VStack(spacing: 18) {
            Spacer()
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.92), lineWidth: 2.5)
                .frame(width: 240, height: 240)
                .background(Color.white.opacity(0.03).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)))
            Text("将香色 / 阅读书源二维码放入框内自动识别")
                .appFont(size: 13.5, weight: .medium)
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if let statusMessage {
                Text(statusMessage)
                    .appFont(size: 12.5)
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
            }
            Spacer()
            HStack(spacing: 28) {
                Button {
                    isTorchOn.toggle()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 20))
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(Color.white.opacity(isTorchOn ? 0.28 : 0.16)))
                        Text(isTorchOn ? "关闭手电" : "手电筒")
                            .appFont(size: 12)
                    }
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    isPhotoPickerPresented = true
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 20))
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                        Text("从相册选择")
                            .appFont(size: 12)
                    }
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 34)
        }
    }

    private func permissionFallbackView(title: String, message: String, showsSettingsButton: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.8))
            Text(title)
                .appFont(size: 17, weight: .semibold)
                .foregroundStyle(.white)
            Text(message)
                .appFont(size: 13.5)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if let statusMessage {
                Text(statusMessage)
                    .appFont(size: 12.5)
                    .foregroundStyle(.yellow)
            }
            HStack(spacing: 12) {
                Button("从相册选择二维码") {
                    isPhotoPickerPresented = true
                }
                .buttonStyle(.borderedProminent)
                if showsSettingsButton {
                    Button("前往设置") {
                        #if canImport(UIKit)
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                        #endif
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            }
            .padding(.top, 6)
        }
    }

    private func deliverScannedCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !didDeliverResult else { return }
        didDeliverResult = true
        AppHaptics.selection()
        dismiss()
        onScanned(trimmed)
    }

    private func checkCameraPermission() async {
        #if canImport(AVFoundation)
        guard AVCaptureDevice.default(for: .video) != nil else {
            cameraStatus = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraStatus = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraStatus = granted ? .authorized : .denied
        case .denied, .restricted:
            cameraStatus = .denied
        @unknown default:
            cameraStatus = .unavailable
        }
        #else
        cameraStatus = .unavailable
        #endif
    }

    #if canImport(CoreImage) && canImport(UIKit)
    private static func decodeQRCode(from image: UIImage) -> String? {
        guard let ciImage = CIImage(image: image)
            ?? image.cgImage.map({ CIImage(cgImage: $0) }) else {
            return nil
        }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) as? [CIQRCodeFeature] ?? []
        return features.compactMap(\.messageString).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    #endif
}

#if canImport(AVFoundation) && canImport(UIKit)
private struct QRCodeCameraPreview: UIViewControllerRepresentable {
    @Binding var isTorchOn: Bool
    let isPaused: Bool
    let onDetect: (String) -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> QRCodeCameraViewController {
        let vc = QRCodeCameraViewController()
        vc.onDetect = onDetect
        vc.onUnavailable = onUnavailable
        vc.setPaused(isPaused)
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCodeCameraViewController, context: Context) {
        uiViewController.setPaused(isPaused)
        uiViewController.setTorch(isPaused ? false : isTorchOn)
    }
}

private final class QRCodeCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onDetect: ((String) -> Void)?
    var onUnavailable: (() -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "mtsk.qr.camera.session")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false
    private var isVisible = false
    private var isPaused = false
    private var hasDetected = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        updateSessionRunningState()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        setTorch(false)
        updateSessionRunningState()
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            setTorch(false)
        }
        updateSessionRunningState()
    }

    func setTorch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video),
              device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        } catch {}
    }

    private func updateSessionRunningState() {
        guard isConfigured else { return }
        let shouldRun = isVisible && !isPaused && !hasDetected
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if shouldRun {
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            } else if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { [weak self] in self?.onUnavailable?() }
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            DispatchQueue.main.async { [weak self] in self?.onUnavailable?() }
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
        isConfigured = true
        updateSessionRunningState()
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasDetected, !isPaused else { return }
        for object in metadataObjects {
            if let readable = object as? AVMetadataMachineReadableCodeObject,
               let value = readable.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                hasDetected = true
                updateSessionRunningState()
                onDetect?(value)
                return
            }
        }
    }
}
#endif

#if canImport(PhotosUI) && canImport(UIKit)
private enum QRCodePhotoPickResult {
    case cancelled
    case failed
    case image(UIImage)
}

private struct QRCodePhotoPicker: UIViewControllerRepresentable {
    let onComplete: (QRCodePhotoPickResult) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onComplete: (QRCodePhotoPickResult) -> Void
        init(onComplete: @escaping (QRCodePhotoPickResult) -> Void) { self.onComplete = onComplete }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let first = results.first else {
                onComplete(.cancelled)
                return
            }
            let provider = first.itemProvider
            guard provider.canLoadObject(ofClass: UIImage.self) else {
                onComplete(.failed)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                DispatchQueue.main.async {
                    if let image = object as? UIImage {
                        self.onComplete(.image(image))
                    } else {
                        self.onComplete(.failed)
                    }
                }
            }
        }
    }
}
#endif
