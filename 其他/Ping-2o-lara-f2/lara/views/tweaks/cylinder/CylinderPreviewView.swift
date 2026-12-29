//
//  CylinderPreviewView.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  In-app page preview: runs the selected Lua effects through the embedded
//  Lua 5.5.1 runtime + synthetic CLPageContext and renders the resulting
//  transforms/positions/alpha for a drag-controlled page offset.
//

import SwiftUI
import Combine
import QuartzCore

final class CylinderPreviewController: ObservableObject {
    @Published var entries: [CylinderLuaEntry] = []
    @Published var status: String = ""
    @Published var errorLog: String = ""
    @Published var printLog: String = ""
    @Published var loadedCount: Int = 0

    private var engine: CylinderLuaEngine?

    func rebuild(effects: [CylinderEffect], randomize: Bool) {
        let paths = effects.map { $0.path }
        engine = CylinderLuaEngine(paths: paths, randomize: randomize)
        loadedCount = engine?.loadedCount ?? 0
        errorLog = engine?.errorLog ?? ""
        printLog = engine?.printLog ?? ""
        if engine == nil {
            status = "Failed to create the Lua state."
            entries = []
        } else if effects.isEmpty {
            status = "No effects selected. Select effects in the Effects Library."
        } else if loadedCount == 0 {
            status = "None of the selected scripts loaded. See Errors below."
        } else {
            status = "Loaded \(loadedCount) of \(paths.count) selected script(s)."
        }
    }

    func run(offsetPercent: Double, seed: UInt32) {
        guard let engine else {
            entries = []
            return
        }
        engine.runFrame(offset: offsetPercent * 390.0, seed: seed)
        entries = engine.entries()
        loadedCount = engine.loadedCount
        errorLog = engine.errorLog
        printLog = engine.printLog
        if loadedCount == 0 && !errorLog.isEmpty {
            status = "All selected scripts failed; see Errors below."
        }
    }

    func clearLogs() {
        engine?.clearLogs()
        errorLog = ""
        printLog = ""
    }
}

struct CylinderPreviewView: View {
    @ObservedObject var prefs: CylinderPrefs
    @ObservedObject var catalog: CylinderCatalogModel

    @StateObject private var controller = CylinderPreviewController()
    @State private var offsetPercent: Double = 0.35
    @State private var playing = false
    @State private var direction: Double = 1.0
    @State private var seed: UInt32 = 1
    @State private var lastSignature = ""

    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()
    private let pageWidth = 390.0
    private let pageHeight = 844.0
    private let columns = 4
    private let rows = 6
    private let iconCount = 24

    private let iconColors: [Color] = [
        .blue, .green, .orange, .pink, .purple, .teal, .indigo, .red
    ]

    private var selectedEffects: [CylinderEffect] {
        prefs.selected.compactMap { ref in
            guard let name = ref["effect"], let folder = ref["effectFolder"] else { return nil }
            return catalog.effects.first { $0.name == name && $0.folder == folder }
        }
    }

    private var signature: String {
        let ids = selectedEffects.map { $0.id }.joined(separator: "|")
        return "\(ids)#\(prefs.randomized ? 1 : 0)"
    }

