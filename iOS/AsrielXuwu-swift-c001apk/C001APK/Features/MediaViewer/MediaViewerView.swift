import CoolapkKit
import CoreGraphics
import os
import Photos
import PhotosUI
import SwiftUI
import UIKit

private struct MediaContrastState: Equatable, Sendable {
    var topIsLight: Bool = false
    var bottomIsLight: Bool = false
}

public struct MediaViewerView: View {
    public let presentation: MediaViewerPresentation

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.zoomNamespace) private var zoomNamespace

    @State private var currentIndex: Int
    @State private var scrolledIndex: Int?
    @State private var showControls = true
    @State private var loopLivePhoto = false
    @State private var replayLiveToken = 0
    @State private var contrastByIndex: [Int: MediaContrastState] = [:]
    @State private var hdrByIndex: [Int: Bool] = [:]
    @State private var liveByIndex: [Int: Bool] = [:]
    @State private var livePlayingByIndex: [Int: Bool] = [:]
    @State private var sessionDisableHDR: Bool? = nil
    @State private var resolvedURLsByIndex: [Int: String] = [:]

    public init(presentation: MediaViewerPresentation) {
        self.presentation = presentation
        self._currentIndex = State(initialValue: presentation.initialIndex)
        self._scrolledIndex = State(initialValue: presentation.initialIndex)
    }

    private var currentItem: FeedMedia {
        presentation.items[currentIndex]
    }

    private var currentContrast: MediaContrastState {
        contrastByIndex[currentIndex] ?? MediaContrastState()
    }

    public var body: some View {
        GeometryReader { safeGeo in
            let safeInsets = safeGeo.safeAreaInsets
            let totalWidth = safeGeo.size.width + safeInsets.leading + safeInsets.trailing
            let totalHeight = safeGeo.size.height + safeInsets.top + safeInsets.bottom
            let containerSize = CGSize(width: totalWidth, height: totalHeight)

            ZStack {
                Color.black.ignoresSafeArea(.all)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(presentation.items.enumerated()), id: \.offset) { index, item in
                            let effectiveDisableHDR = sessionDisableHDR ?? appState.settings.disableHDR
                            MediaPageItemView(
                                item: item,
                                chatContext: presentation.chatContextsByIndex[index],
                                pageIndex: index,
                                activeIndex: $currentIndex,
                                containerSize: containerSize,
                                disableHDR: effectiveDisableHDR,
                                autoPlayLivePhoto: appState.settings.livePhotoAutoPlay,
                                isLoopingLivePhoto: loopLivePhoto && index == currentIndex,
                                replayTrigger: index == currentIndex ? replayLiveToken : 0,
                                onToggleControls: {
                                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                                },
                                onContrastDetected: { contrast in
                                    if contrastByIndex[index] != contrast {
                                        contrastByIndex[index] = contrast
                                    }
                                },
                                onMediaCapabilitiesDetected: { hasHDR, isLive in
                                    hdrByIndex[index] = hasHDR
                                    liveByIndex[index] = isLive
                                },
                                onLivePlayingChanged: { playing in
                                    livePlayingByIndex[index] = playing
                                },
                                onResolvedURL: { resolved in
                                    if !resolved.isEmpty {
                                        resolvedURLsByIndex[index] = resolved
                                    }
                                }
                            )
                            .frame(width: containerSize.width, height: containerSize.height)
                            .ignoresSafeArea(.all)
                            .id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $scrolledIndex)
                .ignoresSafeArea(.all)
                .onChange(of: scrolledIndex) { _, newValue in
                    if let newValue, (0..<presentation.items.count).contains(newValue), newValue != currentIndex {
                        currentIndex = newValue
                    }
                }

                if showControls {
                    controlsOverlay(safeInsets: safeInsets)
                }

                if let toast = appState.toastMessage {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, max(resolvedBottomSafeInset(from: safeInsets), 24) + 64)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(200)
                    .allowsHitTesting(false)
                }
            }
            .animation(.snappy(duration: 0.22), value: appState.toastMessage)
            .frame(width: containerSize.width, height: containerSize.height)
            .ignoresSafeArea(.all)
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear {
            if appState.settings.livePhotoLoopPlay {
                loopLivePhoto = true
            }
        }
        .applyZoomTransition(sourceID: presentation.sourceID(at: currentIndex), in: zoomNamespace)
    }

    private func controlsOverlay(safeInsets: EdgeInsets) -> some View {
        let topTint: Color = currentContrast.topIsLight ? .black : .white
        let bottomTint: Color = currentContrast.bottomIsLight ? .black : .white
        let effectiveTop = max(resolvedTopSafeInset(from: safeInsets), 44)
        let effectiveBottom = max(resolvedBottomSafeInset(from: safeInsets), 20)

        return VStack {
            GlassEffectContainer(spacing: 4) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 38, height: 38)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .foregroundStyle(topTint)

                    Spacer()

                    Text("\(currentIndex + 1) / \(presentation.items.count)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .foregroundStyle(topTint)

                    Spacer()

                    let showHDRBadge = currentItem.isHdr || (hdrByIndex[currentIndex] ?? false)
                    let showLiveBadge = currentItem.isLivePhoto || (liveByIndex[currentIndex] ?? false)
                    let isHDREnabled = !(sessionDisableHDR ?? appState.settings.disableHDR)
                    let isLivePlaying = livePlayingByIndex[currentIndex] ?? false

                    if showHDRBadge || showLiveBadge {
                        HStack(spacing: 12) {
                            if showHDRBadge {
                                Button {
                                    sessionDisableHDR = isHDREnabled
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: isHDREnabled ? "sparkles" : "eye.slash")
                                        Text(isHDREnabled ? "HDR" : "SDR")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .glassEffect(.regular.interactive(), in: .capsule)
                                }
                                .foregroundStyle(isHDREnabled ? Color.yellow : topTint)
                            }

                            if showLiveBadge {
                                Button {
                                    if loopLivePhoto {
                                        loopLivePhoto = false
                                    } else if isLivePlaying {
                                        loopLivePhoto = true
                                    } else {
                                        replayLiveToken += 1
                                    }
                                } label: {
                                    Label(loopLivePhoto ? "循环中" : "Live", systemImage: "livephoto")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .glassEffect(.regular.interactive(), in: .capsule)
                                }
                                .foregroundStyle((loopLivePhoto || isLivePlaying) ? Color.accentColor : topTint)
                            }
                        }
                    } else {
                        Color.clear.frame(width: 38, height: 38)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, effectiveTop + 6)

            Spacer()

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    let isLive = currentItem.isLivePhoto || (liveByIndex[currentIndex] ?? false)
                    let pillMinWidth: CGFloat = isLive ? 132 : 116
                    Button {
                        Task { await saveMedia(item: currentItem) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.to.line")
                                .font(.subheadline.weight(.semibold))
                            Text(isLive ? "保存实况原件" : "保存原图")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 16)
                        .frame(minWidth: pillMinWidth, minHeight: 40, maxHeight: 40)
                        .contentShape(Capsule())
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .foregroundStyle(bottomTint)

                    if presentation.items.count > 1 {
                        Button {
                            Task { await saveAllMedia() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.stack.3d.down.right")
                                    .font(.subheadline.weight(.semibold))
                                Text("保存全部")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 16)
                            .frame(minWidth: pillMinWidth, minHeight: 40, maxHeight: 40)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Capsule())
                        .foregroundStyle(bottomTint)
                    }

                    Button {
                        let link = resolvedURLsByIndex[currentIndex] ?? currentItem.sourceUrl
                        if link.isEmpty {
                            appState.showToast("本地图片暂无链接")
                        } else {
                            appState.copyLinkToPasteboard(link, toastMessage: "已复制图片链接")
                        }
                    } label: {
                        Image(systemName: "link")
                            .font(.body.weight(.medium))
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .foregroundStyle(bottomTint)
                }
            }
            .padding(.bottom, effectiveBottom + 8)
        }
        .ignoresSafeArea(.all)
        .transition(.opacity)
    }

    private func resolvedTopSafeInset(from safeInsets: EdgeInsets) -> CGFloat {
        if safeInsets.top > 0 { return safeInsets.top }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first?.keyWindow?.safeAreaInsets.top
            ?? scenes.first?.windows.first?.safeAreaInsets.top
            ?? 48
    }

    private func resolvedBottomSafeInset(from safeInsets: EdgeInsets) -> CGFloat {
        if safeInsets.bottom > 0 { return safeInsets.bottom }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first?.keyWindow?.safeAreaInsets.bottom
            ?? scenes.first?.windows.first?.safeAreaInsets.bottom
            ?? 20
    }

    private func saveMedia(item: FeedMedia) async {
        if let chatContext = presentation.chatContextsByIndex[currentIndex] {
            await saveChatMediaToPhotos(item: item, chatContext: chatContext)
            return
        }
        await MediaActionsContextMenu.saveImageToPhotos(
            item,
            appState: appState,
            forceLiveCheck: liveByIndex[currentIndex] ?? false
        )
    }

    private func saveChatMediaToPhotos(item: FeedMedia, chatContext: ChatMediaContext) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            appState.showToast("请在系统设置中允许访问相册")
            return
        }
        guard let payload = await Self.fetchChatMediaPayload(item: item, chatContext: chatContext, appState: appState) else {
            appState.showToast("图片下载失败")
            return
        }
        let isGif = item.isGif || payload.data.starts(with: [0x47, 0x49, 0x46])
        guard let photoFileURL = await MediaActionsContextMenu.prepareCompatiblePhotoFile(from: payload.data, isGif: isGif) else {
            appState.showToast("图片格式解析失败")
            return
        }
        let saved = await MediaActionsContextMenu.performPhotoLibrarySave(photoFileURL: photoFileURL, pairedVideoURL: nil)
        if saved {
            appState.showToast("已保存到相册")
        } else if let uiImage = UIImage(data: payload.data) {
            UIImageWriteToSavedPhotosAlbum(uiImage, nil, nil, nil)
            appState.showToast("已保存到相册")
        } else {
            appState.showToast("保存失败，请检查相册权限")
        }
    }

    private func saveAllMedia() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            appState.showToast("请在系统设置中允许访问相册")
            return
        }
        var savedCount = 0
        for (index, item) in presentation.items.enumerated() {
            let rawData: Data?
            if let chatContext = presentation.chatContextsByIndex[index] {
                rawData = await Self.fetchChatMediaPayload(item: item, chatContext: chatContext, appState: appState)?.data
            } else {
                rawData = await ImagePipeline.shared.fetchRawData(urlString: item.sourceUrl)
            }
            guard let rawData else { continue }
            let isGif = item.isGif || rawData.starts(with: [0x47, 0x49, 0x46])
            guard let fileURL = await MediaActionsContextMenu.prepareCompatiblePhotoFile(from: rawData, isGif: isGif) else {
                continue
            }
            let ok = await MediaActionsContextMenu.performPhotoLibrarySave(photoFileURL: fileURL, pairedVideoURL: nil)
            if ok {
                savedCount += 1
            } else if let img = UIImage(data: rawData) {
                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                savedCount += 1
            }
        }
        appState.showToast(savedCount > 0 ? "已保存 \(savedCount) 张图片到相册" : "图片保存失败")
    }

    fileprivate static func fetchChatMediaPayload(
        item: FeedMedia,
        chatContext: ChatMediaContext,
        appState: AppState,
        didRetryCaptcha: Bool = false
    ) async -> (data: Data, effectiveURL: String)? {
        let rawCurrentURL = (!item.sourceUrl.isEmpty ? item.sourceUrl : chatContext.rawRequestURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let currentURL = coolapkNormalizedMediaURL(rawCurrentURL, preserveHTTP: true)
        let isLocalMessage = chatContext.messageID?.hasPrefix("local-") == true

        if (isLocalMessage || currentURL.isEmpty), let localData = chatContext.localImageData, !localData.isEmpty {
            return (localData, currentURL)
        }

        let isShowImageEndpoint = currentURL.lowercased().contains("/v6/message/showimage")
        if !currentURL.isEmpty, !isShowImageEndpoint {
            if let cachedData = await ImagePipeline.shared.fetchRawData(urlString: currentURL, preserveHTTP: true),
               !cachedData.isEmpty {
                return (cachedData, currentURL)
            }
            if let url = URL(string: currentURL) {
                do {
                    if let protectedData = try await CoolapkClient.shared.fetchProtectedImageData(from: url),
                       !protectedData.isEmpty {
                        await ImagePipeline.shared.cacheDownloadedImageData(
                            protectedData,
                            for: currentURL,
                            maxPixelSize: nil,
                            preserveHTTP: true
                        )
                        return (protectedData, currentURL)
                    }
                } catch {
                    if case APIError.captchaRequired = error, !didRetryCaptcha {
                        let verified = await appState.handleAPIError(error)
                        if verified {
                            return await fetchChatMediaPayload(
                                item: item,
                                chatContext: chatContext,
                                appState: appState,
                                didRetryCaptcha: true
                            )
                        }
                    }
                }
            }
        }

        if let msgID = chatContext.messageID, !msgID.isEmpty, !isLocalMessage {
            do {
                if let resolved = try await CoolapkClient.shared.resolveMessageImage(
                    id: msgID,
                    requestURLString: isShowImageEndpoint ? currentURL : nil,
                    preferredTypes: ["n", "s"]
                ) {
                    switch resolved {
                    case let .directData(data, sourceURL):
                        await ImagePipeline.shared.cacheDownloadedImageData(
                            data,
                            for: sourceURL.absoluteString,
                            maxPixelSize: nil,
                            preserveHTTP: true
                        )
                        return (data, sourceURL.absoluteString)
                    case let .remoteURL(resolvedURL):
                        let resolvedStr = resolvedURL.absoluteString
                        if let cached = await ImagePipeline.shared.fetchRawData(urlString: resolvedStr, preserveHTTP: true),
                           !cached.isEmpty {
                            return (cached, resolvedStr)
                        }
                        if let data = try await CoolapkClient.shared.fetchProtectedImageData(from: resolvedURL),
                           !data.isEmpty {
                            await ImagePipeline.shared.cacheDownloadedImageData(
                                data,
                                for: resolvedStr,
                                maxPixelSize: nil,
                                preserveHTTP: true
                            )
                            return (data, resolvedStr)
                        }
                    }
                }
            } catch {
                if case APIError.captchaRequired = error, !didRetryCaptcha {
                    let verified = await appState.handleAPIError(error)
                    if verified {
                        return await fetchChatMediaPayload(
                            item: item,
                            chatContext: chatContext,
                            appState: appState,
                            didRetryCaptcha: true
                        )
                    }
                }
            }
        }

        if let localData = chatContext.localImageData, !localData.isEmpty {
            return (localData, currentURL)
        }
        return nil
    }
}

