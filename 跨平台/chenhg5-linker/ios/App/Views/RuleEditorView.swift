import SwiftUI

/// Edits a rule, or writes a new one, in a sheet over Settings > Rules.
/// Linker checks it as it is written; only a valid one can be saved.
struct RuleEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The rule and its place in the rules; nil for a new one.
    private let rule: RuleInfo?
    private let index: Int?
    /// The form can write the rule; else it is edited as text.
    private let formed: Bool

    @State private var types: RuleTypes?
    @State private var asText: Bool
    @State private var written: String
    @State private var form: RuleForm
    @State private var top = true
    @State private var checked: (line: String, result: RuleCheckResult)?

    init(rule: RuleInfo? = nil, index: Int? = nil, types: RuleTypes? = nil) {
        let form = rule.flatMap(RuleEdit.form)
        self.rule = rule
        self.index = index
        formed = rule == nil || form != nil
        _types = State(initialValue: types)
        _asText = State(initialValue: rule != nil && form == nil)
        _written = State(initialValue: rule?.line ?? "")
        _form = State(initialValue: form ?? RuleForm())
    }

    private var offered: [RuleTypeInfo] { types.map { RuleEdit.types($0, current: rule == nil ? nil : form.type) } ?? [] }
    private var info: RuleTypeInfo? { types?.types.first { $0.type == form.type } }
    private var line: String { asText ? written.trimmingCharacters(in: .whitespacesAndNewlines) : form.line }
    private var complete: Bool { asText ? !line.isEmpty : form.complete }
    /// What Linker says about exactly this line.
    private var result: RuleCheckResult? { complete && checked?.line == line ? checked?.result : nil }

    var body: some View {
        NavigationStack {
            Form {
                // A rule the form cannot write stays text.
                if formed {
                    Section {
                        LinkerSegmented(
                            options: [SegmentOption(value: false, label: Words.ui("rules.modeForm")), SegmentOption(value: true, label: Words.ui("rules.modeText"))],
                            selection: asText
                        ) { on in
                            if on, !asText, form.complete { written = form.line }
                            asText = on
                        }
                        .listRowInsets(EdgeInsets(top: Space.s, leading: Space.s, bottom: Space.s, trailing: Space.s))
                    }
                    .panelRows()
                }
                if asText {
                    textFields
                } else {
                    formFields
                }
                if rule == nil {
                    Section(Words.ui("rules.where")) {
                        Picker(Words.ui("rules.where"), selection: $top) {
                            Text(Words.ui("rules.whereTop")).tag(true)
                            Text(Words.ui("rules.whereBottom")).tag(false)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .panelRows()
                }
                if complete {
                    Section { verdict }.listRowBackground(Color.clear)
                }
            }
            .linkerList()
            .navigationTitle(rule == nil ? Words.ui("rules.new") : Words.ui("rules.edit", ["n": String((index ?? 0) + 1)]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Words.ui("phone.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.busy {
                        ProgressView()
                    } else {
                        Button(Words.ui("rules.save")) { model.saveRule(line, at: index, top: top) { dismiss() } }
                            .disabled(result?.ok != true || line == rule?.line)
                    }
                }
            }
        }
        .toastHost()
        .task { if types == nil { types = await model.ruleTypes() } }
        .task(id: complete ? line : "") {
            guard complete else { return }
            let line = line
            // Typing goes on: only the last line is asked about.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let r = await model.checkRule(line, at: index)
            if !Task.isCancelled { checked = (line, r) }
        }
    }

    private var textFields: some View {
        Section(Words.ui("rules.line")) {
            TextField("DOMAIN-SUFFIX,example.com,Proxy", text: $written, axis: .vertical)
                .font(.callout.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .panelRows()
    }

    @ViewBuilder
    private var formFields: some View {
        if !form.isFinal {
            Section {
                Picker(Words.ui("rules.type"), selection: Binding(get: { form.type }, set: { t in
                    form.type = t
                    form.value = ""
                    form.noResolve = false
                })) {
                    ForEach(offered, id: \.type) { Text(verbatim: $0.type).tag($0.type) }
                }
                if info?.kind == "ruleset" {
                    pick(Words.ui("rules.value"), on: Words.ui("rules.value"), form.value, types?.ruleSets ?? []) { form.value = $0 }
                } else {
                    TextField(info?.example ?? Words.ui("rules.value"), text: $form.value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Words.ui("rules.value"))
                }
            }
            .panelRows()
        }
        Section {
            pick(Words.ui(form.isFinal ? "rules.finalGoes" : "rules.goes"), on: Words.ui("rules.goes"), form.policy, types?.policies ?? []) { form.policy = $0 }
        }
        .panelRows()
        if info?.noResolve == true {
            Section {
                Toggle(isOn: $form.noResolve) { Text(verbatim: "no-resolve") }
            } footer: {
                Text(Words.ui("rules.noResolveHint"))
            }
            .panelRows()
        }
    }

    /// A row whose value is picked from a list on its own page, titled page.
    private func pick(_ title: String, on page: String, _ value: String, _ options: [String], choose: @escaping (String) -> Void) -> some View {
        NavigationLink {
            PickOne(title: page, options: options, chosen: value, choose: choose)
        } label: {
            LabeledContent(title, value: value.isEmpty ? "—" : value)
        }
    }

    @ViewBuilder
    private var verdict: some View {
        if let result {
            if result.ok {
                Text(Words.ui("rules.valid")).font(.lkCaption).foregroundStyle(Palette.good)
            } else {
                Text([result.error, result.suggestion].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
                    .font(.lkCaption).foregroundStyle(Palette.bad)
            }
        } else {
            Text(Words.ui("rules.checking")).font(.lkCaption).foregroundStyle(Palette.muted)
        }
    }
}

/// Picks one of many: every group and line, or the rule lists.
private struct PickOne: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.linkerAccent) private var accent
    let title: String
    let options: [String]
    let chosen: String
    let choose: (String) -> Void
    @State private var query = ""

    private var shown: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? options : options.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            Section {
                ForEach(shown, id: \.self) { o in
                    Button {
                        choose(o)
                        dismiss()
                    } label: {
                        HStack {
                            Text(verbatim: o).foregroundStyle(Palette.fg)
                            Spacer()
                            if o == chosen { Image(systemName: "checkmark").foregroundStyle(accent.ink) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(o == chosen ? .isSelected : [])
                }
            }
            .panelRows()
        }
        .linkerList()
        .searchable(text: $query, prompt: Words.ui("phone.search"))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