    private var iconSide: Double {
        let side = min(pageWidth / Double(columns), pageHeight / Double(rows)) * 0.62
        return min(max(side, 36.0), 72.0)
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Page Preview", icon: "rectangle.portrait.and.arrow.right"),
                    footer: Text("Runs the real bundled Cylinder Lua scripts in lara with embedded Lua 5.5.1 on a synthetic 4×6 icon page. This is an in-app preview/validator; the live SpringBoard animation hook is documented on the SpringBoard Apply & Hooks screen.")) {
                previewCanvas
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

                HStack {
                    Text(L("Offset"))
                    Slider(value: $offsetPercent, in: -1...1, step: 0.01)
                    Text(String(format: "%+.2f×", offsetPercent))
                        .font(.caption.monospacedDigit())
                        .frame(width: 56, alignment: .trailing)
                }

                HStack(spacing: 12) {
                    Button {
                        playing.toggle()
                    } label: {
                        Label(playing ? "Pause" : "Animate", systemImage: playing ? "pause.fill" : "play.fill")
                    }
                    Button {
                        offsetPercent = 0
                        controller.run(offsetPercent: 0, seed: seed)
                    } label: {
                        Label("Center", systemImage: "scope")
                    }
                    Button {
                        offsetPercent = 0.35
                        controller.run(offsetPercent: 0.35, seed: seed)
                    } label: {
                        Label("Reset Offset", systemImage: "arrow.counterclockwise")
                    }
                }
                .buttonStyle(.bordered)

                Stepper(value: $seed, in: 1...9999) {
                    HStack {
                        Text(L("Random Seed"))
                        Spacer()
                        Text("\(seed)").monospacedDigit().foregroundColor(.secondary)
                    }
                }
            }

            Section(header: HeaderLabel(text: "Status", icon: "info.circle")) {
                HStack {
                    Text(L("Scripts Loaded"))
                    Spacer()
                    Text("\(controller.loadedCount) / \(selectedEffects.count)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
                Text(controller.status)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                if !controller.errorLog.isEmpty {
                    Button(role: .destructive) {
                        controller.clearLogs()
                    } label: {
                        Text(L("Clear Logs"))
                    }
                }
            }

            if !controller.errorLog.isEmpty {
                Section(header: HeaderLabel(text: "Errors", icon: "exclamationmark.triangle")) {
                    Text(controller.errorLog)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.red)
                        .textSelection(.enabled)
                }
            }

            if !controller.printLog.isEmpty {
                Section(header: HeaderLabel(text: "print() / popup()", icon: "text.alignleft")) {
                    Text(controller.printLog)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Lua Preview")
        .onAppear {
            lastSignature = signature
            rebuildAndRun()
        }
        .onChange(of: signature) { _ in
            lastSignature = signature
            rebuildAndRun()
        }
        .onChange(of: offsetPercent) { newValue in
            controller.run(offsetPercent: newValue, seed: seed)
        }
        .onChange(of: seed) { newValue in
            controller.run(offsetPercent: offsetPercent, seed: newValue)
        }
        .onReceive(timer) { _ in
            guard playing else { return }
            var next = offsetPercent + 0.025 * direction
            if next > 1.0 { next = 1.0; direction = -1.0 }
            if next < -1.0 { next = -1.0; direction = 1.0 }
            offsetPercent = next
        }
        .onDisappear { playing = false }
    }

    private func rebuildAndRun() {
        controller.rebuild(effects: selectedEffects, randomize: prefs.randomized)
        controller.run(offsetPercent: offsetPercent, seed: seed)
    }

    private var previewCanvas: some View {
        let entries = controller.entries
        let page = entries.first(where: { $0.isPage })
        let icons = entries.filter { !$0.isPage }
        return GeometryReader { geo in
            let scale = min(geo.size.width / pageWidth, geo.size.height / pageHeight)
            ZStack(alignment: .topLeading) {
                ZStack {
                    RoundedRectangle(cornerRadius: 28)
                        .fill(Color.secondary.opacity(0.10))
                    ForEach(Array(icons.enumerated()), id: \.offset) { index, icon in
                        RoundedRectangle(cornerRadius: 14)
                            .fill(iconColors[index % iconColors.count])
                            .frame(width: iconSide, height: iconSide)
                            .projectionEffect(ProjectionTransform(icon.transform))
                            .opacity(max(0, min(1, icon.alpha)))
                            .position(x: icon.position.x, y: icon.position.y)
                    }
                }
                .frame(width: pageWidth, height: pageHeight)
                .projectionEffect(ProjectionTransform(page?.transform ?? CATransform3DIdentity))
                .offset(x: (page?.position.x ?? pageWidth / 2) - pageWidth / 2,
                        y: (page?.position.y ?? pageHeight / 2) - pageHeight / 2)
                .scaleEffect(scale, anchor: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 430)
        .background(Color.secondary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
