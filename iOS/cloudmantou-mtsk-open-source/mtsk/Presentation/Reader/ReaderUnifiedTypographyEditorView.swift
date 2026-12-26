//
//  ReaderUnifiedTypographyEditorView.swift
//  mtsk
//

import Combine
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct ReaderUnifiedTypographyEditorView: View {
    @ObservedObject var preferences: ReaderPreferencesStore
    @ObservedObject var presetStore: ReaderLayoutPresetStore
    @ObservedObject var appearance: ReaderAppearanceLibrary
    let previewContext: ReaderLivePreviewContext
    var forceStandardScope: Bool
    var bookID: String?
    var allowsDialogueHighlight: Bool
    var showDialogueHighlight: Bool
    var onDidCommit: ((ReaderLayoutPreferences) -> Void)?
    var onDidCancel: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.windowMetrics) private var windowMetrics
    @Environment(\.colorScheme) private var inheritedScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var inputCoordinator = ReaderNumericInputCoordinator()

    @State private var session: ReaderLayoutEditSession
    @State private var lastAppliedBaseline: ReaderLayoutPreferences
    @State private var activeSection: ReaderTypographySection = .body
    @State private var sectionPickerRejectionToken: Int = 0
    @State private var previewMode: ReaderLivePreviewMode = .actualSize
    @State private var activeGuide: ReaderPreviewGuideKind?
    @State private var isFullscreenPreview = false
    @State private var didFinishEditor = false

    @State private var previewHeightRatio: CGFloat = 0.45
    @State private var dragStartRatio: CGFloat?
    @State private var keyboardHeight: CGFloat = 0
    @AppStorage("r_statusBarStatus") private var storedStatusBarMode = 0
    @AppStorage(ReaderStatusBarVisibility.defaultsKey) private var storedStatusBarVisibility = -1
    @State private var hasObservedOwnWindow = false
    @State private var liveReferenceViewportSize: CGSize
    @State private var liveReferenceSafeAreaInsets: UIEdgeInsets

    @State private var missingFontBannerText: String?
    @State private var initialTrialMissingFontName: String?
    @State private var bannerDismissTask: Task<Void, Never>?

    private enum ActiveSheet: Identifiable {
        case presetPicker
        case presetManager
        case savePreset(ReaderLayoutPresetSaveMode)
        case importDocumentPicker
        case importPreview(ReaderLayoutPresetTransferFile)

        var id: String {
            switch self {
            case .presetPicker: return "presetPicker"
            case .presetManager: return "presetManager"
            case .savePreset(let mode): return "savePreset.\(mode.id)"
            case .importDocumentPicker: return "importDocumentPicker"
            case .importPreview(let file): return "importPreview.\(file.name)"
            }
        }
    }

    private struct ExportPayload {
        let document: ReaderLayoutExportDocument
        let filename: String
    }

    private struct PendingPresetSwitch {
        let entry: ReaderLayoutPresetEntry
        let isImportTry: Bool
    }

    @State private var activeSheet: ActiveSheet?
    @State private var pendingSheet: ActiveSheet?
    @State private var pendingSwitchAfterSave: ReaderLayoutPresetEntry?
    @State private var pendingPresetSwitch: PendingPresetSwitch?
    @State private var queuedPresetSwitchAfterDismiss: PendingPresetSwitch?
    @State private var exportPayload: ExportPayload?
    @State private var isExporting = false
    @State private var pendingExportEntry: ReaderLayoutPresetEntry?

    @State private var alertTitle = String(localized: "排版设置")
    @State private var alertMessage: String?
    @State private var pendingAlertMessage: String?
    @State private var isReadingImportFile = false

    private static let minPreviewRatio: CGFloat = 0.30
    private static let maxPreviewRatio: CGFloat = 0.65

    @MainActor
    static func makeInitialSession(
        preferences: ReaderPreferencesStore,
        forceStandardScope: Bool,
        initialTrialPreset: ReaderCustomLayoutPreset? = nil,
        deviceClass: ReaderLayoutPreset.DeviceClass,
        appearance: ReaderAppearanceLibrary = .shared
    ) -> (session: ReaderLayoutEditSession, baseline: ReaderLayoutPreferences, missingFontName: String?) {
        var created = preferences.makeLayoutEditSession(forceStandard: forceStandardScope)
        var baseline = created.initialLayout
        var missingFontName: String?
        if let initialTrialPreset {
            let applied = ReaderLayoutPresetEntry.custom(initialTrialPreset).applied(
                to: created.initialLayout,
                deviceClass: deviceClass,
                appearanceLibrary: appearance
            )
            created.draft = applied.layout
            baseline = applied.layout
            missingFontName = applied.missingFontName
        }
        return (created, baseline, missingFontName)
    }

    @MainActor
    init(
        preferences: ReaderPreferencesStore,
        presetStore: ReaderLayoutPresetStore = .shared,
        appearance: ReaderAppearanceLibrary = .shared,
        previewContext: ReaderLivePreviewContext,
        forceStandardScope: Bool = false,
        bookID: String? = nil,
        allowsDialogueHighlight: Bool = true,
        showDialogueHighlight: Bool = true,
        initialTrialPreset: ReaderCustomLayoutPreset? = nil,
        onDidCommit: ((ReaderLayoutPreferences) -> Void)? = nil,
        onDidCancel: (() -> Void)? = nil
    ) {
        self.preferences = preferences
        self.presetStore = presetStore
        self.appearance = appearance
        self.previewContext = previewContext
        self.forceStandardScope = forceStandardScope
        self.bookID = bookID
        self.allowsDialogueHighlight = allowsDialogueHighlight
        self.showDialogueHighlight = showDialogueHighlight
        self.onDidCommit = onDidCommit
        self.onDidCancel = onDidCancel

        let resolvedViewportSize = ReaderLivePreviewContext.resolvedReferenceSize(previewContext.referenceViewportSize)
        let initialDeviceClass = WindowMetrics(size: resolvedViewportSize).readerDeviceClass
        let initial = Self.makeInitialSession(
            preferences: preferences,
            forceStandardScope: forceStandardScope,
            initialTrialPreset: initialTrialPreset,
            deviceClass: initialDeviceClass,
            appearance: appearance
        )
        _session = State(initialValue: initial.session)
        _lastAppliedBaseline = State(initialValue: initial.baseline)
        _initialTrialMissingFontName = State(initialValue: initial.missingFontName)
        _liveReferenceViewportSize = State(initialValue: resolvedViewportSize)
        _liveReferenceSafeAreaInsets = State(initialValue: previewContext.referenceSafeAreaInsets)
    }

    // MARK: - Derived Style & State

    private var isInk: Bool {
        AppSkinLayout.active.readerSettings.isInk
    }

    private var activeTheme: ReaderThemeOption {
        appearance.readingTheme(for: preferences, systemScheme: nil)
    }

    private var deviceClass: ReaderLayoutPreset.DeviceClass {
        WindowMetrics(size: liveReferenceViewportSize).readerDeviceClass
    }

    private var matchState: ReaderLayoutPresetMatchState {
        presetStore.matchState(for: session.draft, deviceClass: deviceClass)
    }

    private var hasUnsavedTweaksForSwitch: Bool {
        session.draft != lastAppliedBaseline
    }

    private var chromeBackground: Color {
        if isInk {
            return Color(.systemBackground)
        }
        return ReaderSettingsStyle.panelBackground
    }

    private var chromeTextPrimary: Color {
        isInk ? InkReader.text : ReadingChromeStyle.onChrome(0.92)
    }

    private var chromeTextSecondary: Color {
        isInk ? InkReader.secondary : ReadingChromeStyle.onChrome(0.58)
    }

    private var chromeAccent: Color {
        isInk ? InkReader.accent : ReaderSettingsStyle.accent
    }

    private var chromeHairline: Color {
        isInk ? InkReader.hairline : ReadingChromeStyle.onChrome(0.12)
    }

    private var effectiveColorScheme: ColorScheme {
        if AppSkinBehavior.active.readerFollowsThemeColorScheme {
            return activeTheme.isDark ? .dark : .light
        }
        return .dark
    }

    private var fullscreenStatusBar: (hidden: Bool, colorScheme: ColorScheme?) {
        ReaderSystemStatusBarPolicy.resolved(
            storedMode: storedStatusBarMode,
            storedVisibility: storedStatusBarVisibility,
            menuVisible: false,
            backgroundColor: activeTheme.fallbackBackgroundColor,
            inheritedScheme: inheritedScheme
        )
    }

    private var effectivePreviewContext: ReaderLivePreviewContext {
        var context = previewContext
        context.referenceViewportSize = liveReferenceViewportSize
        context.referenceSafeAreaInsets = liveReferenceSafeAreaInsets
        if showDialogueHighlight, let bookID {
            _ = preferences.dialogueHighlightRevision
            context.dialogueHighlight = preferences.effectiveDialogueHighlight(
                for: bookID,
                allowed: allowsDialogueHighlight
            )
        }
        return context
    }

    private var availableBodyHeight: CGFloat {
        let context = effectivePreviewContext
        return ReaderViewportLayout.availableBodyHeight(
            for: session.draft,
            viewportSize: context.referenceViewportSize,
            safeAreaInsets: context.referenceSafeAreaInsets,
            allowsDoubleColumn: context.allowsDoubleColumn,
            isScroll: context.turnPageType == 3
        )
    }

    private var guardedSectionBinding: Binding<ReaderTypographySection> {
        Binding(
            get: { activeSection },
            set: { newSection in
                guard newSection != activeSection else { return }
                guard inputCoordinator.commitActiveField() else {
                    sectionPickerRejectionToken &+= 1
                    return
                }
                activeSection = newSection
            }
        )
    }

    private func updateLiveReferenceViewport(size: CGSize, safeAreaInsets: UIEdgeInsets, fromOwnWindow: Bool = false) {
        if fromOwnWindow {
            hasObservedOwnWindow = true
        }
        let resolvedSize = ReaderLivePreviewContext.resolvedReferenceSize(
            size,
            fallback: previewContext.referenceViewportSize
        )
        if abs(liveReferenceViewportSize.width - resolvedSize.width) > 0.5
            || abs(liveReferenceViewportSize.height - resolvedSize.height) > 0.5 {
            liveReferenceViewportSize = resolvedSize
        }
        let safeChanged = abs(liveReferenceSafeAreaInsets.top - safeAreaInsets.top) > 0.5
            || abs(liveReferenceSafeAreaInsets.left - safeAreaInsets.left) > 0.5
            || abs(liveReferenceSafeAreaInsets.bottom - safeAreaInsets.bottom) > 0.5
            || abs(liveReferenceSafeAreaInsets.right - safeAreaInsets.right) > 0.5
        if safeChanged {
            liveReferenceSafeAreaInsets = safeAreaInsets
        }
    }

    private func syncLiveReferenceViewportFromWindow() {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        if let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first,
           window.bounds.width > 0, window.bounds.height > 0 {
            updateLiveReferenceViewport(size: window.bounds.size, safeAreaInsets: window.safeAreaInsets)
            return
        }
        #endif
        updateLiveReferenceViewport(size: windowMetrics.size, safeAreaInsets: liveReferenceSafeAreaInsets)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            CompatibleNavigationRoot {
                editorMainColumn
                    .background(chromeBackground.ignoresSafeArea())
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { cancelEditor() }
                                .accessibilityIdentifier("reader.typographyEditor.cancel")
                        }
                        ToolbarItem(placement: .principal) {
                            VStack(spacing: 0) {
                                Text("排版设置")
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(session.scopeBadgeText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .accessibilityIdentifier("reader.typographyEditor.scope")
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { handleCommitTap() }
                                .font(.body.weight(.semibold))
                                .accessibilityIdentifier("reader.typographyEditor.done")
                        }
                    }
            }
            .tint(chromeAccent)

            if isFullscreenPreview {
                ReaderFullscreenPreviewOverlay(
                    context: effectivePreviewContext,
                    draft: session.draft,
                    activeSection: activeSection,
                    appearanceLibrary: appearance,
                    onDismiss: {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            isFullscreenPreview = false
                        }
                    }
                )
                .transition(reduceMotion ? .identity : .opacity)
                .zIndex(10)
                .accessibilityAddTraits(.isModal)
            }
        }
        .environment(\.colorScheme, effectiveColorScheme)
        .statusBar(hidden: isFullscreenPreview && fullscreenStatusBar.hidden)
        .preferredColorScheme(isFullscreenPreview ? (fullscreenStatusBar.colorScheme ?? effectiveColorScheme) : effectiveColorScheme)
        .readerPersistentOverlaysHidden(preferences.autoHideHomeIndicator && isFullscreenPreview)
        #if canImport(UIKit)
        .background(
            ReaderWindowBoundsObserver { size, safeArea in
                updateLiveReferenceViewport(size: size, safeAreaInsets: safeArea, fromOwnWindow: true)
            }
            .ignoresSafeArea(.all)
            .allowsHitTesting(false)
        )
        #endif
        .onChangeCompat(of: windowMetrics.size) { _ in
            guard !hasObservedOwnWindow else { return }
            syncLiveReferenceViewportFromWindow()
        }
        // Keep .fileExporter isolated on a dedicated background child view to avoid iOS 15 sheet/exporter collisions.
        .background(
            Color.clear
                .fileExporter(
                    isPresented: $isExporting,
                    document: exportPayload?.document,
                    contentType: .json,
                    defaultFilename: exportPayload?.filename ?? "排版方案.hjmy-layout.json"
                ) { result in
                    exportPayload = nil
                    if case .failure(let error) = result {
                        presentAlert(title: String(localized: "导出失败"), message: error.localizedDescription)
                    }
                }
        )
        .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
            sheetContent(for: sheet)
        }
        .confirmationDialog(
            "当前排版有未保存的微调",
            isPresented: Binding(
                get: { pendingPresetSwitch != nil },
                set: { if !$0 { pendingPresetSwitch = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingPresetSwitch {
                Button(
                    target.isImportTry ? "放弃未保存修改并试用" : "放弃未保存修改并切换",
                    role: .destructive
                ) {
                    pendingPresetSwitch = nil
                    applyPresetEntryToDraft(target.entry)
                }
                Button("先另存为新方案") {
                    pendingPresetSwitch = nil
                    pendingSwitchAfterSave = target.entry
                    presentSheet(.savePreset(.saveAs))
                }
            }
            Button("取消", role: .cancel) {
                pendingPresetSwitch = nil
            }
        } message: {
            if let target = pendingPresetSwitch {
                if target.isImportTry {
                    Text("已将「\(target.entry.name)」保存到方案库。立即试用将覆盖当前编辑草稿中的微调参数。")
                } else {
                    Text("切换到「\(target.entry.name)」将覆盖当前编辑草稿中的微调参数。")
                }
            }
        }
        .alert(
            alertTitle,
            isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .onReceive(keyboardHeightPublisher) { height in
            if reduceMotion {
                keyboardHeight = height
            } else {
                withAnimation(.easeOut(duration: 0.22)) {
                    keyboardHeight = height
                }
            }
        }
        .onAppear {
            if let missingFontName = initialTrialMissingFontName {
                initialTrialMissingFontName = nil
                showMissingFontBanner(fontName: missingFontName)
            }
        }
        .onDisappear {
            inputCoordinator.cancelActiveField()
            bannerDismissTask?.cancel()
            if !didFinishEditor {
                didFinishEditor = true
                onDidCancel?()
            }
        }
        .readerNativeSheetPresentation(.large)
    }

    // MARK: - Main Column

    private var editorMainColumn: some View {
        VStack(spacing: 0) {
            if let banner = missingFontBannerText {
                missingFontBanner(banner)
            }

            GeometryReader { proxy in
                let isLandscapeSplit = proxy.size.width >= 700 && proxy.size.width >= proxy.size.height
                if isLandscapeSplit {
                    landscapeBody(in: proxy.size)
                } else {
                    portraitBody(in: proxy.size)
                }
            }
        }
    }

    // MARK: - Shared Preset & Section Header

    @ViewBuilder
    private var presetAndSectionHeader: some View {
        ReaderLayoutPresetBar(
            matchState: matchState,
            onOpenPicker: { presentSheet(.presetPicker) },
            onUpdateCurrent: { preset in presentSheet(.savePreset(.update(preset))) },
            onSaveAs: { presentSheet(.savePreset(.saveAs)) },
            onImport: { presentSheet(.importDocumentPicker) },
            onManage: { presentSheet(.presetManager) },
            onExportCurrent: { entry in beginExport(entry) }
        )

        ReaderTypographySectionPicker(selection: guardedSectionBinding)
            .id(sectionPickerRejectionToken)
    }

    // MARK: - Portrait / Narrow Layout

    private func portraitBody(in size: CGSize) -> some View {
        let totalHeight = max(300, size.height)
        let targetPreviewHeight = resolvedPortraitPreviewHeight(totalHeight: totalHeight)

        return VStack(spacing: 0) {
            ReaderLivePreviewView(
                context: effectivePreviewContext,
                draft: session.draft,
                activeSection: activeSection,
                mode: previewMode,
                activeGuide: activeGuide,
                appearanceLibrary: appearance
            )
            .frame(maxWidth: .infinity)
            .frame(height: targetPreviewHeight)
            .clipped()

            VStack(spacing: 8) {
                previewModeBar

                resizeDragHandle(totalHeight: totalHeight)

                presetAndSectionHeader
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .background(chromeBackground)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(chromeHairline)
                    .frame(height: 0.75)
            }

            tabbedControlsArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func resolvedPortraitPreviewHeight(totalHeight: CGFloat) -> CGFloat {
        let clampedRatio = min(max(previewHeightRatio, Self.minPreviewRatio), Self.maxPreviewRatio)
        let preferred = totalHeight * clampedRatio
        if keyboardHeight > 0 {
            // Keep a readable preview slice while ensuring the focused input and toolbar stay visible.
            let compactCap = max(120, totalHeight * 0.28)
            return min(preferred, compactCap)
        }
        let maxAllowed = max(140, totalHeight - 230)
        return min(max(preferred, 120), maxAllowed)
    }

    private func resizeDragHandle(totalHeight: CGFloat) -> some View {
        ZStack {
            Capsule()
                .fill(chromeTextSecondary.opacity(0.45))
                .frame(width: 40, height: 5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = previewHeightRatio
                    }
                    let base = dragStartRatio ?? previewHeightRatio
                    let deltaRatio = value.translation.height / max(totalHeight, 1)
                    previewHeightRatio = min(max(base + deltaRatio, Self.minPreviewRatio), Self.maxPreviewRatio)
                }
                .onEnded { _ in
                    dragStartRatio = nil
                }
        )
        .accessibilityElement()
        .accessibilityLabel("预览高度分隔条")
        .accessibilityValue("\(Int((previewHeightRatio * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                previewHeightRatio = min(previewHeightRatio + 0.05, Self.maxPreviewRatio)
            case .decrement:
                previewHeightRatio = max(previewHeightRatio - 0.05, Self.minPreviewRatio)
            @unknown default:
                break
            }
        }
        .accessibilityIdentifier("reader.typographyEditor.resizeHandle")
    }

    // MARK: - Landscape / Wide Layout

    private func landscapeBody(in size: CGSize) -> some View {
        let leftWidth = (size.width * 0.48).rounded(.down)

        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                ReaderLivePreviewView(
                    context: effectivePreviewContext,
                    draft: session.draft,
                    activeSection: activeSection,
                    mode: previewMode,
                    activeGuide: activeGuide,
                    appearanceLibrary: appearance
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                previewModeBar
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(chromeBackground)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(chromeHairline)
                            .frame(height: 0.75)
                    }
            }
            .frame(width: leftWidth)

            Rectangle()
                .fill(chromeHairline)
                .frame(width: 0.75)

            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    presetAndSectionHeader
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(chromeBackground)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(chromeHairline)
                        .frame(height: 0.75)
                }

                tabbedControlsArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Preview Mode Bar

    private var previewModeBar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)

            ForEach(ReaderLivePreviewMode.allCases) { mode in
                let isSelected = previewMode == mode
                Button {
                    AppHaptics.light()
                    previewMode = mode
                } label: {
                    Text(mode.title)
                        .appChromeFont(size: 13, weight: isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? chromeAccent : chromeTextSecondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(
                            Capsule()
                                .fill(isSelected ? chromeAccent.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("reader.typographyEditor.mode.\(mode.rawValue)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            Button {
                guard inputCoordinator.commitActiveField() else {
                    return
                }
                AppHaptics.light()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isFullscreenPreview = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .appChromeFont(size: 11, weight: .semibold)
                    Text("全屏")
                        .appChromeFont(size: 13, weight: .medium)
                }
                .foregroundStyle(chromeTextSecondary)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("reader.typographyEditor.fullscreen")

            Spacer(minLength: 0)
        }
        .frame(height: 36)
    }

    // MARK: - Tabbed Controls (Per-Tab Scroll Offset Preserved)

    private var tabbedControlsArea: some View {
        ZStack {
            ForEach(ReaderTypographySection.allCases) { section in
                let isActive = section == activeSection
                ScrollView(.vertical, showsIndicators: true) {
                    ReaderTypographyDraftControls(
                        draft: $session.draft,
                        section: section,
                        theme: activeTheme,
                        preferences: preferences,
                        bookID: bookID,
                        allowsDialogueHighlight: allowsDialogueHighlight,
                        showDialogueHighlight: showDialogueHighlight,
                        availableBodyHeight: availableBodyHeight,
                        referenceViewportSize: effectivePreviewContext.referenceViewportSize,
                        referenceSafeAreaInsets: effectivePreviewContext.referenceSafeAreaInsets,
                        allowsDoubleColumn: effectivePreviewContext.allowsDoubleColumn,
                        isScrollMode: effectivePreviewContext.turnPageType == 3,
                        inputCoordinator: inputCoordinator,
                        onAdjustingGuide: { guide in
                            if activeGuide != guide {
                                activeGuide = guide
                            }
                        }
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .opacity(isActive ? 1 : 0)
                .allowsHitTesting(isActive)
                .accessibilityHidden(!isActive)
                .zIndex(isActive ? 1 : 0)
            }
        }
    }

    // MARK: - Missing Font Banner

    private func missingFontBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .appChromeFont(size: 13, weight: .semibold)
                .foregroundStyle(.orange)
            Text(text)
                .appChromeFont(size: 12.5, weight: .medium)
                .foregroundStyle(chromeTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                missingFontBannerText = nil
                bannerDismissTask?.cancel()
            } label: {
                Image(systemName: "xmark")
                    .appChromeFont(size: 11, weight: .semibold)
                    .foregroundStyle(chromeTextSecondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.orange.opacity(0.28))
                .frame(height: 0.75)
        }
        .accessibilityIdentifier("reader.typographyEditor.missingFontBanner")
    }

    private func showMissingFontBanner(fontName: String) {
        bannerDismissTask?.cancel()
        missingFontBannerText = "未安装字体「\(fontName)」，已应用其余排版参数"
        bannerDismissTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                missingFontBannerText = nil
            }
        }
    }

    // MARK: - Sheet Routing

    @ViewBuilder
    private var presetManagerSheet: some View {
        CompatibleNavigationRoot {
            ReaderLayoutPresetManagerView(
                presetStore: presetStore,
                deviceClass: deviceClass,
                currentFontSize: session.draft.fontSize,
                onRenameCustom: { preset in
                    activeSheet = nil
                    enqueueSheet(.savePreset(.rename(preset)))
                },
                onExportEntry: { entry in
                    activeSheet = nil
                    enqueueExport(entry)
                }
            )
        }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .presetPicker:
            ReaderLayoutPresetPickerSheet(
                presetStore: presetStore,
                appearanceLibrary: appearance,
                deviceClass: deviceClass,
                currentDraft: session.draft,
                onApplyEntry: { entry in
                    requestApplyPresetEntry(entry, isImportTry: false)
                },
                onSaveNew: {
                    enqueueSheet(.savePreset(.create))
                },
                onImport: {
                    enqueueSheet(.importDocumentPicker)
                },
                onExport: { entry in
                    enqueueExport(entry)
                },
                onUpdateCustom: { preset in
                    enqueueSheet(.savePreset(.update(preset)))
                },
                onRenameCustom: { preset in
                    enqueueSheet(.savePreset(.rename(preset)))
                },
                onDuplicateEntry: { entry in
                    do {
                        _ = try presetStore.duplicate(
                            id: entry.id,
                            deviceClass: deviceClass,
                            currentFontSize: session.draft.fontSize
                        )
                    } catch {
                        presentAlert(title: String(localized: "复制失败"), message: error.localizedDescription)
                    }
                },
                onDeleteCustom: { preset in
                    do {
                        try presetStore.delete(id: preset.id)
                    } catch {
                        presentAlert(title: String(localized: "删除失败"), message: error.localizedDescription)
                    }
                }
            )
            .readerNativeSheetPresentation(.half)

        case .presetManager:
            presetManagerSheet.readerNativeSheetPresentation(.half)

        case .savePreset(let mode):
            ReaderLayoutPresetSaveSheet(
                presetStore: presetStore,
                appearanceLibrary: appearance,
                mode: mode,
                draft: session.draft,
                onSaved: { saved in
                    switch mode {
                    case .create, .saveAs, .update:
                        session.draft.layoutPresetID = saved.id
                        lastAppliedBaseline = session.draft
                    case .rename:
                        break
                    }
                    if let target = pendingSwitchAfterSave {
                        pendingSwitchAfterSave = nil
                        applyPresetEntryToDraft(target)
                    }
                }
            )
            .readerNativeSheetPresentation(.large)

        case .importDocumentPicker:
            LocalDocumentImportPicker(
                allowedContentTypes: ReaderLayoutPresetTransferFile.importContentTypes,
                allowsMultipleSelection: false,
                onPick: { result in
                    activeSheet = nil
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        loadPickedTransferFile(from: url)
                    case .failure(let error):
                        presentAlert(title: String(localized: "导入失败"), message: error.localizedDescription)
                    }
                },
                onCancel: {
                    activeSheet = nil
                }
            )

        case .importPreview(let transferFile):
            ReaderLayoutPresetImportSheet(
                presetStore: presetStore,
                appearanceLibrary: appearance,
                transferFile: transferFile,
                onImported: { preset, applyToDraft in
                    if applyToDraft {
                        requestApplyPresetEntry(.custom(preset), isImportTry: true)
                    }
                }
            )
            .readerNativeSheetPresentation(.large)
        }
    }

    private func presentSheet(_ sheet: ActiveSheet) {
        guard inputCoordinator.commitActiveField() else {
            return
        }
        if activeSheet != nil {
            pendingSheet = sheet
            activeSheet = nil
        } else {
            activeSheet = sheet
        }
    }

    private func enqueueSheet(_ sheet: ActiveSheet) {
        if activeSheet == nil {
            activeSheet = sheet
        } else {
            pendingSheet = sheet
        }
    }

    private func enqueueExport(_ entry: ReaderLayoutPresetEntry) {
        if activeSheet == nil {
            beginExport(entry)
        } else {
            pendingExportEntry = entry
        }
    }

    private func handleSheetDismiss() {
        if activeSheet == nil {
            if let next = pendingSheet {
                pendingSheet = nil
                activeSheet = next
                return
            }
            pendingSwitchAfterSave = nil
            if let pendingSwitch = queuedPresetSwitchAfterDismiss {
                queuedPresetSwitchAfterDismiss = nil
                pendingPresetSwitch = pendingSwitch
                return
            }
            if let entry = pendingExportEntry {
                pendingExportEntry = nil
                beginExport(entry)
                return
            }
            if let message = pendingAlertMessage {
                pendingAlertMessage = nil
                alertMessage = message
            }
        }
    }

    // MARK: - Actions

    private func requestApplyPresetEntry(_ entry: ReaderLayoutPresetEntry, isImportTry: Bool = false) {
        guard inputCoordinator.commitActiveField() else {
            return
        }
        if !isImportTry, case .exact(let current) = matchState, current.id == entry.id {
            return
        }
        if hasUnsavedTweaksForSwitch {
            let request = PendingPresetSwitch(entry: entry, isImportTry: isImportTry)
            if activeSheet != nil {
                queuedPresetSwitchAfterDismiss = request
            } else {
                pendingPresetSwitch = request
            }
        } else {
            applyPresetEntryToDraft(entry)
        }
    }

    private func applyPresetEntryToDraft(_ entry: ReaderLayoutPresetEntry) {
        let applied = entry.applied(
            to: session.draft,
            deviceClass: deviceClass,
            appearanceLibrary: appearance
        )
        session.draft = applied.layout
        lastAppliedBaseline = session.draft
        if let missingFontName = applied.missingFontName {
            showMissingFontBanner(fontName: missingFontName)
        }
    }

    private func beginExport(_ entry: ReaderLayoutPresetEntry) {
        guard inputCoordinator.commitActiveField() else {
            return
        }
        do {
            let transferFile = ReaderLayoutPresetTransferFile.make(
                from: entry,
                fallbackFontSize: session.draft.fontSize
            )
            let document = try ReaderLayoutExportDocument(file: transferFile)
            let filename = ReaderLayoutPresetTransferFile.suggestedFileName(for: entry.name)
            exportPayload = ExportPayload(document: document, filename: filename)
            isExporting = true
        } catch {
            presentAlert(title: String(localized: "导出失败"), message: error.localizedDescription)
        }
    }

    private func loadPickedTransferFile(from url: URL) {
        guard !isReadingImportFile else { return }
        isReadingImportFile = true
        Task {
            let result: Result<ReaderLayoutPresetTransferFile, Error> = await Task.detached(priority: .userInitiated) {
                defer {
                    let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
                    if url.standardizedFileURL.path.hasPrefix(tmpPath) {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                return Result {
                    try ReaderLayoutPresetTransferFile.readTransferFile(from: url)
                }
            }.value

            isReadingImportFile = false
            switch result {
            case .success(let transferFile):
                presentSheet(.importPreview(transferFile))
            case .failure(let error):
                presentAlert(title: String(localized: "导入失败"), message: error.localizedDescription)
            }
        }
    }

    private func cancelEditor() {
        inputCoordinator.cancelActiveField()
        AppHaptics.light()
        didFinishEditor = true
        onDidCancel?()
        dismiss()
    }

    private func handleCommitTap() {
        guard inputCoordinator.commitActiveField() else {
            return
        }
        do {
            try preferences.commitLayoutEditSession(session)
            AppHaptics.light()
            didFinishEditor = true
            onDidCommit?(session.draft.validated())
            dismiss()
        } catch {
            presentAlert(title: String(localized: "保存失败"), message: error.localizedDescription)
        }
    }

    private func presentAlert(title: String, message: String) {
        alertTitle = title
        if activeSheet != nil {
            pendingAlertMessage = message
        } else {
            alertMessage = message
        }
    }

    // MARK: - Keyboard Height Publisher

    private var keyboardHeightPublisher: AnyPublisher<CGFloat, Never> {
        #if canImport(UIKit)
        let willShow = NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .compactMap { ($0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height }
        let willHide = NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .map { _ in CGFloat(0) }
        return Publishers.Merge(willShow, willHide).eraseToAnyPublisher()
        #else
        return Empty().eraseToAnyPublisher()
        #endif
    }
}

#if canImport(UIKit)
/// Tracks the hosting `UIWindow` bounds and safe-area insets directly so rotation,
/// iPad Split View, and Stage Manager update the preview reference viewport while
/// keyboard appearance and preview drag-divider resizing never affect it.
private struct ReaderWindowBoundsObserver: UIViewRepresentable {
    let onUpdate: (CGSize, UIEdgeInsets) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onUpdate = onUpdate
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.onUpdate = onUpdate
        uiView.reportWindowMetricsIfNeeded()
    }

    final class ObserverView: UIView {
        var onUpdate: ((CGSize, UIEdgeInsets) -> Void)?
        private var lastReportedSize: CGSize = .zero
        private var lastReportedSafeArea: UIEdgeInsets = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportWindowMetricsIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportWindowMetricsIfNeeded()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportWindowMetricsIfNeeded()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            reportWindowMetricsIfNeeded()
        }

        func reportWindowMetricsIfNeeded() {
            guard let window else { return }
            let size = (bounds.width > 0 && bounds.height > 0) ? bounds.size : window.bounds.size
            let insets = ReaderViewportLayout.windowSafeAreaInsets(in: self)
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
                return
            }
            let sizeChanged = abs(lastReportedSize.width - size.width) > 0.5
                || abs(lastReportedSize.height - size.height) > 0.5
            let insetsChanged = abs(lastReportedSafeArea.top - insets.top) > 0.5
                || abs(lastReportedSafeArea.left - insets.left) > 0.5
                || abs(lastReportedSafeArea.bottom - insets.bottom) > 0.5
                || abs(lastReportedSafeArea.right - insets.right) > 0.5
            guard sizeChanged || insetsChanged else { return }
            lastReportedSize = size
            lastReportedSafeArea = insets
            DispatchQueue.main.async { [weak self] in
                self?.onUpdate?(size, insets)
            }
        }
    }
}
#endif
