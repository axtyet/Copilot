//
//  QuickLoaderView.swift
//  lara
//
//  Local JavaScript tweak runner UI (ported from Cyanide QuickLoader, AGPL-3.0).
//

import SwiftUI
import UniformTypeIdentifiers

struct QuickLoaderView: View {
    @ObservedObject private var mgr = laramgr.shared
    @ObservedObject private var runtime = QuickLoaderRuntime.shared

    @State private var scriptName = ""
    @State private var rawScript = ""
    @State private var values: [String: String] = [:]
    @State private var params: [JSTweakParam] = []
    @State private var status: String?
    @State private var showEditor = false
    @State private var editorText = ""
    @State private var showImporter = false
    @State private var lastRunOK: Bool?
    @State private var loading = false

    private var canRun: Bool {
        !rawScript.isEmpty && mgr.rcready && !runtime.running && !loading
    }

    var body: some View {
        List {
            Section {
                if !mgr.dsready {
                    Text("Kernel R/W is not ready. Run the exploit first.")
                        .foregroundColor(.secondary)
                } else if !mgr.rcready {
                    Text("RemoteCall is not ready. Initialize it to execute JavaScript tweaks against SpringBoard.")
                        .foregroundColor(.secondary)
                    Button {
                        mgr.rcinit(process: "SpringBoard", migbypass: false)
                    } label: {
                        Text(mgr.rcrunning ? "Initializing RemoteCall..." : "Initialize RemoteCall")
                    }
                    .disabled(mgr.rcrunning)
                } else {
                    Label("RemoteCall ready", systemImage: "checkmark.circle")
                        .foregroundColor(.green)
                }
                HStack {
                    Text("Script")
                    Spacer()
                    Text(scriptName.isEmpty ? "None" : scriptName)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack {
                    Text("Source")
                    Spacer()
                    Text(L(QuickLoaderStore.isDrivenByRepo ? "Repo tweak" : "Local file"))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("State")
                    Spacer()
                    Text(L(runtime.running ? "Running" : "Stopped"))
                        .foregroundColor(runtime.running ? .green : .secondary)
                }
            } header: {
                HeaderLabel(text: "Status", icon: "bolt.fill")
            } footer: {
                if let status, !status.isEmpty {
                    Text(L(status))
                }
            }

            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("Select .js File", systemImage: "doc.badge.plus")
                }
                .disabled(loading)

                Button {
                    editorText = rawScript
                    showEditor = true
                } label: {
                    Label(rawScript.isEmpty ? "Paste Script" : "Edit Script", systemImage: "square.and.pencil")
                }

                Button(role: .destructive) {
                    QuickLoaderStore.clear()
                    QuickLoaderRuntime.shared.stop()
                    scriptName = ""
                    rawScript = ""
                    values = [:]
                    params = []
                    lastRunOK = nil
                    status = "Cleared."
                    mgr.logmsg("(quickloader) cleared script slot")
                } label: {
                    Label("Clear Script", systemImage: "trash")
                }
                .disabled(rawScript.isEmpty && !runtime.running)
            } header: {
                HeaderLabel(text: "Script", icon: "doc.text")
            } footer: {
                Text("Scripts run locally in JavaScriptCore. Only load scripts you trust: they have the same RemoteCall access as lara.")
            }

            if !params.isEmpty {
                Section {
                    ForEach(params) { param in
                        JSTweakParamControl(param: param, values: $values)
                    }
                    Button {
                        QuickLoaderStore.values = values
                        status = "Saved parameter values."
                    } label: {
                        Label("Save Parameters", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    HeaderLabel(text: "Parameters", icon: "slider.horizontal.3")
                }
            }

            Section {
                Button {
                    run()
                } label: {
                    HStack {
                        Text(runtime.running ? "Restart Script" : "Run Script")
                        Spacer()
                        if loading { ProgressView() }
                    }
                }
                .disabled(!canRun)

                Button(role: .destructive) {
                    QuickLoaderRuntime.shared.stop {
                        status = "Stopped."
                        mgr.logmsg("(quickloader) stopped")
                    }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(!runtime.running)
            } header: {
                HeaderLabel(text: "Actions", icon: "play.fill")
            }

            if let lastRunOK {
                Section {
                    Text(L(lastRunOK ? "Last run completed." : "Last run failed. Check the log."))
                        .foregroundColor(lastRunOK ? .green : .red)
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("QuickLoader")
        .onAppear {
            loadFromStore()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [UTType(filenameExtension: "js") ?? .plainText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .sheet(isPresented: $showEditor) {
            NavigationStack {
                TextEditor(text: $editorText)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(4)
                    .navigationTitle("Edit Script")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showEditor = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                rawScript = editorText
                                if scriptName.isEmpty { scriptName = "local.js" }
                                parseParams()
                                showEditor = false
                            }
                        }
                    }
            }
        }
    }

    private func loadFromStore() {
        scriptName = QuickLoaderStore.scriptName
        rawScript = QuickLoaderStore.rawScript
        values = QuickLoaderStore.values
        parseParams()
    }

    private func parseParams() {
        params = JSTweakParams.parse(rawScript)
        values = JSTweakParams.defaultValues(for: params, existing: values)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            status = "Import failed: \(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            loading = true
            defer { loading = false }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                scriptName = url.lastPathComponent
                rawScript = text
                values = [:]
                parseParams()
                status = "Loaded \(url.lastPathComponent) (\(text.count) chars)."
                mgr.logmsg("(quickloader) loaded local script: \(url.lastPathComponent)")
            } catch {
                status = "Could not read script: \(error.localizedDescription)"
            }
        }
    }

    private func run() {
        guard canRun else { return }
        QuickLoaderStore.values = values
        guard QuickLoaderStore.saveLocalScript(name: scriptName, rawScript: rawScript, values: values) else {
            status = "Script is empty or invalid."
            return
        }
        loading = true
        lastRunOK = nil
        status = "Running \(scriptName)..."
        let compiled = JSTweakParams.compile(script: rawScript, values: values)
        values = compiled.values
        QuickLoaderRuntime.shared.run(script: rawScript, name: scriptName, values: values) { ok in
            loading = false
            lastRunOK = ok
            status = ok ? "Execution complete." : "Execution failed. Check the log."
        }
    }
}

struct JSTweakParamControl: View {
    let param: JSTweakParam
    @Binding var values: [String: String]

    var body: some View {
        switch param.type {
        case .toggle:
            Toggle(param.label, isOn: Binding(
                get: { JSTweakParams.boolValue(values[param.name] ?? param.defaultValue) },
                set: { values[param.name] = $0 ? "true" : "false" }
            ))
        case .text, .color:
            HStack {
                Text(param.label)
                Spacer()
                TextField(param.defaultValue, text: Binding(
                    get: { values[param.name] ?? param.defaultValue },
                    set: { values[param.name] = $0 }
                ))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(.secondary)
            }
        case .slider:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(param.label)
                    Spacer()
                    Text(values[param.name] ?? param.defaultValue)
                        .foregroundColor(.secondary)
                        .monospaced()
                }
                if let lo = param.rangeMin, let hi = param.rangeMax, hi > lo {
                    Slider(value: Binding(
                        get: { Double(values[param.name] ?? param.defaultValue) ?? lo },
                        set: { values[param.name] = String(format: "%.2f", $0) }
                    ), in: lo...hi)
                }
            }
        case .number:
            HStack {
                Text(param.label)
                Spacer()
                TextField(param.defaultValue, text: Binding(
                    get: { values[param.name] ?? param.defaultValue },
                    set: { values[param.name] = $0 }
                ))
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.secondary)
                .monospaced()
            }
        }
    }
}