private struct MediaPageItemView: View {
    let item: FeedMedia
    let chatContext: ChatMediaContext?
    let pageIndex: Int
    @Binding var activeIndex: Int
    let containerSize: CGSize
    let disableHDR: Bool
    let autoPlayLivePhoto: Bool
    let isLoopingLivePhoto: Bool
    let replayTrigger: Int
    let onToggleControls: () -> Void
    let onContrastDetected: (MediaContrastState) -> Void
    let onMediaCapabilitiesDetected: (Bool, Bool) -> Void
    let onLivePlayingChanged: (Bool) -> Void
    let onResolvedURL: (String) -> Void

    @Environment(AppState.self) private var appState
    @State private var loadedResult: LoadedImageResult?
    @State private var liveVideoURL: URL?
    @State private var showLiveVideo = false
    @State private var videoReadyForDisplay = false
    @State private var livePlayTrigger = 0
    @State private var delayedPlayTask: Task<Void, Never>?
    @State private var gifData: Data?
    @State private var didFail = false

    init(
        item: FeedMedia,
        chatContext: ChatMediaContext?,
        pageIndex: Int,
        activeIndex: Binding<Int>,
        containerSize: CGSize,
        disableHDR: Bool,
        autoPlayLivePhoto: Bool,
        isLoopingLivePhoto: Bool,
        replayTrigger: Int,
        onToggleControls: @escaping () -> Void,
        onContrastDetected: @escaping (MediaContrastState) -> Void,
        onMediaCapabilitiesDetected: @escaping (Bool, Bool) -> Void,
        onLivePlayingChanged: @escaping (Bool) -> Void,
        onResolvedURL: @escaping (String) -> Void
    ) {
        self.item = item
        self.chatContext = chatContext
        self.pageIndex = pageIndex
        self._activeIndex = activeIndex
        self.containerSize = containerSize
        self.disableHDR = disableHDR
        self.autoPlayLivePhoto = autoPlayLivePhoto
        self.isLoopingLivePhoto = isLoopingLivePhoto
        self.replayTrigger = replayTrigger
        self.onToggleControls = onToggleControls
        self.onContrastDetected = onContrastDetected
        self.onMediaCapabilitiesDetected = onMediaCapabilitiesDetected
        self.onLivePlayingChanged = onLivePlayingChanged
        self.onResolvedURL = onResolvedURL
        let initialCached = chatContext == nil
            ? MediaContextMenuPreview.lookupCachedResult(for: item, disableHDR: disableHDR)
            : nil
        self._loadedResult = State(initialValue: initialCached)
    }

