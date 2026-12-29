#if os(iOS)
import SwiftUI
import TweakCore
import UniformTypeIdentifiers

enum ExportItem: Sendable {
    case recipe(Entry), options(IconOptions), theme(IconTheme, IconOptions), icons(IconTheme)

    func prepare() throws -> URL {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        do {
            switch self {
            case .recipe(let entry):
                let file = dir.appendingPathComponent(entry.id + ".json")
                try entry.configuredRecipe().encoded().write(to: file)
                return file
            case .options(let options):
                let file = dir.appendingPathComponent("IconOptions.plist")
                try options.plist().write(to: file)
                return file
            case .theme(let theme, let options):
                let file = dir.appendingPathComponent(theme.name + ".theme")
                try theme.write(to: file, options: options)
                return file
            case .icons(let theme):
                let file = dir.appendingPathComponent("IconBundles")
                try theme.write(to: file, flat: true)
                return file
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }
}

struct ExportPicker: UIViewControllerRepresentable {
    let file: URL
    let finish: (Bool) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (Bool) -> Void
        init(_ finish: @escaping (Bool) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(!urls.isEmpty) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

struct SnowBoardPanel: View {
    let config: Configuration
    let change: (@escaping (inout Configuration) throws -> Void) -> Void
    let choose: (Bool) -> Void
    let export: (ExportItem) -> Void
    let browse: () -> Void
    @State private var restoring = false

    private func optionControl(_ key: WritableKeyPath<IconOptions, Double?>, _ setting: Setting, _ title: String, _ fallback: Double) -> some View {
        Group {
            Toggle(title, isOn: Binding(get: { config.base[keyPath: key] != nil }, set: { on in
                change { $0.base[keyPath: key] = on ? fallback : nil }
            }))
            .frame(minHeight: 44)
            if let n = config.base[keyPath: key] {
                InlineControl(setting: setting, label: title, value: Binding(get: { String(n) }, set: { value in
                    change { $0.base[keyPath: key] = Double(value) }
                }))
            }
        }
    }

    var body: some View {
        Section {
            Button(action: browse) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(config.icons.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(config.icons.images.count) icons")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("browseIcons")

            Button { choose(true) } label: {
                Label("Import theme or icon folder", systemImage: "folder.badge.plus")
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)

            if config.customTheme {
                Button("Restore Cyanide Classic", role: .destructive) { restoring = true }
                    .frame(minHeight: 44, alignment: .leading)
                    .buttonStyle(.borderless)
                    .confirmationDialog("Remove the imported icons?", isPresented: $restoring, titleVisibility: .visible) {
                        Button("Restore Classic", role: .destructive) { change { try $0.restoreClassic() } }
                    }
            }
        } header: {
            Text("Theme")
        }

        Section {
            optionControl(\.radius, .radius, "Corner radius", 13.5)
            optionControl(\.scale, .scale, "Icon size", 1)
            Toggle("Hide labels", isOn: Binding(get: { config.base.hideLabels }, set: { on in
                change { $0.base.hideLabels = on }
            }))
            .frame(minHeight: 44)
            .accessibilityIdentifier("hideLabels")

            Button("Reset options") { change { $0.base = IconOptions() } }
                .disabled(config.base == IconOptions())
                .frame(minHeight: 44, alignment: .leading)
                .buttonStyle(.borderless)
        } header: {
            Text("Icon Options")
        } footer: {
            if !Set(config.library.output.keys).isDisjoint(with: [.radius, .scale, .hideLabels]) {
                Text("Active tweaks override matching options in the preview and export.")
            }
        }

        Section("Files") {
            Button { choose(false) } label: {
                Label("Import IconOptions.plist", systemImage: "square.and.arrow.down")
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)

            Menu {
                Button("Theme with options") { export(.theme(config.icons, config.snapshot.options)) }
                Button("IconBundles folder") { export(.icons(config.icons)) }
                Button("IconOptions.plist") { export(.options(config.snapshot.options)) }
            } label: {
                Label("Export SnowBoard files", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }
}

struct IconBrowser: View {
    let state: HostSnapshot
    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let ids = state.icons.images.keys.sorted().filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
            List(ids, id: \.self) { id in
                HStack {
                    if let data = state.icons.images[id], let image = PreviewImageCache.image(id: id, data: data) {
                        Image(uiImage: image).resizable().frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Text(id).font(.subheadline)
                }
            }.overlay { if ids.isEmpty { Text("No matching icons").foregroundStyle(.secondary) } }
                .navigationTitle(state.icons.name).navigationBarTitleDisplayMode(.inline)
                .searchable(text: $filter, prompt: "Bundle identifier")
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}
#endif
