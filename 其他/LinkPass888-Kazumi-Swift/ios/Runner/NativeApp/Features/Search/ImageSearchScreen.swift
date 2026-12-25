//
//  ImageSearchScreen.swift
//  Kazumi
//
//  1:1 复刻 lib/pages/search/image_search_page.dart（入口在搜索页顶栏的「以图搜番」按钮）：
//  * 本地截图 / 图片链接两种来源；编辑草稿或切换来源不影响上一次提交结果。
//  * 链接输入 500ms 防抖后展示预览；
//  * 宽屏（>= 840pt，或横屏 >= 600pt 且字号未放大）左右分栏：左侧选图、右侧结果；
//  * 点选结果把番名回传给搜索页，由搜索页直接检索。
//

import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 跨导航栈保留最近一次以图搜番的输入与识别结果：点选某条结果跳回搜索页后，
/// 再次进入以图搜番（或返回）无需重新选图与二次识别（U7）。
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
    /// 搜索页拿到识别结果后的回调：把番名填进搜索框并立即搜索。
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
    /// 介绍里那颗句内链接点开后的地址（走应用内浏览器）。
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
    // 草稿是否合法、预览是否成功，都在真正提交后反馈；输入时不改上次结果。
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
            // 复位选择项：同一张图再次选中时也要能触发 onChange。
            photoSelection = nil
        }
        .onDisappear {
            // U7：把当前图片来源与输入同步回会话缓存，点选结果返回搜索页后再进来仍保留全部识别结果。
            let session = ImageSearchSession.shared
            session.useURL = useURL
            session.urlText = urlText
            session.imageFile = imageFile
        }
    }

    // MARK: - 布局

    /// 与原版一致：宽屏左右分栏；横屏且字号未放大时同样分栏。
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
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)

            if showResults {
                ScrollView {
                    resultsSection
                        .padding(.trailing, inset)
                        .padding(.bottom, 32)
                }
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

    /// 对应 _buildSource。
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

    /// 对应 _ImageSourceSelector：本地截图 / 图片链接。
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

    /// 对应 _buildPreview：本地图片直接显示，链接图先加载预览。
    @ViewBuilder
    private var previewSection: some View {
        if useURL {
            ImageSearchLinkPreview(
                image: draftURL == controller.previewURL ? controller.previewImage : nil,
                height: previewHeight
            )
        } else if let imageFile {
            // 整块图都能点：主按钮删掉之后，「更换截图」那枚小胶囊只是提示，
            // 点它和点图是同一件事（Colo 1115）。读屏念「更换截图」。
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

    /// 对应 _buildPrimaryAction。
    ///
    /// 本地截图模式下**没有图时这颗按钮根本不出现**：入口只剩预览区那张卡片
    /// （LP 1112、Ato 1108）。链接模式只有在草稿为空或忙碌时不可提交。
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

    /// 对应 _ScreenshotTip：截图的小建议。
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

    /// 对应 _ImageSearchResults。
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
                // 行距 12（Colo 3102）：原来 4，几行挤在一起。
                VStack(spacing: 12) {
                    ForEach(results.dropFirst()) { item in
                        OtherMatchRow(result: item) { pick(item) }
                    }
                }
            }
        }
    }

    // MARK: - 弹窗

    /// 第三段：站点名是主题色＋下划线的链接（Colo 3103），其余是普通正文。
    private var privacyNotice: AttributedString {
        var text = AttributedString(String(localized: "识别由 trace.moe 提供。开始识别后，所选图片或图片链接会发送至该服务。"))
        if let range = text.range(of: "trace.moe") {
            text[range].link = URL(string: "https://trace.moe")
            text[range].underlineStyle = .single
            text[range].foregroundColor = KazumiPalette.accent(for: colorScheme)
        }
        return text
    }

    /// 对应 _showHelp。
    private var helpSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("使用动画正片截图，保留原始比例。尽量避开黑边、字幕遮挡、水印与拼接画面。")
                    Text("插画、漫画和经过大幅裁剪的图片通常无法匹配。相似度仅供参考，建议对照画面或预览片段确认。")
                    // 站点名做成链接、主题色、点了跳过去（LP 3092 / Camo 3093）：
                    // 地址就在这句话里，不再单独给一颗「访问 trace.moe」的按钮。
                    // 「发送至该服务」是隐私告知，不能删。
                    Text(privacyNotice)
                        // 句内的链接点了在 App 内打开，不跳出去（Colo 3098）。
                        // 命中区就是那几个字，不撑到 44 高，免得把行距顶开。
                        .environment(\.openURL, OpenURLAction { url in
                            browserURL = BrowserLink(url: url)
                            return .handled
                        })
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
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

    /// 从剪贴板读出一个 http(s) 图片链接。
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

    /// 对应 _pickImage：点一下直接开相册，只有这一条来源（原版也只有相册；
    /// LP 1112 要的是「点一下直接从相册选择」，所以中间那层菜单连同拍照、文件一起删）。
    private func pickImage() {
        guard !isBusy else { return }
        isURLFocused = false
        isShowingPicker = true
    }

    /// 相册选择结果：后台用 ImageIO 解码并压缩为 JPEG 后上传，避免阻塞主线程。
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

    /// 采用新图片：清空上一次的识别结果，回到本地截图模式，并自动发起识别（U7）。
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

    /// 对应 _changeSource。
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

    /// 对应 onSelect：把番名回传给搜索页。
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

/// `.sheet(item:)` 要一个 Identifiable，URL 不是，包一层最省事。
private struct BrowserLink: Identifiable {
    let id = UUID()
    let url: URL
}

/// 已选中的本地图片：保留缩放后的 UIImage 用于预览，并持有后台预压缩好的 JPEG 上传数据。
struct PickedImage: @unchecked Sendable {
    let image: UIImage
    let fileName: String
    let jpegData: Data

    /// 在后台用 ImageIO 解码长边 ≤ 1600px 的缩略图，并编码为质量 0.85 的 JPEG。
    /// 是 async：调用方 await 时在通用执行器上跑，不占主线程。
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
