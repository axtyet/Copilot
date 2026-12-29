import SwiftUI

struct AliasPickerTarget: Identifiable, Hashable {
    let sourceName: String
    var id: String { sourceName }

    init(sourceName: String) {
        self.sourceName = sourceName
    }
}

struct CaptchaFlowBox: Identifiable {
    let name: String
    let flow: CaptchaFlow
    var id: String { name }
}

@MainActor
enum SheetTiming {
    static var tap: Double = 0
    static var bodyFirst: Double = 0
    static var listFirst: Double = 0
    static var appear: Double = 0
    static var ready: Double = 0
    static var now: Double { CFAbsoluteTimeGetCurrent() }

    static func begin() {
        tap = now
        bodyFirst = 0
        listFirst = 0
        appear = 0
        ready = 0
    }

    static func markReady() {
        if ready == 0 { ready = now }
    }

    static func logIfNeeded() {
        guard tap > 0, listFirst > 0 else { return }
        func ms(_ t: Double) -> Int { t > 0 ? Int(((t - tap) * 1000).rounded()) : -1 }
        KazumiLogBuffer.network(
            String(localized: "选源面板耗时 准备 \(String(describing: ms(ready)))ms / 开始画 \(String(describing: ms(bodyFirst)))ms / 上屏 \(String(describing: ms(appear)))ms / 列表 \(String(describing: ms(listFirst)))ms")
        )
        tap = 0
        bodyFirst = 0
        listFirst = 0
        appear = 0
        ready = 0
    }
}

