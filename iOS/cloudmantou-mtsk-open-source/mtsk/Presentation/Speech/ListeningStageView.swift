//
//  ListeningStageView.swift
//  mtsk
//
//  听书舞台：封面 / 文稿两种视图共用一张封面（matched geometry 形变），当前句逐字扫光，
//  背景取封面主色缓慢流动。系统朗读与 AI 听书共用一套界面，只在音色胶囊上区分。
//

import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
import CoreImage
#endif

/// 听书播放器显示模式（存储值沿用旧键 `com.mtsk.audiobook.display_mode`）。
enum AudiobookDisplayMode: String, CaseIterable, Codable {
    case cover
    case lyrics
}

// MARK: - 句内跟读着色

private struct ListeningKaraokeText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var session: ReadAloudSessionStore
    let cue: SpeechCue
    let pendingOpacity: Double
    private let estimator: SpeechCueProgressEstimator
    @State private var systemTransition: SpeechCueHighlightTransition?

    private struct SystemSample: Equatable {
        let position: Double
        let isPlaying: Bool
        let reduceMotion: Bool
    }

    init(session: ReadAloudSessionStore, cue: SpeechCue, pendingOpacity: Double) {
        self.session = session
        self.cue = cue
        self.pendingOpacity = pendingOpacity
        estimator = SpeechCueProgressEstimator(text: cue.text)
    }

    private var systemSample: SystemSample? {
        guard session.currentSpeechProfile.kind == .system,
              session.phase == .playing || session.phase == .paused else { return nil }
        // The Reader's range falls back to the whole cue before the first system callback.
        let position = estimator.position(in: cue.sourceUTF16Range, spokenRange: session.systemSpeechRangeInUtterance)
        return SystemSample(position: position, isPlaying: session.phase == .playing, reduceMotion: reduceMotion)
    }

    var body: some View {
        let sample = systemSample
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: session.phase != .playing)) { context in
            Text(highlightedText(at: position(at: context.date, systemSample: sample)))
        }
        .onAppear { updateTransition(sample) }
        .onChangeCompat(of: sample) { updateTransition($0) }
    }

    private func position(at date: Date, systemSample: SystemSample?) -> Double {
        if session.phase == .ended { return Double(estimator.characterCount) }
        if let sample = systemSample {
            guard let transition = systemTransition, transition.target <= sample.position, !sample.reduceMotion else {
                return sample.position
            }
            return transition.position(at: date.timeIntervalSinceReferenceDate)
        }
        guard let time = session.cueHighlightPlaybackTime else { return 0 }
        return estimator.position(atPlaybackTime: time, start: cue.startTime, end: cue.endTime)
    }

    private func updateTransition(_ sample: SystemSample?) {
        guard let sample else { systemTransition = nil; return }
        var transition = systemTransition ?? SpeechCueHighlightTransition(position: sample.position)
        transition.update(to: sample.position, playing: sample.isPlaying, reduceMotion: sample.reduceMotion,
                          at: Date().timeIntervalSinceReferenceDate)
        systemTransition = transition
    }

    private func highlightedText(at position: Double) -> AttributedString {
        let band = SpeechCueHighlightBand(position: position, count: estimator.characterCount)
        let color = AudiobookTheme.primaryText
        var text = AttributedString(cue.text)
        text.foregroundColor = color.opacity(pendingOpacity)
        if band.completedCount > 0 {
            setColor(color, for: 0..<band.completedCount, in: &text)
        }
        for index in band.fading {
            let opacity = pendingOpacity + (1 - pendingOpacity) * band.intensity(at: index)
            setColor(color.opacity(opacity), for: index..<(index + 1), in: &text)
        }
        return text
    }

    private func setColor(_ color: Color, for characters: Range<Int>, in text: inout AttributedString) {
        let range = estimator.textRange(for: characters)
        guard let start = AttributedString.Index(range.lowerBound, within: text),
              let end = AttributedString.Index(range.upperBound, within: text) else { return }
        text[start..<end].foregroundColor = color
    }
}

