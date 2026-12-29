//
//  SizeAnalyzerView.swift
//  lara
//
//  Folder size analyzer (File Browser enhancement inspired by Cyanide's
//  folder size breakdown, using lara's Swift scanner).
//

import SwiftUI

private struct SizeEntry: Identifiable {
    let id = UUID()
    let name: String
    let path: String
    let isDir: Bool
    let bytes: UInt64
}

struct SizeAnalyzerView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var root = "/private/var/mobile/Containers/Data/Application"
    @State private var entries: [SizeEntry] = []
    @State private var scanning = false
    @State private var status: String?

    var body: some View {
        List {
            Section {
                TextField("/path/to/folder", text: $root)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    scan()
                } label: {
                    HStack {
                        Label("Scan Folder", systemImage: "magnifyingglass")
                        Spacer()
                        if scanning { ProgressView() }
                    }
                }
                .disabled(!mgr.sbxready || scanning || root.isEmpty)
                if root != "/" {
                    Button {
                        root = (root as NSString).deletingLastPathComponent
                        if root.isEmpty { root = "/" }
                        scan()
                    } label: {
                        Label("Up One Level", systemImage: "arrow.up")
                    }
                    .disabled(scanning)
                }
                if let status, !status.isEmpty {
                    Text(L(status))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } header: {
                HeaderLabel(text: "Folder", icon: "chart.pie.fill")
            } footer: {
                Text("Shows immediate children of the selected folder sorted by recursive size. Tap a folder to drill into it. Requires the sandbox escape.")
            }

            Section {
                if entries.isEmpty && !scanning {
                    Text("No entries.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(entries) { entry in
                        let fraction = entries.first?.bytes ?? 0 > 0 ? Double(entry.bytes) / Double(max(entries.first?.bytes ?? 1, 1)) : 0
                        Button {
                            if entry.isDir {
                                root = entry.path
                                scan()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: entry.isDir ? "folder" : "doc")
                                    Text(entry.name)
                                        .lineLimit(1)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Text(cyFormatBytes(entry.bytes))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundColor(.secondary)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(Color.secondary.opacity(0.15))
                                        RoundedRectangle(cornerRadius: 3)
                                            .fill(Color.accentColor.opacity(0.65))
                                            .frame(width: max(2, geo.size.width * CGFloat(fraction)))
                                    }
                                }
                                .frame(height: 5)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!entry.isDir)
                    }
                }
            } header: {
                HeaderLabel(text: "Entries", icon: "list.number")
            }
        }
        .navigationTitle("Size Analyzer")
        .onAppear {
            if mgr.sbxready && entries.isEmpty { scan() }
        }
    }

    private func scan() {
        guard mgr.sbxready, !scanning else { return }
        let base = root
        scanning = true
        status = "Scanning \(base)..."
        entries = []
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var list: [SizeEntry] = []
            if let names = try? fm.contentsOfDirectory(atPath: base) {
                for name in names.prefix(250) {
                    let full = base == "/" ? "/" + name : base + "/" + name
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: full, isDirectory: &isDir) else { continue }
                    let size = CyanideAppScanner.directorySize(full, maxEntries: 60000, maxSeconds: 4.0)
                    list.append(SizeEntry(name: name, path: full, isDir: isDir.boolValue, bytes: size.bytes))
                }
            }
            list.sort { $0.bytes > $1.bytes }
            DispatchQueue.main.async {
                entries = Array(list.prefix(100))
                scanning = false
                status = entries.isEmpty ? "No entries could be read." : "Scanned \(base): \(entries.count) entries."
            }
        }
    }
}