struct SourceSheet: View {
    let controller: InfoController
    var onPlay: (String, SearchItem) -> Void
    var onOpenRuleShop: (() -> Void)? = nil
    @State private var browserFailure = false
    @State private var aliasPickerTarget: AliasPickerTarget?
    @State private var captchaFlow: CaptchaFlowBox?
    @State private var keywordTarget: String?
    @State private var keywordDraft = ""
    @State private var didSelectPlay = false
    @State private var searchStarted = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        let _ = recordBody()
        NavigationStack {
            Group {
                if controller.installedRules.isEmpty && controller.isSearchingSources {
                    ProgressView("正在检索所有规则…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if controller.installedRules.isEmpty {
                    emptyRuleView
                } else {
                    list
                }
            }
            .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
            .onAppear {
                didSelectPlay = false
                if SheetTiming.appear == 0 { SheetTiming.appear = SheetTiming.now }
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        controller.closeSourceSearch()
                        dismiss()
                    }
                }
            }
        }
        .sheet(item: $aliasPickerTarget) { target in
            aliasPicker(for: target.sourceName)
        }
        .interactiveDismissDisabled(captchaFlow != nil)
        .overlay {
            if let box = captchaFlow {
                GeometryReader { proxy in
                    let cardMaxHeight = min(
                        max(proxy.size.height - 32, 240),
                        min(max(proxy.size.height * 0.52, 360), 440)
                    )
                    ZStack {
                        Color.black.opacity(0.4)
                            .ignoresSafeArea()
                            .onTapGesture {
                                Task {
                                    switch box.flow.phase {
                                    case .completed: return
                                    case .failed, .cancelled: break
                                    default: await box.flow.cancel()
                                    }
                                    captchaFlow = nil
                                }
                            }
                        CaptchaSheet(flow: box.flow) { captchaFlow = nil }
                            .frame(maxWidth: 420, maxHeight: cardMaxHeight)
                            .background(KazumiPalette.heroBackground(for: colorScheme))
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .shadow(radius: 24)
                            .padding(24)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .ignoresSafeArea(.keyboard)
            }
        }
        .alert(
            "修改检索词",
            isPresented: Binding(
                get: { keywordTarget != nil },
                set: { if !$0 { keywordTarget = nil } }
            )
        ) {
            TextField("检索词", text: $keywordDraft)
            Button("取消", role: .cancel) { keywordTarget = nil }
            Button("检索") {
                guard let name = keywordTarget else { return }
                let keyword = keywordDraft
                keywordTarget = nil
                controller.sourceExpanded.insert(name)
                Task { await controller.retrySource(name, keyword: keyword) }
            }
        } message: {
            Text(keywordTarget.map { String(localized: "仅检索来源：\(String(describing: $0))") } ?? "")
        }
        .alert("无法打开浏览器，请稍后重试", isPresented: $browserFailure) {
            Button("好", role: .cancel) {}
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onAppear {
            if dynamicTypeSize.isAccessibilitySize { detent = .large }
        }
        .presentationDragIndicator(.visible)
    }

    private func recordBody() {
        if SheetTiming.bodyFirst == 0 { SheetTiming.bodyFirst = SheetTiming.now }
    }

    private func recordList() {
        if SheetTiming.listFirst == 0 {
            SheetTiming.listFirst = SheetTiming.now
            SheetTiming.logIfNeeded()
        }
    }

    private var sheetTitle: String { String(localized: "选择播放源") }

    // MARK: - 动作

    private func goToRuleShop() {
        controller.closeSourceSearch()
        if let onOpenRuleShop {
            onOpenRuleShop()
        } else {
            dismiss()
        }
    }

    private func openInBrowser(_ group: InfoController.SourceGroup) {
        guard let plugin = controller.plugin(named: group.name) else {
            browserFailure = true
            return
        }
        let usesApi = plugin.searchMode == .api || !plugin.searchApiConfig.request.url.isEmpty
        let raw = usesApi
            ? plugin.baseUrl
            : plugin.searchURL.replacingOccurrences(
                of: "@keyword",
                with: group.keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? group.keyword
            )
        guard let url = URL(string: raw), !raw.isEmpty else {
            browserFailure = true
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            if !success { browserFailure = true }
        }
    }

    // MARK: - 列表

    private var list: some View {
        let _ = recordList()
        return ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(controller.installedRules) { plugin in
                    groupCard(controller.sourceGroup(named: plugin.name))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .task {
            await startSearchIfNeeded()
        }
    }

    private func startSearchIfNeeded() async {
        guard !searchStarted else { return }
        searchStarted = true
        await Task.yield()
        let search = Task { await controller.searchAllSources() }
        let expander = Task { @MainActor in
            while !Task.isCancelled {
                if let firstName = firstSourceWithResults() {
                    controller.sourceExpanded.insert(firstName)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await search.value
        expander.cancel()
        if controller.sourceExpanded.isEmpty, let firstName = firstSourceWithResults() {
            controller.sourceExpanded.insert(firstName)
        }
    }

    private func firstSourceWithResults() -> String? {
        for plugin in controller.installedRules {
            let name = plugin.name
            if controller.searchService.status(for: name) == .success,
               !controller.searchService.responses(for: name).isEmpty {
                return name
            }
        }
        return nil
    }

    private func groupCard(_ group: InfoController.SourceGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    if controller.sourceExpanded.contains(group.name) {
                        controller.sourceExpanded.remove(group.name)
                    } else {
                        controller.sourceExpanded.insert(group.name)
                    }
                } label: {
                    HStack(spacing: 10) {
                        statusDot(group.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(group.statusLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if group.hasResults {
                            Image(systemName: controller.sourceExpanded.contains(group.name) ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                sourceMenu(group)
                    .padding(.trailing, 8)
            }

            if group.hasResults, controller.sourceExpanded.contains(group.name) {
                Divider().padding(.leading, 14)
                ForEach(Array(group.results.enumerated()), id: \.offset) { index, result in
                    Button {
                        guard !didSelectPlay else { return }
                        didSelectPlay = true
                        onPlay(group.name, result)
                    } label: {
                        HStack(spacing: 8) {
                            Text(result.name)
                                .font(.body)
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            Image(systemName: "play.circle")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(minHeight: 64, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < group.results.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }

            if group.status == .captcha {
                Divider().padding(.leading, 14)
                Button {
                    guard let flow = controller.searchService.makeCaptchaFlow(
                        for: group.name,
                        keyword: group.keyword
                    ) else { return }
                    captchaFlow = CaptchaFlowBox(name: group.name, flow: flow)
                } label: {
                    actionRowLabel(icon: "checkmark.shield", title: String(localized: "进行验证"))
                }
                .buttonStyle(.plain)
            }

            if group.status == .error {
                Divider().padding(.leading, 14)
                Button {
                    Task { await controller.retrySource(group.name) }
                } label: {
                    actionRowLabel(icon: "arrow.clockwise", title: "重试")
                }
                .buttonStyle(.plain)
            }

            if group.status == .noResult && !controller.aliases.isEmpty {
                Divider().padding(.leading, 14)
                Button {
                    aliasPickerTarget = AliasPickerTarget(sourceName: group.name)
                } label: {
                    actionRowLabel(icon: nil, title: String(localized: "使用别名"))
                }
                .buttonStyle(.plain)
            }
        }
        .background(
            KazumiPalette.cardShape(cornerRadius: 18, scheme: colorScheme)
        )
    }

    private func actionRowLabel(icon: String?, title: String) -> some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .foregroundStyle(KazumiPalette.accent(for: colorScheme))
        .contentShape(Rectangle())
    }

    private func sourceMenu(_ group: InfoController.SourceGroup) -> some View {
        Menu {
            Button {
                keywordDraft = group.keyword
                keywordTarget = group.name
            } label: {
                Label("修改此来源的检索词", systemImage: "text.cursor")
            }
            if !controller.aliases.isEmpty {
                Button {
                    aliasPickerTarget = AliasPickerTarget(sourceName: group.name)
                } label: {
                    Label("使用别名检索此来源", systemImage: "textformat.alt")
                }
            }
            Button {
                Task { await controller.retrySource(group.name) }
            } label: {
                Label("重新检索此来源", systemImage: "arrow.clockwise")
            }
            Button {
                openInBrowser(group)
            } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .hitTarget44()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(String(describing: group.name)) 的更多操作"))
    }

    private func aliasPicker(for sourceName: String) -> some View {
        NavigationStack {
            List {
                Section {
                    ForEach(controller.aliases, id: \.self) { alias in
                        Button {
                            controller.sourceExpanded.insert(sourceName)
                            aliasPickerTarget = nil
                            Task {
                                await controller.searchSourceWithAlias(alias, pluginName: sourceName)
                            }
                        } label: {
                            Text(alias)
                                .foregroundStyle(.primary)
                        }
                    }
                } header: {
                    Text(String(localized: "仅检索来源：\(String(describing: sourceName))"))
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("别名检索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { aliasPickerTarget = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func statusDot(_ status: PluginSearchStatus) -> some View {
        Group {
            switch status {
            case .pending:
                ProgressView().controlSize(.small)
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .noResult:
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .error:
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            case .captcha:
                Image(systemName: "lock.circle").foregroundStyle(KazumiPalette.accent(for: colorScheme))
            }
        }
        .frame(width: 18, height: 18)
    }

    private var emptyRuleView: some View {
        VStack(spacing: 10) {
            Image(systemName: "shippingbox")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.secondary)
            Text("还没有可用的播放规则")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                goToRuleShop()
            } label: {
                Text("去规则仓库添加")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 40)
                    .background(
                        Capsule().fill(KazumiPalette.accent(for: colorScheme))
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
    }
}