// MARK: - 封面

struct ListeningCoverArt: View {
    @ObservedObject var session: ReadAloudSessionStore
    let side: CGFloat
    var cornerRadius: CGFloat = 18

    var body: some View {
        content
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
            )
    }

    @ViewBuilder
    private var content: some View {
        if let image = session.coverImage {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else if (!session.coverURL.isEmpty && !AudiobookCoverView.isPlaceholderCoverURL(session.coverURL))
            || session.coverLocalPath?.isEmpty == false {
            // 本地书只有本地路径、没有远程地址时也要走解码组件，否则只能等 artwork 到位才有图。
            DecodedCoverImageView(
                sourceID: session.coverSourceID ?? "",
                coverURL: session.coverURL,
                localPath: session.coverLocalPath,
                width: side,
                height: side,
                cornerRadius: cornerRadius
            ) {
                generative
            }
        } else {
            generative
        }
    }

    private var generative: some View {
        GenerativeCoverView(title: session.bookTitle.isEmpty ? "有声小说" : session.bookTitle, author: session.author)
    }
}

/// 封面主色：CIAreaAverage 取平均色，再提高饱和、压暗亮度，作为氛围光。
enum ListeningCoverTint {
    private static var cache: [ObjectIdentifier: UIColor] = [:]
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    @MainActor
    static func color(for image: UIImage?) -> Color {
        guard let image, let cgImage = image.cgImage else { return AudiobookTheme.accent }
        let key = ObjectIdentifier(image)
        if let cached = cache[key] { return Color(cached) }
        let input = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input,
            kCIInputExtentKey: CIVector(cgRect: input.extent)
        ]), let output = filter.outputImage else { return AudiobookTheme.accent }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let tint = UIColor(hue: hue, saturation: min(saturation * 1.35 + 0.12, 0.85), brightness: min(max(brightness, 0.45), 0.78), alpha: 1)
        if cache.count > 32 { cache.removeAll() }
        cache[key] = tint
        return Color(tint)
    }
}

// MARK: - 氛围背景

/// 两团封面色光斑在底色上缓慢漂移；暂停或「减弱动态效果」时静止。
struct ListeningAmbientBackground: View {
    let tint: Color
    let isAnimating: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !isAnimating)) { context in
            let t = isAnimating ? context.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    AudiobookTheme.background
                    blob(diameter: size.width * 1.25)
                        .offset(x: -size.width * 0.28 + CGFloat(sin(t / 9)) * 30,
                                y: -size.height * 0.30 + CGFloat(cos(t / 11)) * 40)
                    blob(diameter: size.width * 1.05)
                        .offset(x: size.width * 0.32 + CGFloat(cos(t / 13)) * 34,
                                y: size.height * 0.18 + CGFloat(sin(t / 7)) * 28)
                        .opacity(0.7)
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func blob(diameter: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(
                colors: [tint.opacity(colorScheme == .dark ? 0.42 : 0.24), tint.opacity(0)],
                center: .center, startRadius: 0, endRadius: diameter / 2))
            .frame(width: diameter, height: diameter)
            .blur(radius: 24)
    }
}

// MARK: - 顶栏

struct ListeningHeader: View {
    @Binding var mode: AudiobookDisplayMode
    let onClose: () -> Void
    let menu: AnyView
    @Namespace private var pill