    private var isCurrentPage: Bool {
        activeIndex == pageIndex
    }

    var body: some View {
        ZStack {
            if let gifData, (item.isGif || gifData.starts(with: [0x47, 0x49, 0x46])) {
                ZoomableImageScrollView(
                    image: loadedResult?.image,
                    animatedGIFData: gifData,
                    preferHDR: false,
                    onSingleTap: onToggleControls
                )
                .ignoresSafeArea(.all)
            } else if let loadedResult {
                let isHDR = !disableHDR && (loadedResult.hasHDRGainMap || item.isHdr)
                ZoomableImageScrollView(
                    image: loadedResult.image,
                    preferHDR: isHDR,
                    liveVideoURL: liveVideoURL,
                    showLiveVideo: showLiveVideo,
                    livePlayTrigger: livePlayTrigger,
                    isLoopingLivePhoto: isLoopingLivePhoto,
                    onSingleTap: onToggleControls,
                    onLiveReadyToDisplay: {
                        videoReadyForDisplay = true
                    },
                    onLivePlaybackEnded: {
                        videoReadyForDisplay = false
                        showLiveVideo = false
                        onLivePlayingChanged(false)
                    }
                )
                .ignoresSafeArea(.all)
            } else if didFail {
                VStack(spacing: 12) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("图片加载失败")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleControls)
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onToggleControls)
            }
        }
        .ignoresSafeArea(.all)
        .onChange(of: activeIndex) { _, newActive in
            if newActive != pageIndex {
                delayedPlayTask?.cancel()
                showLiveVideo = false
                videoReadyForDisplay = false
                onLivePlayingChanged(false)
            } else if liveVideoURL != nil && (autoPlayLivePhoto || isLoopingLivePhoto) && !showLiveVideo {
                let hasHDR = !disableHDR && ((loadedResult?.hasHDRGainMap ?? false) || item.isHdr)
                scheduleLivePlayback(delaySeconds: isLoopingLivePhoto ? 0 : (hasHDR ? 1.0 : 0.35))
            }
        }
        .onChange(of: liveVideoURL) { _, newURL in
            if newURL != nil, isCurrentPage, (autoPlayLivePhoto || isLoopingLivePhoto), !showLiveVideo {
                let hasHDR = !disableHDR && ((loadedResult?.hasHDRGainMap ?? false) || item.isHdr)
                scheduleLivePlayback(delaySeconds: isLoopingLivePhoto ? 0 : (hasHDR ? 1.0 : 0.35))
            }
        }
        .onChange(of: replayTrigger) { oldVal, newVal in
            if newVal > oldVal, isCurrentPage, liveVideoURL != nil {
                scheduleLivePlayback(delaySeconds: 0)
            }
        }
        .onChange(of: isLoopingLivePhoto) { _, looping in
            if looping, isCurrentPage, liveVideoURL != nil, !showLiveVideo {
                scheduleLivePlayback(delaySeconds: 0)
            }
        }
        .onDisappear {
            delayedPlayTask?.cancel()
        }
        .task(id: "\(item.id)|\(disableHDR)") {
            delayedPlayTask?.cancel()
            showLiveVideo = false
            videoReadyForDisplay = false
            liveVideoURL = nil
            onLivePlayingChanged(false)
            didFail = false
            if let chatContext {
                if let payload = await MediaViewerView.fetchChatMediaPayload(item: item, chatContext: chatContext, appState: appState) {
                    if !payload.effectiveURL.isEmpty {
                        onResolvedURL(payload.effectiveURL)
                    }
                    let isGIF = item.isGif || payload.data.starts(with: [0x47, 0x49, 0x46])
                    if isGIF {
                        gifData = payload.data
                    }
                    var decoded: LoadedImageResult? = nil
                    if !payload.effectiveURL.isEmpty {
                        await ImagePipeline.shared.cacheDownloadedImageData(
                            payload.data,
                            for: payload.effectiveURL,
                            maxPixelSize: nil,
                            preserveHTTP: true
                        )
                        decoded = await ImagePipeline.shared.loadImage(
                            urlString: payload.effectiveURL,
                            maxPixelSize: nil,
                            preferHDR: !disableHDR,
                            preserveHTTP: true
                        )
                    }
                    if decoded == nil, let image = UIImage(data: payload.data) {
                        decoded = LoadedImageResult(
                            image: image,
                            hasHDRGainMap: image.isHighDynamicRange,
                            pixelSize: image.size
                        )
                    }
                    loadedResult = decoded
                    if let decoded {
                        let detectedHDR = decoded.hasHDRGainMap || item.isHdr
                        onMediaCapabilitiesDetected(detectedHDR, false)
                        if let cgImage = decoded.image.cgImage {
                            let imageSize = decoded.image.size
                            let size = containerSize
                            let detected = await Task.detached(priority: .utility) {
                                Self.detectContrast(cgImage: cgImage, imageSize: imageSize, containerSize: size)
                            }.value
                            onContrastDetected(detected)
                        }
                    } else if !isGIF {
                        didFail = true
                    }
                } else {
                    didFail = true
                }
                return
            }

            if loadedResult == nil,
               let cachedPreview = MediaContextMenuPreview.lookupCachedResult(for: item, disableHDR: disableHDR) {
                loadedResult = cachedPreview
            }

            if item.isGif {
                gifData = await ImagePipeline.shared.fetchRawData(urlString: item.sourceUrl)
            }
            let result = await ImagePipeline.shared.loadImage(
                urlString: item.sourceUrl,
                maxPixelSize: nil,
                preferHDR: !disableHDR
            )
            if let result {
                loadedResult = result
                let detectedHDR = result.hasHDRGainMap || item.isHdr
                let hasLiveHint = item.isLivePhoto || ImagePipeline.cachedLiveFlagSync(urlString: item.sourceUrl)
                onMediaCapabilitiesDetected(detectedHDR, hasLiveHint)

                if let cgImage = result.image.cgImage {
                    let imageSize = result.image.size
                    let size = containerSize
                    let detected = await Task.detached(priority: .utility) {
                        Self.detectContrast(cgImage: cgImage, imageSize: imageSize, containerSize: size)
                    }.value
                    onContrastDetected(detected)
                }
                if !item.isGif {
                    await loadLiveVideoIfAvailable(hasHDR: detectedHDR)
                }
            } else if loadedResult == nil {
                didFail = true
            }
        }
    }

    nonisolated private static func detectContrast(
        cgImage: CGImage,
        imageSize: CGSize,
        containerSize: CGSize
    ) -> MediaContrastState {
        guard containerSize.width > 0, containerSize.height > 0,
              imageSize.width > 0, imageSize.height > 0 else {
            return MediaContrastState()
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let drawnW = imageSize.width * scale
        let drawnH = imageSize.height * scale
        let drawnRect = CGRect(
            x: (containerSize.width - drawnW) * 0.5,
            y: (containerSize.height - drawnH) * 0.5,
            width: drawnW,
            height: drawnH
        )

        let topBarRect = CGRect(x: 16, y: 12, width: containerSize.width - 32, height: 84)
        let bottomBarRect = CGRect(
            x: max(16, containerSize.width * 0.12),
            y: containerSize.height - 96,
            width: containerSize.width * 0.76,
            height: 68
        )

        let topLight = averageLuminance(
            cgImage: cgImage,
            screenZone: topBarRect,
            drawnRect: drawnRect
        ) > 0.62
        let bottomLight = averageLuminance(
            cgImage: cgImage,
            screenZone: bottomBarRect,
            drawnRect: drawnRect
        ) > 0.62

        return MediaContrastState(topIsLight: topLight, bottomIsLight: bottomLight)
    }

    nonisolated private static func averageLuminance(
        cgImage: CGImage,
        screenZone: CGRect,
        drawnRect: CGRect
    ) -> Double {
        let overlap = screenZone.intersection(drawnRect)
        guard !overlap.isNull,
              overlap.width > 4,
              overlap.height > 4,
              (overlap.width * overlap.height) >= (screenZone.width * screenZone.height * 0.25) else {
            return 0.0
        }

        let normX = max(0, min(1, (overlap.minX - drawnRect.minX) / drawnRect.width))
        let normY = max(0, min(1, (overlap.minY - drawnRect.minY) / drawnRect.height))
        let normW = max(0.01, min(1 - normX, overlap.width / drawnRect.width))
        let normH = max(0.01, min(1 - normY, overlap.height / drawnRect.height))

        let pixelW = CGFloat(cgImage.width)
        let pixelH = CGFloat(cgImage.height)
        let cropRect = CGRect(
            x: normX * pixelW,
            y: normY * pixelH,
            width: normW * pixelW,
            height: normH * pixelH
        ).integral

        guard cropRect.width >= 1, cropRect.height >= 1,
              let cropped = cgImage.cropping(to: cropRect) else {
            return 0.0
        }

        let sampleSize = 8
        var rgba = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0.0
        }
        ctx.interpolationQuality = .low
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var sum: Double = 0
        let count = Double(sampleSize * sampleSize)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Double(rgba[i]) / 255.0
            let g = Double(rgba[i + 1]) / 255.0
            let b = Double(rgba[i + 2]) / 255.0
            sum += 0.299 * r + 0.587 * g + 0.114 * b
        }
        return sum / count
    }

    private func loadLiveVideoIfAvailable(hasHDR: Bool) async {
        guard let vidFile = await ImagePipeline.shared.resolveLiveVideoFile(for: item),
              !Task.isCancelled else {
            return
        }
        liveVideoURL = vidFile
        onMediaCapabilitiesDetected(hasHDR, true)

        if activeIndex == pageIndex && (autoPlayLivePhoto || isLoopingLivePhoto) && !showLiveVideo {
            let activeHDR = hasHDR && !disableHDR
            scheduleLivePlayback(delaySeconds: isLoopingLivePhoto ? 0 : (activeHDR ? 1.0 : 0.35))
        }
    }

    private func scheduleLivePlayback(delaySeconds: Double) {
        delayedPlayTask?.cancel()
        delayedPlayTask = Task { @MainActor in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled, activeIndex == pageIndex, liveVideoURL != nil else { return }
            videoReadyForDisplay = false
            showLiveVideo = true
            livePlayTrigger += 1
            onLivePlayingChanged(true)
        }
    }
}
