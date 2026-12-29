//
//  PlistEditorView.swift
//  lara
//
//  Structured plist editor UI (ported from Cyanide PlistEditorViewController,
//  adapted to lara SwiftUI style, AGPL-3.0).
//

import SwiftUI

struct PlistEditorHomeView: View {
    @State private var path = ""

    private let commonPaths: [(String, String)] = [
        ("GlobalPreferences", "/var/Managed Preferences/mobile/.GlobalPreferences.plist"),
        ("SpringBoard Preferences", "/var/Managed Preferences/mobile/com.apple.springboard.plist"),
        ("Launchd disabled.plist", "/private/var/db/com.apple.xpc.launchd/disabled.plist"),
        ("Screen Time Agent", "/private/var/mobile/Library/Preferences/com.apple.ScreenTimeAgent.plist"),
        ("MobileGestalt Cache", "/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"),
        ("SharedDeviceConfiguration", "/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/SharedDeviceConfiguration.plist")
    ]

    var body: some View {
        List {
            Section {
                TextField("/path/to/file.plist", text: $path)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                NavigationLink(destination: PlistEditorView(path: path)) {
                    Label("Open Path", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                HeaderLabel(text: "Open File", icon: "folder")
            } footer: {
                Text("Edits are written in the file's original format (binary stays binary). A backup is saved before every write.")
            }

            Section {
                ForEach(commonPaths, id: \.1) { name, p in
                    NavigationLink(destination: PlistEditorView(path: p)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            Text(p)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            } header: {
                HeaderLabel(text: "Common Plists", icon: "list.bullet.indent")
            }
        }
        .navigationTitle("Plist Editor")
    }
}

struct PlistEditorView: View {
    let path: String
    @StateObject private var doc: PlistDocument

    init(path: String) {
        self.path = path
        _doc = StateObject(wrappedValue: PlistDocument(path: path))
    }

    var body: some View {
        Group {
            if let error = doc.loadError {
                List {
                    Section {
                        Text(L(error))
                            .foregroundColor(.red)
                    } header: {
                        HeaderLabel(text: "Error", icon: "exclamationmark.triangle")
                    }
                }
            } else {
                PlistContainerScreen(doc: doc, path: [], title: (path as NSString).lastPathComponent)
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PlistRow: Identifiable {
    let id: String
    let key: PlistKey
    let label: String
    let value: Any
    let isContainer: Bool
}

struct PlistContainerScreen: View {
    @ObservedObject var doc: PlistDocument
    let path: [PlistKey]
    let title: String
    @ObservedObject private var mgr = laramgr.shared

    @State private var addType: PlistValueType = .string
    @State private var showAddKey = false
    @State private var newKey = ""
    @State private var addError: String?
    @State private var renamePath: [PlistKey]?
    @State private var renameText = ""
    @State private var renameError: String?

    private var isDict: Bool { doc.container(at: path) is NSMutableDictionary }
    private var isArray: Bool { doc.container(at: path) is NSMutableArray }
    private var canWrite: Bool { doc.canWrite }

    private var rows: [PlistRow] {
        guard let container = doc.container(at: path) else { return [] }
        if let dict = container as? NSMutableDictionary {
            let keys = (dict.allKeys as? [String]) ?? dict.allKeys.map { String(describing: $0) }
            return keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { k in
                let value: Any = dict[k] ?? NSNull()
                return PlistRow(id: "k:" + k, key: .key(k), label: k, value: value, isContainer: isContainer(value))
            }
        }
        if let arr = container as? NSMutableArray {
            return (0..<arr.count).map { i in
                let value: Any = arr[i]
                return PlistRow(id: "i:\(i)", key: .index(i), label: "[\(i)]", value: value, isContainer: isContainer(value))
            }
        }
        return []
    }

    private func isContainer(_ value: Any) -> Bool {
        value is NSDictionary || value is NSMutableDictionary || value is NSArray || value is NSMutableArray
    }

    var body: some View {
        List {
            if path.isEmpty {
                Section {
                    LabeledContent("Path") {
                        Text(doc.path)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    LabeledContent("Format", value: doc.formatName)
                    LabeledContent("State", value: L(doc.dirty ? "Modified" : "Saved"))
                    if let msg = doc.saveMessage, !msg.isEmpty {
                        Text(L(msg))
                            .font(.caption)
                            .foregroundColor(doc.dirty ? .orange : .secondary)
                    }
                    if !canWrite {
                        Text("Sandbox escape or VFS is not ready. Editing is read-only.")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    Button {
                        _ = doc.save()
                    } label: {
                        Label("Save File", systemImage: "square.and.arrow.down")
                    }
                    .disabled(!canWrite)
                    Button {
                        _ = doc.reload()
                    } label: {
                        Label("Reload From Disk", systemImage: "arrow.clockwise")
                    }
                } header: {
                    HeaderLabel(text: "Document", icon: "doc.text")
                }
            }

            Section {
                if rows.isEmpty {
                    Text("Empty container.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(rows) { row in
                        rowView(row)
                    }
                }
                if let addError {
                    Text(addError)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            } header: {
                HeaderLabel(text: path.isEmpty ? "Root" : title, icon: "list.bullet.indent")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if doc.canWrite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(PlistValueType.allCases) { type in
                            Button("Add \(type.rawValue)") {
                                addType = type
                                if isDict {
                                    newKey = "New Key"
                                    addError = nil
                                    showAddKey = true
                                } else {
                                    doc.addItem(to: path, value: type.defaultValue)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(!isDict && !isArray)
                }
            }
        }
        .alert("Add Key", isPresented: $showAddKey) {
            TextField("Key", text: $newKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                if let err = doc.addKey(to: path, key: newKey, value: addType.defaultValue) {
                    addError = err
                } else {
                    addError = nil
                }
            }
        } message: {
            Text("New \(addType.rawValue) key")
        }
        .alert("Rename Key", isPresented: .constant(renamePath != nil)) {
            TextField("Key", text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { renamePath = nil }
            Button("Rename") {
                if let rp = renamePath, let err = doc.renameKey(at: rp, to: renameText) {
                    renameError = err
                } else {
                    renameError = nil
                }
                renamePath = nil
            }
        } message: {
            Text("Enter a new key name")
        }
    }

    @ViewBuilder
    private func rowView(_ row: PlistRow) -> some View {
        let fullPath = path + [row.key]
        if row.isContainer {
            NavigationLink(destination: PlistContainerScreen(doc: doc, path: fullPath, title: row.label)) {
                rowLabel(row)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if doc.canWrite {
                    Button(role: .destructive) {
                        doc.remove(at: fullPath)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        } else {
            NavigationLink(destination: PlistValueEditorView(doc: doc, path: fullPath, title: row.label)) {
                rowLabel(row)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if doc.canWrite {
                    Button(role: .destructive) {
                        doc.remove(at: fullPath)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .contextMenu {
                if doc.canWrite {
                    Button {
                        doc.remove(at: fullPath)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    if case .key = row.key {
                        Button {
                            renameText = row.label
                            renamePath = fullPath
                        } label: {
                            Label("Rename Key", systemImage: "pencil")
                        }
                    }
                }
            }
        }
    }

    private func rowLabel(_ row: PlistRow) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.label)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(PlistDocument.describe(row.value))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }
}

struct PlistValueEditorView: View {
    @ObservedObject var doc: PlistDocument
    let path: [PlistKey]
    let title: String
    @ObservedObject private var mgr = laramgr.shared

    @State private var selectedType: PlistValueType = .string
    @State private var boolValue = false
    @State private var stringValue = ""
    @State private var intText = "0"
    @State private var realText = "0"
    @State private var dataHex = ""
    @State private var dateValue = Date()
    @State private var message: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $selectedType) {
                    ForEach(PlistValueType.allCases) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                switch selectedType {
                case .bool:
                    Toggle("Value", isOn: $boolValue)
                case .string:
                    TextField("Value", text: $stringValue)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                case .integer:
                    TextField("Value", text: $intText)
                        .keyboardType(.numbersAndPunctuation)
                        .monospaced()
                case .real:
                    TextField("Value", text: $realText)
                        .keyboardType(.numbersAndPunctuation)
                        .monospaced()
                case .data:
                    TextEditor(text: $dataHex)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 120)
                case .date:
                    DatePicker("Value", selection: $dateValue)
                }
            } header: {
                HeaderLabel(text: "Value", icon: "pencil")
            } footer: {
                if let message, !message.isEmpty {
                    Text(L(message))
                }
            }

            Section {
                Button {
                    saveValue()
                } label: {
                    Label("Apply Value", systemImage: "checkmark.circle")
                }
                .disabled(!doc.canWrite)
            } footer: {
                Text("Apply updates the in-memory plist. Use Save File on the root screen to write it to disk.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !loaded { loadValue() }
        }
    }

    private func loadValue() {
        loaded = true
        guard let value = doc.value(at: path) else {
            message = "Value no longer exists."
            return
        }
        let type = PlistDocument.type(of: value) ?? .string
        selectedType = type
        switch type {
        case .bool:
            boolValue = (value as? NSNumber)?.boolValue ?? false
        case .string:
            stringValue = PlistDocument.describe(value)
        case .integer:
            intText = (value as? NSNumber)?.stringValue ?? "0"
        case .real:
            realText = (value as? NSNumber)?.stringValue ?? "0"
        case .data:
            let data = (value as? Data) ?? (value as? NSData).map { $0 as Data } ?? Data()
            dataHex = PlistDocument.hexString(data)
        case .date:
            dateValue = (value as? Date) ?? (value as? NSDate).map { $0 as Date } ?? Date()
        }
    }

    private func saveValue() {
        let newValue: Any
        switch selectedType {
        case .bool:
            newValue = NSNumber(value: boolValue)
        case .string:
            newValue = stringValue
        case .integer:
            guard let i = Int64(intText.trimmingCharacters(in: .whitespaces)) else {
                message = "Invalid integer."
                return
            }
            newValue = NSNumber(value: i)
        case .real:
            guard let d = Double(realText.trimmingCharacters(in: .whitespaces)) else {
                message = "Invalid number."
                return
            }
            newValue = NSNumber(value: d)
        case .data:
            guard let data = PlistDocument.parseHex(dataHex) else {
                message = "Invalid hex data."
                return
            }
            newValue = data
        case .date:
            newValue = dateValue
        }
        doc.setValue(newValue, at: path)
        message = "Value updated in memory."
    }
}