    var body: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AudiobookTheme.controlForeground)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("收起播放页")

            Spacer()

            HStack(spacing: 0) {
                segment("封面", .cover)
                segment("文稿", .lyrics)
            }
            .padding(3)
            .background(Capsule().fill(AudiobookTheme.controlPillBackground))

            Spacer()

            menu.frame(width: 44, height: 44)
        }
    }

    private func segment(_ title: String, _ value: AudiobookDisplayMode) -> some View {
        let selected = mode == value
        return Button {
            guard !selected else { return }
            AppHaptics.selection()
            withAnimation(AppMotion.spring) { mode = value }
        } label: {
            Text(title)
                .appChromeFont(size: 13, weight: selected ? .semibold : .medium)
                .foregroundStyle(selected ? AudiobookTheme.primaryText : AudiobookTheme.secondaryText)
                .frame(width: 58, height: 28)
                .background {
                    if selected {
                        Capsule()
                            .fill(AudiobookTheme.background.opacity(0.92))
                            .shadow(color: .black.opacity(0.10), radius: 4, y: 1)
                            .matchedGeometryEffect(id: "selection", in: pill)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// 音色胶囊：AI 听书带渐变星芒，系统朗读是声波。点开即音色与服务商设置。
struct ListeningVoiceChip: View {
    @ObservedObject var session: ReadAloudSessionStore
    let action: () -> Void

    private var isAI: Bool { session.currentSpeechProfile.kind != .system }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isAI ? "sparkles" : "waveform")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isAI
                        ? AnyShapeStyleCompat.gradient(AudiobookTheme.accent)
                        : AnyShapeStyleCompat.plain(AudiobookTheme.secondaryText))
                Text(label)
                    .appChromeFont(size: 12, weight: .medium)
                    .foregroundStyle(AudiobookTheme.secondaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AudiobookTheme.tertiaryText)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(AudiobookTheme.controlPillBackground.opacity(0.8)))
            .contentShape(Capsule())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel("音色：\(label)")
        .accessibilityHint("切换单人或多人朗读、更换音色")
    }

    private var label: String {
        let voice = session.currentSpeechProfile.voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = session.currentSpeechProfile.kind.displayName
        if isAI { return voice.isEmpty ? "AI 听书 · \(provider)" : "AI 听书 · \(voice)" }
        return Self.systemVoiceName(voice).map { "系统朗读 · \($0)" } ?? "系统朗读"
    }

    /// 系统音色可能存的是标识符，也可能只是语言代码（zh-CN）；都换成用户认得的音色名。
    static func systemVoiceName(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        if let voice = SystemSpeechVoiceCatalog.current?.resolve(raw) { return voice.name }
        return raw
    }
}

