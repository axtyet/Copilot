import UIKit
import UniformTypeIdentifiers

@MainActor
final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    typealias Completion = (Result<[URL], Error>) -> Void

    private static var bridges: [ObjectIdentifier: DocumentPickerBridge] = [:]
    private let picker: UIDocumentPickerViewController
    private let completion: Completion
    private var didFinish = false

    private init(picker: UIDocumentPickerViewController, completion: @escaping Completion) {
        self.picker = picker
        self.completion = completion
    }

    // MARK: - 入口

    static func open(
        types: [UTType],
        asCopy: Bool = true,
        startingDirectory: URL? = nil,
        from host: UIViewController? = nil,
        completion: @escaping Completion
    ) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.directoryURL = startingDirectory
        present(picker, from: host, mode: asCopy ? "拷贝" : "原地", allowsMultipleSelection: false, completion: completion)
    }

    static func export(
        url: URL,
        startingDirectory: URL? = defaultExportDirectory(),
        from host: UIViewController? = nil,
        completion: @escaping Completion
    ) {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.directoryURL = startingDirectory
        present(picker, from: host, mode: "存储", allowsMultipleSelection: nil, completion: completion)
    }

    private static func defaultExportDirectory() -> URL? {
        #if targetEnvironment(macCatalyst)
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #else
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
           FileManager.default.fileExists(atPath: downloads.path) {
            return downloads
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #endif
    }

    // MARK: - 呈现

    private static func present(
        _ picker: UIDocumentPickerViewController,
        from host: UIViewController?,
        mode: String,
        allowsMultipleSelection: Bool?,
        completion: @escaping Completion
    ) {
        logCapabilities()
        KazumiLogBuffer.storage("文件面板：已打开（\(mode)模式）")
        guard let host = host ?? topViewController(),
              host.presentedViewController == nil,
              !host.isBeingDismissed,
              host.transitionCoordinator == nil else {
            completion(.failure(PickerError.noHost))
            return
        }
        let bridge = DocumentPickerBridge(picker: picker, completion: completion)
        Self.bridges[ObjectIdentifier(picker)] = bridge
        picker.delegate = bridge
        picker.presentationController?.delegate = bridge
        if let allowsMultipleSelection {
            picker.allowsMultipleSelection = allowsMultipleSelection
        }
        picker.shouldShowFileExtensions = true
        host.present(picker, animated: true)
    }

    private static func logCapabilities() {
        let info = Bundle.main.infoDictionary ?? [:]
        func flag(_ key: String) -> String {
            (info[key] as? Bool) == true ? "是" : "否"
        }
        let types = (info["CFBundleDocumentTypes"] as? [[String: Any]])?.count ?? 0
        KazumiLogBuffer.storage(
            "文件面板：iOS \(UIDevice.current.systemVersion)，允许原地打开=\(flag("LSSupportsOpeningDocumentsInPlace"))，文件 App 可见=\(flag("UIFileSharingEnabled"))，声明可打开类型=\(types) 条"
        )
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScenes = scenes.filter { $0.activationState == .foregroundActive }
        let targetScenes = activeScenes.isEmpty
            ? scenes.filter { $0.activationState == .foregroundInactive }
            : activeScenes
        let windows = targetScenes.flatMap(\.windows)
        guard var top = windows.first(where: \.isKeyWindow)?.rootViewController
            ?? windows.first?.rootViewController
        else { return nil }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        KazumiLogBuffer.storage("文件面板：选中 \(urls.map(\.lastPathComponent).joined(separator: ", "))")
        finish(.success(urls))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        KazumiLogBuffer.storage("文件面板：已取消")
        finish(.failure(PickerError.cancelled))
    }

    // MARK: - UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        KazumiLogBuffer.storage("文件面板：手势关闭")
        finish(.failure(PickerError.cancelled))
    }

    private func finish(_ result: Result<[URL], Error>) {
        guard !didFinish else { return }
        didFinish = true
        Self.bridges[ObjectIdentifier(picker)] = nil
        completion(result)
    }

    enum PickerError: LocalizedError {
        case cancelled
        case noHost

        var errorDescription: String? {
            switch self {
            case .cancelled: return "已取消"
            case .noHost: return "打不开文件面板"
            }
        }
    }
}
