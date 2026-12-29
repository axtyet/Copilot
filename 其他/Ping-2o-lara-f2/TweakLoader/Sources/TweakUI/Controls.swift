#if os(iOS)
import SwiftUI
import TweakCore

struct InlineControl: View {
    let setting: Setting
    let label: String
    @Binding var value: String

    var body: some View {
        Group {
            switch setting.control {
            case .toggle:
                Toggle(label, isOn: Binding(get: { value == "true" }, set: { value = String($0) }))
            case .color:
                ColorPicker(label, selection: Binding(get: { Color(hex: value) }, set: { value = $0.hex }), supportsOpacity: false)
            case .slider(let range, let step):
                let number = Double(value) ?? range.lowerBound
                VStack(spacing: 2) {
                    HStack {
                        Text(label)
                        Spacer()
                        Text(number.formatted(.number.precision(.fractionLength(0...2))))
                            .monospacedDigit().fontWeight(.semibold)
                    }
                    Slider(value: Binding(get: { number }, set: {
                        value = String(($0 * 1000).rounded() / 1000)
                    }), in: range, step: step)
                    .accessibilityLabel(label)
                }
            }
        }
        .frame(minHeight: 44)
        .font(.body.weight(.medium))
        .accessibilityIdentifier("setting." + setting.rawValue)
    }
}

extension Entry {
    var badge: (String, Color) {
        switch id {
        case "lara.snow": ("snowflake", .blue)
        case "lara.shapes": ("square.on.circle.fill", .indigo)
        case "lara.bounce": ("arrow.up.and.down.and.sparkles", Color(red: 0.81, green: 0.34, blue: 0.03))
        case "lara.cylinder": ("cylinder.fill", .purple)
        case "lara.gravity": ("arrow.down.to.line", .pink)
        case "example.ink": ("drop.fill", .blue)
        default: ("slider.horizontal.3", .teal)
        }
    }
}

struct TweakRow: View {
    let entry: Entry
    let open: Bool
    let isDraftChanged: Bool
    let isApplied: Bool
    let expand: () -> Void
    let edit: (@escaping (inout Library) throws -> Void) -> Void
    let export: () -> Void
    @State private var removing = false
    private var edited: Bool {
        entry.recipe.controls.contains { !$0.id.valuesEqual(entry.value($0), $0.initial) }
    }

    private var stateLabel: String {
        if isDraftChanged { return "Unapplied" }
        if isApplied && entry.enabled { return "Applied" }
        if entry.enabled { return "Not applied" }
        return "Previewing"
    }

    private var stateColor: Color {
        if isDraftChanged { return .orange }
        if isApplied && entry.enabled { return .green }
        if entry.enabled { return .orange }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button(action: expand) {
                    HStack(spacing: 12) {
                        Image(systemName: entry.badge.0)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(entry.badge.1, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        HStack(spacing: 6) {
                            Text(entry.recipe.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isDraftChanged {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                                    .accessibilityLabel("Unapplied change")
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Collapse settings" : "Show settings and preview")
                .accessibilityIdentifier("expand." + entry.id)

                Toggle(entry.recipe.name, isOn: Binding(get: { entry.enabled }, set: { on in
                    edit { $0.enable(entry.id, on) }
                }))
                .labelsHidden()
                .fixedSize()
                .frame(minWidth: 54, minHeight: 44)
                .accessibilityLabel(entry.recipe.name)
                .accessibilityIdentifier("enable." + entry.id)
            }
            if open {
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(entry.id == "example.ink" ? "Example · Grayscale" : entry.recipe.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(stateLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stateColor)
                    }
                    ForEach(entry.recipe.controls) { p in
                        InlineControl(setting: p.id, label: p.label, value: Binding(get: { entry.value(p) }, set: { new in
                            edit { try $0.set(entry.id, p.id, new) }
                        }))
                    }
                    HStack(spacing: 10) {
                        Button("Reset") { edit { $0.reset(entry.id) } }
                            .disabled(!edited)
                        Button("Export", action: export)
                        if !entry.bundled {
                            Spacer(minLength: 0)
                            Button("Remove", role: .destructive) { removing = true }
                                .confirmationDialog("Remove \(entry.recipe.name) and its settings?", isPresented: $removing, titleVisibility: .visible) {
                                    Button("Remove tweak", role: .destructive) { edit { $0.remove(entry.id) } }
                                }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .frame(minHeight: 44)

                    Text("By " + entry.recipe.author)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.bottom, 4)
            }
        }
        .padding(.vertical, 2)
    }
}

struct Creator: View {
    @Environment(\.dismiss) private var dismiss
    let install: (Recipe) async throws -> Void
    @State private var installing = false
    @State private var title = ""
    @State private var author = "Me"
    @State private var summary = ""
    @State private var fields: [Setting] = [.radius]
    @State private var values: [Setting: String] = [:]
    @State private var error: String?

    private func initial(_ key: Setting) -> String {
        switch key.control {
        case .color: return "#4262DB"
        case .toggle: return "true"
        case .slider(let range, _): return String(range.upperBound)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Name", text: $title).accessibilityIdentifier("recipeName")
                    TextField("Author", text: $author)
                    TextField("Description (optional)", text: $summary)
                }
                Section {
                    ForEach(fields, id: \.self) { field in
                        InlineControl(setting: field, label: field.rawValue.capitalized,
                                      value: Binding(get: { values[field] ?? initial(field) }, set: { values[field] = $0 }))
                    }.onDelete { fields.remove(atOffsets: $0) }
                    Menu {
                        ForEach(Setting.allCases.filter { !fields.contains($0) }, id: \.self) { field in
                            Button(field.rawValue.capitalized) { fields.append(field) }
                        }
                    } label: { Label("Add control", systemImage: "plus.circle") }.disabled(fields.count >= 9)
                } header: { Text("Controls") } footer: {
                    Text("Swipe left to remove a control. New tweaks start off and override earlier tweaks when enabled.")
                }
            }
            .navigationTitle("New Tweak").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        do {
                            let params = fields.map { $0.declaration(label: $0.rawValue.capitalized, value: values[$0] ?? initial($0)) }
                            let recipe = try Recipe(id: "local." + UUID().uuidString.lowercased(),
                                name: title.trimmingCharacters(in: .whitespaces), author: author,
                                summary: summary.isEmpty ? "Custom tweak by " + author : summary, params: params)
                            installing = true
                            Task {
                                defer { installing = false }
                                do {
                                    try await install(recipe)
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        } catch { self.error = error.localizedDescription }
                    }.disabled(installing || title.trimmingCharacters(in: .whitespaces).isEmpty || fields.isEmpty)
                }
            }
            .alert("Couldn’t create tweak", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
                Button("OK") {}
            } message: { Text(error ?? "") }
        }
    }
}
#endif