/// iOS 15 没有 `AnyShapeStyle` 之外的便捷渐变前景写法，这里集中处理。
enum AnyShapeStyleCompat {
    static func gradient(_ color: Color) -> AnyShapeStyle {
        AnyShapeStyle(LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    static func plain(_ color: Color) -> AnyShapeStyle { AnyShapeStyle(color) }
}

// MARK: - 封面视图

struct ListeningCoverStage: View {
    @ObservedObject var session: ReadAloudSessionStore
    let tint: Color
    let namespace: Namespace.ID
    let onOpenTranscript: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false

    var body: some View {
        GeometryReader { geo in
            let side = max(min(geo.size.width * 0.74, geo.size.height * 0.56, 320), 140)
            VStack(spacing: 0) {
                Spacer(minLength: 8)
                ListeningCoverArt(session: session, side: side, cornerRadius: 22)
                    .matchedGeometryEffect(id: "cover", in: namespace)
                    .scaleEffect(breathe ? 1.015 : 1)
                    .shadow(color: tint.opacity(session.isPlaying ? 0.45 : 0.22), radius: breathe ? 34 : 24, y: 16)
                    .onTapGesture(perform: onOpenTranscript)
                    .accessibilityLabel("封面，轻点查看文稿")
                    .accessibilityAddTraits(.isButton)
                Spacer(minLength: 20)
                VStack(spacing: 6) {
                    Text(session.currentChapterTitle.isEmpty ? "正文" : session.currentChapterTitle)
                        .appChromeFont(size: 20, weight: .bold)
                        .foregroundStyle(AudiobookTheme.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("正在朗读：" + session.currentRoleName)
                        .font(.caption)
                        .foregroundStyle(AudiobookTheme.secondaryText)
                        .accessibilityIdentifier("speech.currentRole")
                    Text(bylineText)
                        .appChromeFont(size: 13)
                        .foregroundStyle(AudiobookTheme.secondaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, AppSpacing.extraLarge)
                currentLine
                    .padding(.horizontal, AppSpacing.extraLarge)
                    .padding(.top, 14)
                    .frame(minHeight: 52, alignment: .top)
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { updateBreathing(session.isPlaying) }
        .onChangeCompat(of: session.isPlaying) { updateBreathing($0) }
    }

    private var bylineText: String {
        [session.bookTitle, session.author]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    @ViewBuilder
    private var currentLine: some View {
        if let cue = session.currentCue {
            ListeningKaraokeText(session: session, cue: cue, pendingOpacity: 0.35)
                .font(.system(size: 16, weight: .medium))
                .lineSpacing(5)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .id(cue.id)
                .transition(.opacity)
                .animation(AppMotion.content, value: cue.id)
        }
    }

    private func updateBreathing(_ playing: Bool) {
        guard !reduceMotion else { breathe = false; return }
        if playing {
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { breathe = true }
        } else {
            withAnimation(AppMotion.content) { breathe = false }
        }
    }
}

// MARK: - 文稿视图

struct ListeningTranscriptView: View {
    @ObservedObject var session: ReadAloudSessionStore
    let namespace: Namespace.ID
    let onOpenCover: () -> Void

    @State private var isBrowsing = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var roleEditError: String?
    @Namespace private var highlight

    var body: some View {
        VStack(spacing: 0) {
            compactHeader
                .padding(.horizontal, AppSpacing.large)
                .padding(.bottom, 6)
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        transcript(height: geo.size.height, proxy: proxy)
                        if isBrowsing, session.currentCue != nil {
                            backToCurrentButton(proxy: proxy)
                                .padding(.bottom, 10)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
            }
        }
        .onDisappear { resumeTask?.cancel() }
        .alert("无法保存", isPresented: Binding(
            get: { roleEditError != nil },
            set: { if !$0 { roleEditError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(roleEditError ?? "")
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 12) {
            ListeningCoverArt(session: session, side: 52, cornerRadius: 10)
                .matchedGeometryEffect(id: "cover", in: namespace)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                .onTapGesture(perform: onOpenCover)
                .accessibilityLabel("封面，轻点返回封面视图")
                .accessibilityAddTraits(.isButton)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.currentChapterTitle.isEmpty ? "正文" : session.currentChapterTitle)
                    .appChromeFont(size: 16, weight: .semibold)
                    .foregroundStyle(AudiobookTheme.primaryText)
                    .lineLimit(1)
                Text("正在朗读：" + session.currentRoleName)
                    .font(.caption)
                    .foregroundStyle(AudiobookTheme.secondaryText)
                    .accessibilityIdentifier("speech.currentRole")
                Text(session.bookTitle)
                    .appChromeFont(size: 12)
                    .foregroundStyle(AudiobookTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func transcript(height: CGFloat, proxy: ScrollViewProxy) -> some View {
        let cues = session.segments.flatMap(\.cues)
        let currentID = session.currentCue?.id
        let activeIndex = currentID.flatMap { id in cues.firstIndex(where: { $0.id == id }) }
        let roleContext = session.transcriptRoleContext
        return ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: max(height * 0.32, 80))
                ListeningStatusBanner(session: session)
                    .padding(.horizontal, AppSpacing.large)
                ForEach(Array(cues.enumerated()), id: \.element.id) { index, cue in
                    row(cue, distance: activeIndex.map { abs(index - $0) } ?? .max, isCurrent: cue.id == currentID)
                        .id(cue.id)
                        .onTapGesture {
                            AppHaptics.light()
                            let wasCurrent = session.currentCue?.id == cue.id
                            session.seekToCue(cue)
                            if wasCurrent {
                                follow(proxy: proxy, to: cue.id)
                            } else {
                                endBrowsing()
                            }
                        }
                        .contextMenu {
                            if let roleContext { roleMenu(for: cue, in: roleContext) }
                        }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("speech.transcript.cue.\(cue.sourceUTF16Range.location)")
                        .accessibilityHint(roleContext == nil
                            ? Text("从这一句开始朗读")
                            : Text("轻点从这一句开始朗读，长按修改说话人"))
                }
                if cues.isEmpty, !session.phase.isFailed, session.phase != .preparing {
                    Text("本章暂无可朗读的正文")
                        .appChromeFont(size: 15)
                        .foregroundStyle(AudiobookTheme.tertiaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
                Color.clear.frame(height: max(height * 0.45, 120))
            }
            // Animate the outgoing and incoming cue together so they share the highlight transition.
            .animation(AppMotion.spring, value: currentID)
        }
        .accessibilityIdentifier("speech.transcript")
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.10),
            .init(color: .black, location: 0.82),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom))
        .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in startBrowsing(proxy: proxy) })
        .onAppear {
            if let currentID { DispatchQueue.main.async { proxy.scrollTo(currentID, anchor: Self.anchor) } }
        }
        .onChangeCompat(of: currentID) { id in
            guard !isBrowsing, let id else { return }
            follow(proxy: proxy, to: id)
        }
        .onChangeCompat(of: session.currentChapterIndex) { _ in
            isBrowsing = false
            resumeTask?.cancel()
        }
    }

    @ViewBuilder
    private func roleMenu(for cue: SpeechCue, in context: ReadAloudSessionStore.TranscriptRoleContext) -> some View {
        if !context.roles.isEmpty {
            Menu {
                ForEach(context.roles) { role in
                    Button(role.name) { assignRole(role.id, to: cue, in: context) }
                }
            } label: {
                Label("改这句的说话人", systemImage: "person.crop.circle")
            }
        }
        Button {
            assignRole(nil, to: cue, in: context)
        } label: {
            Label("设为旁白", systemImage: "text.quote")
        }
    }

    private func assignRole(_ roleID: UUID?, to cue: SpeechCue, in context: ReadAloudSessionStore.TranscriptRoleContext) {
        do {
            try session.assignTranscriptRole(roleID, to: cue, in: context)
            AppHaptics.success()
        } catch {
            roleEditError = error.localizedDescription
        }
    }

    private static let anchor = UnitPoint(x: 0.5, y: 0.38)

    @ViewBuilder
    private func row(_ cue: SpeechCue, distance: Int, isCurrent: Bool) -> some View {
        let text = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if isCurrent {
                ListeningKaraokeText(session: session, cue: cue, pendingOpacity: 0.38)
                    .id(cue.id)
            } else {
                Text(text).foregroundColor(AudiobookTheme.primaryText.opacity(Self.opacity(forDistance: distance)))
            }
        }
        .font(.system(size: 21, weight: isCurrent ? .semibold : .regular))
        .lineSpacing(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(isCurrent ? 1 : 0.86, anchor: .leading)
        .padding(.vertical, isCurrent ? 12 : 6)
        .padding(.horizontal, 14)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AudiobookTheme.accent.opacity(0.09))
                    .matchedGeometryEffect(id: "current", in: highlight)
            }
        }
        .padding(.horizontal, AppSpacing.compact)
        .contentShape(Rectangle())
    }

    static func opacity(forDistance distance: Int) -> Double {
        switch distance {
        case 1: return 0.62
        case 2: return 0.46
        default: return 0.32
        }
    }

    private func startBrowsing(proxy: ScrollViewProxy) {
        if !isBrowsing { withAnimation(AppMotion.standard) { isBrowsing = true } }
        resumeTask?.cancel()
        resumeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let id = session.currentCue?.id else { return }
            follow(proxy: proxy, to: id)
        }
    }

    private func endBrowsing() {
        resumeTask?.cancel()
        resumeTask = nil
        if isBrowsing { withAnimation(AppMotion.standard) { isBrowsing = false } }
    }

    private func follow(proxy: ScrollViewProxy, to id: String) {
        endBrowsing()
        withAnimation(AppMotion.hero) { proxy.scrollTo(id, anchor: Self.anchor) }
    }

    private func backToCurrentButton(proxy: ScrollViewProxy) -> some View {
        Button {
            AppHaptics.light()
            if let id = session.currentCue?.id { follow(proxy: proxy, to: id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .semibold))
                Text("回到朗读位置")
                    .appChromeFont(size: 13, weight: .semibold)
            }
            .foregroundStyle(AudiobookTheme.accentButtonForeground)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule().fill(AudiobookTheme.accent))
            .shadow(color: AudiobookTheme.accent.opacity(0.35), radius: 10, y: 4)
        }
        .buttonStyle(AppPressableButtonStyle())
    }
}

