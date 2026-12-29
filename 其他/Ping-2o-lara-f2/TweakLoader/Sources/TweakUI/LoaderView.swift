#if os(iOS)
import SwiftUI
import TweakCore
import UniformTypeIdentifiers

private enum Sheet: Identifiable {
    case create, host, icons, export(URL)
    var id: String { String(describing: self) }
}

@MainActor public struct TweakLoaderView<HostControls: View>: View {
    @ObservedObject private var session: LoaderSession
    private let controls: () -> HostControls
    @State private var sheet: Sheet?
    @State private var importing = false
    @State private var folder = false
    @State private var exporting: URL?
    @State private var error: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var themes = false
    @State private var expanded = false
    @State private var opened: String?
    @State private var removeAll = false
    @State private var shouldReapply = false

    public init(session: LoaderSession, @ViewBuilder hostControls: @escaping () -> HostControls) {
        self.session = session
        controls = hostControls
    }

    private var config: Configuration { session.configuration }
    private var savedConfig: Configuration { session.saved }
    private var count: Int { config.snapshot.activeIDs.count }
    private var previewEntry: Entry? {
        config.library.entries.first { $0.id == opened && !$0.enabled }
    }
    private var previewState: HostSnapshot {
        var copy = config
        if let previewEntry { copy.library.enable(previewEntry.id, true) }
        return copy.snapshot
    }

    private var statusColor: Color {
        if !session.host.isAvailable || session.hasUnappliedChanges || session.applied == nil {
            return .orange
        }
        return .green
    }

    private var canApply: Bool {
        session.host.isAvailable && !session.applying && (session.hasUnappliedChanges || session.applied == nil)
    }

    private var status: String {
        if !session.host.isAvailable {
            let base = session.hasUnappliedChanges ? "Offline · Unapplied" : "Offline · Preview only"
            return notice.map { "\($0) · \(base)" } ?? base
        }
        if session.hasUnappliedChanges {
            return notice.map { "\($0) · Unapplied" } ?? "Unapplied · \(count) active"
        }
        if session.applied == nil {
            return notice.map { "\($0) · Not applied" } ?? "Not applied · \(count) active"
        }
        return notice.map { "\($0) · Applied · \(count) active" } ?? "Applied · \(count) active"
    }

    public var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > 690 || proxy.size.width > proxy.size.height
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, wide ? 24 : 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .zIndex(1)

