import SwiftUI
import WebKit

struct LocalEPUBImageReference: Identifiable {
    let fileURL: URL
    let mimeType: String
    let fragment: String?
    let alternativeText: String

    var id: String { fileURL.absoluteString + "#" + (fragment ?? "") }

    init?(path: String, root: URL, alternativeText: String) {
        guard let resource = try? LocalBookFiles.resource(path, in: root),
              let components = URLComponents(url: resource, resolvingAgainstBaseURL: true) else { return nil }
        let file = URL(fileURLWithPath: resource.path).standardizedFileURL.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        switch file.pathExtension.lowercased() {
        case "jpg", "jpeg": mimeType = "image/jpeg"
        case "png": mimeType = "image/png"
        case "svg": mimeType = "image/svg+xml"
        case "gif": mimeType = "image/gif"
        default: return nil
        }
        fileURL = file
        fragment = components.percentEncodedFragment
        let text = alternativeText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.alternativeText = text.isEmpty ? String(localized: "书籍插图") : text
    }
}

struct LocalEPUBImagePreview: View {
    let image: LocalEPUBImageReference
    var gallery: [LocalEPUBImageReference] = []
    let background: Color
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String
    @State private var loadStates: [String: LocalEPUBImageLoadState] = [:]

    init(image: LocalEPUBImageReference, gallery: [LocalEPUBImageReference] = [], background: Color) {
        self.image = image
        self.gallery = gallery
        self.background = background
        _selectedID = State(initialValue: image.id)
    }

    private var items: [LocalEPUBImageReference] {
        if gallery.count > 1, gallery.contains(where: { $0.id == image.id }) {
            return gallery
        }
        return [image]
    }

    private var currentIndex: Int {
        items.firstIndex(where: { $0.id == selectedID }) ?? 0
    }

    var body: some View {
        CompatibleNavigationRoot {
            ZStack {
                background.ignoresSafeArea()
                if items.count > 1 {
                    TabView(selection: $selectedID) {
                        ForEach(items) { item in
                            imagePage(item).tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    imagePage(image)
                }
            }
            .navigationTitle(items.count > 1 ? "图片预览 · \(currentIndex + 1)/\(items.count)" : "图片预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("local.reader.image.close")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if items.count > 1 {
                        Button {
                            guard currentIndex > 0 else { return }
                            selectedID = items[currentIndex - 1].id
                        } label: {
                            Label("上一张", systemImage: "chevron.left")
                        }
                        .disabled(currentIndex <= 0)
                        Spacer()
                        Text(items[currentIndex].alternativeText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            guard currentIndex + 1 < items.count else { return }
                            selectedID = items[currentIndex + 1].id
                        } label: {
                            Label("下一张", systemImage: "chevron.right")
                        }
                        .disabled(currentIndex + 1 >= items.count)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func imagePage(_ item: LocalEPUBImageReference) -> some View {
        let state = loadStates[item.id] ?? .loading
        ZStack {
            LocalEPUBImageWebView(image: item) { loadStates[item.id] = $0 }
                .accessibilityHidden(state != .ready)
                .allowsHitTesting(state == .ready)
            switch state {
            case .loading:
                ProgressView("正在打开图片…")
            case .failed:
                Text("图片无法打开").padding()
            case .ready:
                EmptyView()
            }
        }
    }
}

private enum LocalEPUBImageLoadState {
    case loading, ready, failed
}

private struct LocalEPUBImageWebView: UIViewRepresentable {
    let image: LocalEPUBImageReference
    let onLoadState: (LocalEPUBImageLoadState) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(image: image, onLoadState: onLoadState) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(context.coordinator, forURLScheme: Self.scheme)
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: Self.message)
        config.userContentController.addUserScript(WKUserScript(source: Self.observeImage,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        view.loadHTMLString(document, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.dismantle()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: message, contentWorld: .defaultClient)
        view.stopLoading()
    }

    private static let scheme = "mtsk-epub-image"
    private static let message = "localEPUBImageLoadState"

    private var document: String {
        func attribute(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var source = URLComponents()
        source.scheme = Self.scheme
        source.host = "resource"
        source.path = "/image"
        source.percentEncodedFragment = image.fragment
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=5">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(Self.scheme):; style-src 'unsafe-inline'">
        <style>
        html, body { margin: 0; width: 100%; height: 100%; }
        img { display: block; width: 100%; height: 100%; object-fit: contain; -webkit-touch-callout: none; user-select: none; }
        </style></head><body>
        <img src="\(attribute(source.string ?? ""))" alt="\(attribute(image.alternativeText))" draggable="false">
        </body></html>
        """
    }

    private static let observeImage = """
    (() => {
        const image = document.images[0];
        const report = () => window.webkit.messageHandlers.localEPUBImageLoadState.postMessage(image.naturalWidth > 0);
        if (image.complete) report();
        else {
            image.addEventListener('load', report, { once: true });
            image.addEventListener('error', report, { once: true });
        }
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKURLSchemeHandler {
        private let image: LocalEPUBImageReference
        private let onLoadState: (LocalEPUBImageLoadState) -> Void
        private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
        private var active = true

        init(image: LocalEPUBImageReference, onLoadState: @escaping (LocalEPUBImageLoadState) -> Void) {
            self.image = image
            self.onLoadState = onLoadState
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            guard active, let url = urlSchemeTask.request.url,
                  url.scheme == LocalEPUBImageWebView.scheme, url.host == "resource", url.path == "/image" else {
                urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
                return
            }
            let id = ObjectIdentifier(urlSchemeTask)
            let file = image.fileURL
            let read = Task.detached(priority: .userInitiated) { try Data(contentsOf: file, options: .mappedIfSafe) }
            reads[id] = Task { [weak self] in
                let result = await withTaskCancellationHandler {
                    await read.result
                } onCancel: {
                    read.cancel()
                }
                guard let self, self.active, !Task.isCancelled, self.reads.removeValue(forKey: id) != nil else { return }
                switch result {
                case .success(let data):
                    urlSchemeTask.didReceive(URLResponse(url: url, mimeType: self.image.mimeType,
                        expectedContentLength: data.count, textEncodingName: nil))
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                case .failure(let error):
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
            reads.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
        }

        func dismantle() {
            active = false
            for read in reads.values { read.cancel() }
            reads.removeAll()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard active, message.frameInfo.isMainFrame, let loaded = message.body as? Bool else { return }
            onLoadState(loaded ? .ready : .failed)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if active { onLoadState(.failed) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if active { onLoadState(.failed) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if active { onLoadState(.failed) }
        }
    }
}