/// 失败 / 准备中 / 切章中的提示。失败时给重试；合成/配额/权益受限时提供「用系统语音」与升级引导。
struct ListeningStatusBanner: View {
    @ObservedObject var session: ReadAloudSessionStore
    @State private var paywallFeature: PremiumFeature?

    var body: some View {
        Group {
            switch session.phase {
            case .failed(let message):
                VStack(spacing: 10) {
                    Text(message.isEmpty ? "朗读失败" : message)
                        .appChromeFont(size: 14)
                        .foregroundStyle(AudiobookTheme.secondaryText)
                        .multilineTextAlignment(.center)
                    HStack(spacing: AppSpacing.compact) {
                        switch session.failureCategory {
                        case .quotaExhausted:
                            capsule("用系统语音继续", filled: true) { session.switchToSystemVoiceAndContinue() }
                            if PremiumGate.current?.isEnforced == true {
                                capsule("了解 Pro", filled: false) { paywallFeature = .officialUnlimitedListening }
                            }
                        case .premiumRequired:
                            if PremiumGate.current?.isEnforced == true {
                                capsule("了解 Pro", filled: true) { paywallFeature = .customThirdPartyTTS }
                            }
                            capsule("用系统语音继续", filled: false) { session.switchToSystemVoiceAndContinue() }
                        case .synthesis:
                            capsule("重试", filled: true) { session.retryLastFailure() }
                            capsule("用系统语音", filled: false) { session.retryFailedCueWithSystemVoice() }
                        case .chapterLoad:
                            capsule("重试", filled: true) { session.retryLastFailure() }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppSpacing.compact)
            case .preparing:
                progress("正在准备朗读…")
            case .transitioningChapter:
                progress("正在加载下一章…")
            case .ended:
                VStack(spacing: 10) {
                    Text("全书已播完")
                        .appChromeFont(size: 14)
                        .foregroundStyle(AudiobookTheme.secondaryText)
                        .multilineTextAlignment(.center)
                    capsule("重播本章", filled: false) { session.replayCurrentChapter() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppSpacing.compact)
            default:
                EmptyView()
            }
        }
        .premiumPaywallSheet(feature: $paywallFeature) { _ in
            session.retryLastFailure()
        }
    }

    private func progress(_ title: String) -> some View {
        HStack(spacing: AppSpacing.small) {
            ProgressView().progressViewStyle(CircularProgressViewStyle(tint: AudiobookTheme.accent)).scaleEffect(0.8)
            Text(title).appChromeFont(size: 14).foregroundStyle(AudiobookTheme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.compact)
    }

    private func capsule(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.selection()
            action()
        } label: {
            Text(title)
                .appChromeFont(size: 14, weight: filled ? .semibold : .medium)
                .foregroundStyle(filled ? AudiobookTheme.accentButtonForeground : AudiobookTheme.primaryText)
                .padding(.horizontal, 18)
                .padding(.vertical, AppSpacing.small)
                .background(Capsule().fill(filled ? AudiobookTheme.accent : AudiobookTheme.controlPillBackground))
        }
        .buttonStyle(.plain)
    }
}
