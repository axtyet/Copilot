import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ImageSearchSession {
    static let shared = ImageSearchSession()

    let controller = ImageSearchController()
    var useURL = false
    var urlText = ""
    var imageFile: PickedImage?

    func reset() {
        controller.clear()
        controller.updatePreview(for: nil)
        useURL = false
        urlText = ""
        imageFile = nil
    }

    private init() {}
}

struct ImageSearchScreen: View {
    var onPickKeyword: (String) -> Void

    @State private var controller: ImageSearchController
    @State private var useURL: Bool
    @State private var urlText: String
    @State private var imageFile: PickedImage?

    init(onPickKeyword: @escaping (String) -> Void) {
        self.onPickKeyword = onPickKeyword
        let session = ImageSearchSession.shared
        _controller = State(initialValue: session.controller)
        _useURL = State(initialValue: session.useURL)
        _urlText = State(initialValue: session.urlText)
        _imageFile = State(initialValue: session.imageFile)
    }
    @State private var isPicking = false
    @State private var isShowingHelp = false
    @State private var browserURL: BrowserLink?
    @State private var isShowingPicker = false
    @State private var photoSelection: PhotosPickerItem?
    @State private var toast: String?
    @FocusState private var isURLFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1

    private var isBusy: Bool { controller.isSearching || isPicking }
    private var draftURL: URL? { useURL ? ImageSearchURL.httpURL(from: urlText) : nil }
    private var canSubmit: Bool {
        !isBusy && (useURL ? !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : imageFile != nil)
    }
    private var showResults: Bool { if case .idle = controller.outcome { false } else { true } }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if isSplitLayout(proxy.size) {
                    splitContent(proxy.size)
                } else {
                    singleColumnContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationTitle("以图搜番")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.primary)
                }
                .tint(.primary)
                .accessibilityLabel("搜图小贴士")
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.callout)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .kazumiGlassCapsule()
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $isShowingHelp) { helpSheet }
        .photosPicker(isPresented: $isShowingPicker, selection: $photoSelection, matching: .images)
        .onChange(of: draftURL, initial: true) { _, url in
            controller.updatePreview(for: url)
        }
        .onChange(of: photoSelection) { _, newValue in
            guard let newValue else { return }
            loadPhoto(newValue)
            photoSelection = nil
        }
        .onDisappear {
            let session = ImageSearchSession.shared
            session.useURL = useURL
            session.urlText = urlText
            session.imageFile = imageFile
        }
    }

    // MARK: - 布局

    private func isSplitLayout(_ size: CGSize) -> Bool {
        if size.width >= KazumiLayout.mediumWidth { return true }
        return size.width >= KazumiLayout.compactWidth
            && size.height < size.width
            && bodyScale < 1.5
    }

    private func padding(for width: CGFloat) -> CGFloat {
        width < KazumiLayout.compactWidth ? 16 : 24
    }

    private var singleColumnContent: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    sourceSection(compact: false)
                    if showResults {
                        resultsSection
                    }
                }
                .frame(maxWidth: showResults ? .infinity : 520, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, padding(for: proxy.size.width))
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func splitContent(_ size: CGSize) -> some View {
        let inset = padding(for: size.width)
        let sourceWidth = showResults
            ? min(max((size.width - inset * 2 - 24) * 0.36, 264), 400)
            : min(size.width - inset * 2, 520)
        return HStack(alignment: .top, spacing: 24) {
            ScrollView {
                sourceSection(compact: size.height < 440)
                    .padding(.bottom, 32)
            }
            .frame(width: sourceWidth)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)

            if showResults {
                ScrollView {
                    resultsSection
                        .padding(.trailing, inset)
                        .padding(.bottom, 32)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.leading, 0)
            } else {
                Spacer(minLength: 0)
                    .padding(.trailing, inset)
            }
        }
        .padding(.leading, inset)
        .padding(.top, 8)
    }

    // MARK: - 选图

    private func sourceSection(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(headlineText(compact: compact))
                .font(showResults || compact ? .title2.weight(.bold) : .largeTitle.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if !showResults && !compact {
                Text("用一张截图，找到番名与出现的集数。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }

            sourceSwitcher
                .padding(.top, compact ? 12 : 24)

            previewSection
                .padding(.top, 16)

            if useURL {
                urlField
                    .padding(.top, 12)
            }

            primaryAction
                .padding(.top, 16)

            Text("由 trace.moe 识别动画截图")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)

            if !showResults && !compact {
                screenshotTip
                    .padding(.top, 24)
            }
        }
    }

    private func headlineText(compact: Bool) -> String {
        if showResults { return String(localized: "搜索图片") }
        return compact ? String(localized: "用截图找到番名") : String(localized: "这一幕，\n出自哪部番？")
    }

    private var sourceSwitcher: some View {
        HStack(spacing: 4) {
            ForEach([false, true], id: \.self) { isURLSource in
                let selected = useURL == isURLSource
                Button {
                    changeSource(toURL: isURLSource)
                } label: {
                    Text(isURLSource ? "图片链接" : "本地截图")
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            Capsule(style: .continuous)
                                .fill(selected ? KazumiPalette.accent(for: colorScheme) : Color.clear)
                        }
                        .foregroundStyle(selected ? KazumiPalette.onAccent(for: colorScheme) : Color.secondary)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
        }
        .padding(4)
        .background(
            Capsule(style: .continuous)
                .fill(KazumiPalette.cardSurface(for: colorScheme))
        )
    }

    @ViewBuilder
    private var previewSection: some View {
        if useURL {
            ImageSearchLinkPreview(
                image: draftURL == controller.previewURL ? controller.previewImage : nil,
                height: previewHeight
            )
        } else if let imageFile {
            Button {
                pickImage()
            } label: {
                Image(uiImage: imageFile.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
                    .background(KazumiPalette.cardSurface(for: colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Label("更换截图", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .kazumiGlassCapsule()
                            .padding(10)
                    }
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("更换截图")
        } else {
            Button {
                pickImage()
            } label: {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("选择一张动画截图")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("JPG、PNG、WebP · 最大 25 MB")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: previewHeight)
                .background(KazumiPalette.cardSurface(for: colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("选择一张动画截图")
        }
    }

    private var previewHeight: CGFloat { showResults ? 168 : 208 }

    private var urlField: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("粘贴图片链接（http / https）", text: $urlText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .focused($isURLFocused)
                .onSubmit { search() }

            if urlText.isEmpty {
                Button {
                    pasteLinkFromClipboard()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("从剪贴板粘贴链接")
            } else {
                Button {
                    urlText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空链接")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(
            KazumiPalette.cardShape(cornerRadius: 14, scheme: colorScheme)
        )
    }

    @ViewBuilder
    private var primaryAction: some View {
        if useURL || imageFile != nil {
            let title: String = {
                if controller.isSearching { return String(localized: "正在识别") }
                if isPicking { return String(localized: "正在读取图片") }
                return useURL ? String(localized: "开始识别") : String(localized: "识别这张截图")
            }()
            Button {
                search()
            } label: {
                HStack(spacing: 6) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "magnifyingglass")
                    }
                    Text(title)
                }
                .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(KazumiPalette.accent(for: colorScheme))
            .disabled(!canSubmit)
            .frame(maxWidth: .infinity)
        }
    }

    private var screenshotTip: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lightbulb")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            VStack(alignment: .leading, spacing: 6) {
                Text("截图小建议")
                    .font(.footnote.weight(.semibold))
                Text("完整保留 16:9 画面、避开字幕遮挡与水印，命中率最高。插画、漫画和大幅裁剪的图片通常无法匹配。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            KazumiPalette.cardShape(cornerRadius: 16, scheme: colorScheme)
        )
    }

    // MARK: - 结果

    @ViewBuilder
    private var resultsSection: some View {
        switch controller.outcome {
        case .idle:
            EmptyView()
        case .searching:
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                Text("正在寻找这一幕")
                    .font(.title3.weight(.bold))
                Text(String(localized: "正在比对动画画面，匹配番名、集数与时间。\n请稍等片刻。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        case let .status(status):
            ImageSearchStatusView(status: status, canRetry: canSubmit, onRetry: search)
        case let .matches(results):
            if let best = results.first {
                resultsContent(best: best, results: results)
            }
        }
    }

    private func resultsContent(best: TraceResultItem, results: [TraceResultItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "找到 \(results.count) 个相似片段"))
                .font(.title3.weight(.bold))
            Text("按画面相似度排序，先对照截图再确认。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 6)

            BestMatchCard(
                result: best,
                onSelect: { pick(best) },
                onPreview: { openExternal($0) }
            )
            .padding(.top, 20)

            if results.count > 1 {
                Text("其他相似片段")
                    .font(.headline)
                    .padding(.top, 28)
                    .padding(.bottom, 12)
                VStack(spacing: 12) {
                    ForEach(results.dropFirst()) { item in
                        OtherMatchRow(result: item) { pick(item) }
                    }
                }
            }
        }
    }

    // MARK: - 弹窗

    private var privacyNotice: AttributedString {
        var text = AttributedString(String(localized: "识别由 trace.moe 提供。开始识别后，所选图片或图片链接会发送至该服务。"))
        if let range = text.range(of: "trace.moe") {
            text[range].link = URL(string: "https://trace.moe")
            text[range].underlineStyle = .single
            text[range].foregroundColor = KazumiPalette.accent(for: colorScheme)
        }
        return text
    }

    private var helpSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("使用动画正片截图，保留原始比例。尽量避开黑边、字幕遮挡、水印与拼接画面。")
                    Text("插画、漫画和经过大幅裁剪的图片通常无法匹配。相似度仅供参考，建议对照画面或预览片段确认。")
                    Text(privacyNotice)
                        .environment(\.openURL, OpenURLAction { url in
                            browserURL = BrowserLink(url: url)
                            return .handled
                        })
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("让截图更容易被找到")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $browserURL) { link in
                InAppBrowser(url: link.url)
                    .ignoresSafeArea()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("知道了") { isShowingHelp = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 行为

    private func pasteLinkFromClipboard() {
        guard let value = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              ImageSearchURL.httpURL(from: value) != nil
        else {
            withAnimation(.snappy) { toast = String(localized: "剪贴板里没有可用的图片链接") }
            Task {
                try? await Task.sleep(for: .seconds(2))
                withAnimation(.snappy) { toast = nil }
            }
            return
        }
        useURL = true
        urlText = value
    }

    private func pickImage() {
        guard !isBusy else { return }
        isURLFocused = false
        isShowingPicker = true
    }

    private func loadPhoto(_ item: PhotosPickerItem) {
        isPicking = true
        Task {
            defer { isPicking = false }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    controller.rejectInput(.unreadablePhoto)
                    return
                }
                let picked = await PickedImage.prepare(from: data, fileName: "screenshot")
                guard let picked else {
                    controller.rejectInput(.unreadablePhoto)
                    return
                }
                adopt(picked)
            } catch {
                controller.rejectInput(.unreadablePhoto)
            }
        }
    }

    private func adopt(_ picked: PickedImage) {
        useURL = false
        controller.updatePreview(for: nil)
        imageFile = picked
        let session = ImageSearchSession.shared
        session.useURL = false
        session.imageFile = picked
        Task {
            await controller.search(imageData: picked.jpegData)
        }
    }

    private func changeSource(toURL: Bool) {
        guard !isBusy, useURL != toURL else { return }
        isURLFocused = false
        useURL = toURL
        controller.updatePreview(for: draftURL)
    }

    private func search() {
        guard !isBusy else { return }
        if useURL {
            isURLFocused = false
            guard let sourceURL = draftURL else {
                controller.rejectInput(.invalidLink)
                return
            }
            controller.updatePreview(for: sourceURL)
            Task { await controller.search(imageURL: sourceURL) }
        } else if let file = imageFile {
            Task { await controller.search(imageData: file.jpegData) }
        }
    }

    private func pick(_ result: TraceResultItem) {
        onPickKeyword(result.displayTitle)
        dismiss()
    }

    private func openExternal(_ url: URL) {
        UIApplication.shared.open(url, options: [:]) { success in
            guard !success else { return }
            withAnimation(.snappy) { toast = String(localized: "暂时无法打开链接，请稍后再试") }
            Task {
                try? await Task.sleep(for: .seconds(2))
                withAnimation(.snappy) { toast = nil }
            }
        }
    }
}

private struct BrowserLink: Identifiable {
    let id = UUID()
    let url: URL
}

struct PickedImage: @unchecked Sendable {
    let image: UIImage
    let fileName: String
    let jpegData: Data

    static func prepare(from rawData: Data, fileName: String) async -> PickedImage? {
        let decoded: UIImage? = {
            guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
                return UIImage(data: rawData)
            }
            if let cgImage = ImageSearchImageDecoder.thumbnail(from: source) {
                return UIImage(cgImage: cgImage)
            }
            let fallbackOptions: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, fallbackOptions as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
            return UIImage(data: rawData)
        }()
        guard let image = decoded,
              let jpeg = image.jpegData(compressionQuality: 0.85),
              !jpeg.isEmpty
        else { return nil }
        return PickedImage(image: image, fileName: fileName, jpegData: jpeg)
    }
}
