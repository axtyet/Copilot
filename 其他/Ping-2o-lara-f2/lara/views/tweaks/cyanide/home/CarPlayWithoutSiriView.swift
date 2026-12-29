//
//  CarPlayWithoutSiriView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//
//  CarPlay without Siri: lifts the "CarPlay Not Available — enable Siri"
//  lock-out for the current CarPlay connection while Siri stays off.
//  Supports cyanide://carplay (and lara://carplay) URLs plus a Shortcuts
//  AppIntent; integration snippets are in PORT_NOTES.md.
//

import SwiftUI
import Combine
import AppIntents
import UIKit

struct CarPlayWithoutSiriView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_carplay_enabled") private var enabled: Bool = true
    @AppStorage("ch_carplay_auto") private var autoApply: Bool = false
    @State private var running = false
    @State private var connected = false
    @State private var status = ""
    @State private var appliedForConnection = false

    private let timer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "CarPlay without Siri", icon: "car.fill"),
                    footer: Text("Since iOS 18, CarPlay refuses to start while Siri is off. This attaches to the running CarPlay process, makes DBSiriMonitor answer YES and asks it to re-check. CarPlay restarts on every connection, so the lift is one-time per connection: tap the button while the car shows \"CarPlay Not Available\". Siri itself stays off. Needs kernel access from an earlier Run.")) {
                Toggle("Enabled", isOn: $enabled)
                Toggle("Auto-Apply on Connection (while lara is open)", isOn: $autoApply)
                HStack {
                    Text(L("CarPlay Process"))
                    Spacer()
                    Text(L(connected ? "Connected" : "Not Connected"))
                        .foregroundColor(connected ? .green : .secondary)
                }
                CyanideHomeRunButton(title: "Lift CarPlay Lock-out", systemImage: "car.fill",
                                     disabled: !enabled || !mgr.dsready, running: running) {
                    lift(manual: true)
                }
            }
            Section(header: HeaderLabel(text: "Automation", icon: "link")) {
                Text(L("URL: cyanide://carplay or lara://carplay"))
                    .font(.footnote)
                    .textSelection(.enabled)
                Text(L("Shortcuts action: \"CarPlay without Siri\" (requires lara already running with kernel access)."))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("CarPlay without Siri")
        .onAppear {
            CyanideHomeRuntime.bootstrap()
            connected = mgr.dsready ? ch_carplay_connected() : false
        }
        .onReceive(timer) { _ in
            let nowConnected = mgr.dsready ? ch_carplay_connected() : false
            connected = nowConnected
            if !nowConnected { appliedForConnection = false }
            if autoApply && enabled && nowConnected && !appliedForConnection && !running && mgr.dsready {
                appliedForConnection = true
                lift(manual: false)
            }
        }
    }

    private func lift(manual: Bool) {
        guard mgr.dsready else {
            status = L("Kernel access is not ready. Run the exploit first.")
            if manual { Alertinator.shared.alert(title: "CarPlay without Siri", body: status) }
            return
        }
        running = true
        status = L("Lifting the CarPlay Siri lock-out…")
        mgr.logmsg("(ch) CarPlay without Siri requested")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Int(ch_carplay_apply())
            DispatchQueue.main.async {
                running = false
                switch result {
                case 0:
                    status = L("CarPlay works without Siri until the car disconnects.")
                case 1:
                    status = L("CarPlay isn't connected right now. Apply again while the car shows \"CarPlay Not Available\".")
                case 2:
                    status = L("This iOS version has no CarPlay Siri check. Nothing changed.")
                default:
                    status = L("CarPlay didn't change. Check the log.")
                }
                mgr.logmsg("(ch) CarPlay without Siri -> \(result)")
                if manual { Alertinator.shared.alert(title: "CarPlay without Siri", body: status) }
            }
        }
    }
}

enum CyanideHomeURLHandler {
    /// Call from lara.swift `.onOpenURL { CyanideHomeURLHandler.handle($0) }`.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        guard (scheme == "cyanide" || scheme == "lara") && host == "carplay" else { return false }
        let mgr = laramgr.shared
        guard mgr.dsready else {
            Alertinator.shared.alert(title: "CarPlay without Siri",
                                     body: "Kernel access is not ready. Open lara, run the exploit once, then try again.")
            return true
        }
        mgr.logmsg("(ch) CarPlay URL requested")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Int(ch_carplay_apply())
            DispatchQueue.main.async {
                let msg: String
                switch result {
                case 0: msg = "CarPlay works without Siri until the car disconnects."
                case 1: msg = "CarPlay isn't connected."
                case 2: msg = "This iOS version has no CarPlay Siri check."
                default: msg = "CarPlay didn't change. Check the log."
                }
                mgr.logmsg("(ch) CarPlay URL -> \(result)")
                Alertinator.shared.alert(title: "CarPlay without Siri", body: msg)
            }
        }
        return true
    }
}

@available(iOS 16.0, *)
struct CarPlayWithoutSiriIntent: AppIntent {
    static var title: LocalizedStringResource = "CarPlay without Siri"
    static var description = IntentDescription("Lifts the CarPlay Siri lock-out for the current connection.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mgr = await MainActor.run { laramgr.shared }
        let ready = await MainActor.run { mgr.dsready }
        guard ready else {
            return .result(dialog: "Open lara and run the exploit once before using this action.")
        }
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Int(ch_carplay_apply()))
            }
        }
        let msg: String
        switch result {
        case 0: msg = "CarPlay works without Siri until the car disconnects."
        case 1: msg = "CarPlay isn't connected."
        case 2: msg = "This iOS version has no CarPlay Siri check."
        default: msg = "CarPlay didn't change. Check the lara log."
        }
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
struct CyanideHomeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CarPlayWithoutSiriIntent(),
                    phrases: ["Lift CarPlay lock-out with \(.applicationName)"],
                    shortTitle: "CarPlay without Siri",
                    systemImageName: "car.fill")
    }
}