                if wide {
                    HStack(alignment: .top, spacing: 20) {
                        preview
                            .frame(width: proxy.size.width * 0.43)
                            .frame(maxHeight: 330)
                        library
                    }
                    .padding(.horizontal, 24)
                } else {
                    preview
                        .frame(height: proxy.size.height > 640 ? 236 : 180)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                    library
                }
            }
            .frame(maxWidth: 1120)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if session.hasUnappliedChanges {
                applyBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: session.hasUnappliedChanges)
        .disabled(busy || session.applying)
        .overlay {
            if busy || session.applying {
                ProgressView(busy ? "Preparing files…" : "Applying changes…")
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .fullScreenCover(isPresented: $expanded) {
            HomePreview(state: previewState, expanded: true) { expanded = false }
                .background { Color.black.ignoresSafeArea() }
        }
        .sheet(item: $sheet, onDismiss: finishSheet) { current in
            switch current {
            case .create:
                Creator { recipe in
                    try session.edit { try $0.install(.recipe(recipe)) }
                    show(recipe)
                }
            case .host: hostPanel
            case .icons: IconBrowser(state: config.snapshot)
            case .export(let url):
                ExportPicker(file: url) { saved in
                    sheet = nil
                    if saved { notify("Exported " + url.lastPathComponent) }
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: folder ? [.folder] : [.json, .propertyList]) { result in
            transfer { try ImportItem.read(result.get()) } complete: { item in
                try session.edit { try $0.install(item) }
                switch item {
                case .recipe(let recipe): show(recipe)
                case .options: themes = true; notify("Icon options imported")
                case .theme(let theme, _):
                    themes = true
                    notify("Imported \(theme.images.count) icons" + (theme.skipped > 0 ? " · \(theme.skipped) skipped" : ""))
                }
            }
        }
        .alert("Change failed", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
        .confirmationDialog("Turn off all active tweaks?", isPresented: $removeAll, titleVisibility: .visible) {
            Button("Turn off all", role: .destructive) {
                edit { state in
                    for entry in state.library.entries { state.library.enable(entry.id, false) }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tweak Loader")
                    .font(.title2.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(status)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier("status")
                }
            }
            Spacer(minLength: 8)
            Button { sheet = .host } label: {
                Image(systemName: "iphone")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Host Controls")
            .accessibilityIdentifier("host")

            Menu {
                if !session.hasUnappliedChanges && session.applied == nil {
                    Button {
                        perform {
                            try await session.apply()
                            notice = nil
                        }
                    } label: {
                        Label("Apply saved", systemImage: "checkmark.circle")
                    }
                    .disabled(!canApply)
                    .accessibilityIdentifier("apply")
                }
                Button {
                    perform {
                        try await session.reapply()
                        notify("Reapplied")
                    }
                } label: {
                    Label("Reapply", systemImage: "arrow.clockwise")
                }
                .disabled(session.applying || !session.host.isAvailable || session.hasUnappliedChanges || session.applied == nil)
                .accessibilityIdentifier("quickReapply")

                Button { sheet = .host } label: {
                    Label("Host Controls", systemImage: "iphone")
                }
                Button { expanded = true } label: {
                    Label("Expand preview", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                if count > 0 {
                    Divider()
                    Button(role: .destructive) { removeAll = true } label: {
                        Label("Turn off all tweaks", systemImage: "power")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions")
            .accessibilityIdentifier("more")

            Menu {
                Button { sheet = .create } label: { Label("Create tweak", systemImage: "slider.horizontal.3") }
                Button { choose(false) } label: { Label("Import JSON or plist", systemImage: "square.and.arrow.down") }
                Button { choose(true) } label: { Label("Import theme folder", systemImage: "folder") }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Add tweak")
            .accessibilityIdentifier("add")
        }
    }

    private var applyBar: some View {
        HStack(spacing: 10) {
            Button {
                session.revert()
                notify("Reverted")
            } label: {
                Text("Revert")
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                    .frame(minWidth: 84, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(session.applying)
            .accessibilityIdentifier("revert")

            Button {
                perform {
                    try await session.apply()
                    notice = nil
                }
            } label: {
                Text("Apply Changes")
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canApply)
            .accessibilityIdentifier("apply")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var preview: some View {
        HomePreview(state: previewState, previewName: previewEntry?.recipe.name) { expanded = true }
    }

    private var library: some View {
        VStack(spacing: 6) {
            Picker("Library", selection: $themes) {
                Text("Tweaks").tag(false)
                Text("SnowBoard").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            ScrollViewReader { reader in
                List {
                    if themes {
                        SnowBoardPanel(config: config, change: edit, choose: choose, export: export, browse: { sheet = .icons })
                    } else {
                        Section {
                            ForEach(config.library.entries) { entry in
                                let savedEntry = savedConfig.library.entries.first { $0.id == entry.id }
                                let isDraftChanged = savedEntry != entry
                                TweakRow(
                                    entry: entry,
                                    open: opened == entry.id,
                                    isDraftChanged: isDraftChanged,
                                    isApplied: session.isApplied,
                                    expand: {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                            opened = opened == entry.id ? nil : entry.id
                                        }
                                    },
                                    edit: { change in edit { try change(&$0.library) } },
                                    export: { export(.recipe(entry)) }
                                )
                                .id(entry.id)
                            }
                        } header: {
                            Color.clear.frame(height: 0)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .environment(\.defaultMinListHeaderHeight, 4)
                .scrollContentBackground(.hidden)
                .onChange(of: opened) { id in
                    if let id {
                        DispatchQueue.main.async { withAnimation { reader.scrollTo(id, anchor: .top) } }
                    }
                }
                .onChange(of: themes) { showThemes in if showThemes { opened = nil } }
            }
        }
    }

    private var hostPanel: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.host.isAvailable ? session.host.name : "Offline · Preview only")
                                .font(.headline)
                            Text(session.hasUnappliedChanges ? "Unapplied draft changes" : session.applied != nil ? "Applied on host" : "Not yet applied")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 44)

                    Button {
                        shouldReapply = true
                        sheet = nil
                    } label: {
                        Label("Reapply saved configuration", systemImage: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("reapply")
                    .disabled(session.applying || !session.host.isAvailable)
                } footer: {
                    if session.hasUnappliedChanges {
                        Text("Reapplies the last saved configuration and keeps unapplied draft changes in preview.")
                    }
                }
                controls()
            }
            .environment(\.defaultMinListRowHeight, 48)
            .navigationTitle("Host Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { sheet = nil } }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func notify(_ text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if notice == text { notice = nil } }
    }

    private func show(_ recipe: Recipe) {
        themes = false
        DispatchQueue.main.async { opened = recipe.id }
        notify("Added \(recipe.name) · off")
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() }
            catch CocoaError.userCancelled {}
            catch { self.error = error.localizedDescription }
        }
    }

    private func edit(_ change: (inout Configuration) throws -> Void) {
        do {
            let old = config.snapshot.activeIDs
            try session.edit(change)
            let new = config.snapshot.activeIDs
            if let id = Set(old).symmetricDifference(new).first, abs(old.count - new.count) == 1,
               let entry = config.library.entries.first(where: { $0.id == id }) {
                notify(entry.recipe.name + (entry.enabled ? " on" : " off"))
            } else if session.hasUnappliedChanges {
                notify("Draft updated")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func choose(_ directory: Bool) {
        folder = directory
        importing = true
    }

    private func transfer<T: Sendable>(_ action: @escaping @Sendable () throws -> T, complete: @escaping (T) async throws -> Void) {
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try action() } }.value
            busy = false
            perform { try await complete(result.get()) }
        }
    }

    private func export(_ item: ExportItem) {
        transfer { try item.prepare() } complete: { url in
            exporting = url
            sheet = .export(url)
        }
    }

    private func finishSheet() {
        if shouldReapply {
            shouldReapply = false
            perform { try await session.reapply(); notify("Reapplied") }
        }
        if let exporting { try? FileManager.default.removeItem(at: exporting.deletingLastPathComponent()) }
        exporting = nil
    }
}

public extension TweakLoaderView where HostControls == EmptyView {
    init(session: LoaderSession) { self.init(session: session) { EmptyView() } }
}
#endif
