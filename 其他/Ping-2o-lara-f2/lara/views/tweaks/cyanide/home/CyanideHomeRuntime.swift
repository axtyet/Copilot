//
//  CyanideHomeRuntime.swift
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  Shared helpers for the ported Cyanide Home/SpringBoard/Lock Screen tweaks.
//  Logic adapted from Cyanide (AGPL-3.0, github.com/kolbicz/Cyanide).
//

import SwiftUI

private func chLogTrampoline(_ msg: UnsafePointer<CChar>?) {
    guard let msg else { return }
    let line = String(cString: msg)
    DispatchQueue.main.async {
        laramgr.shared.logmsg(line)
    }
}

enum CyanideHomeRuntime {
    private static var didBootstrap = false
    /// Single serial executor for SpringBoard RemoteCall operations so direct
    /// SnowBoard Lite actions, Tweak Loader runs and Home tweaks never race.
    private static let springBoardQueue = DispatchQueue(label: "com.roooot.lara.springboard-ops", qos: .userInitiated)

    static func bootstrap() {
        if didBootstrap { return }
        didBootstrap = true
        ch_set_log_callback(chLogTrampoline)
    }

    /// Binds the global CHRemote session to lara's current SpringBoard RemoteCall.
    @discardableResult
    static func bind(_ mgr: laramgr) -> Bool {
        bootstrap()
        guard mgr.rcready, !mgr.appInBackground, !mgr.lifecycleTeardownInFlight,
              !mgr.backgroundSuspendInFlight, let proc = mgr.sbProc, !proc.isBroken else {
            return false
        }
        ch_remote_set_session(proc)
        return true
    }

    /// Runs a SpringBoard RemoteCall action on the shared serial executor with
    /// a strongly captured RemoteCall, lifecycle generation check, and the
    /// whole-operation admission/drain gate held for the entire closure.
    static func runSpringBoardWithSession(_ mgr: laramgr, name: String,
                                          work: @escaping (RemoteCall) -> Bool,
                                          completion: @escaping (Bool) -> Void) {
        bootstrap()
        guard mgr.rcready, !mgr.appInBackground, !mgr.lifecycleTeardownInFlight,
              !mgr.backgroundSuspendInFlight, let proc = mgr.sbProc else {
            Alertinator.shared.alert(title: L("RemoteCall Not Ready"),
                                     body: L("Initialize RemoteCall on SpringBoard first (Applying tab)."))
            completion(false)
            return
        }
        if proc.isBroken {
            let reason = proc.lastError ?? L("SpringBoard RemoteCall session is broken; respring or reinitialize.")
            mgr.rcLastError = reason
            mgr.logmsg("(ch) \(name) blocked: \(reason)")
            completion(false)
            return
        }
        let generation = mgr.lifecycleGeneration
        mgr.logmsg("(ch) \(name)...")
        springBoardQueue.async {
            guard mgr.lifecycleGeneration == generation, !proc.isBroken else {
                DispatchQueue.main.async {
                    mgr.logmsg("(ch) \(name) -> skipped (stale or broken session)")
                    completion(false)
                }
                return
            }
            guard ch_remote_begin_operation() else {
                DispatchQueue.main.async {
                    mgr.logmsg("(ch) \(name) -> skipped (session draining)")
                    completion(false)
                }
                return
            }
            defer { ch_remote_end_operation() }
            guard mgr.lifecycleGeneration == generation, !proc.isBroken else {
                DispatchQueue.main.async {
                    mgr.logmsg("(ch) \(name) -> skipped (stale or broken session)")
                    completion(false)
                }
                return
            }
            ch_remote_set_session(proc)
            let workOK = work(proc)
            let broken = proc.isBroken
            let err = broken ? proc.lastError : nil
            let ok = workOK && !broken
            DispatchQueue.main.async {
                let stale = mgr.lifecycleGeneration != generation
                if stale {
                    mgr.logmsg("(ch) \(name) -> stale (lifecycle changed)")
                    completion(false)
                } else {
                    mgr.rcLastError = (err?.isEmpty == false) ? err : nil
                    if !ok, let err, !err.isEmpty {
                        mgr.logmsg("(ch) \(name) -> failed: \(err)")
                    } else {
                        mgr.logmsg("(ch) \(name) -> \(ok ? "ok" : "failed")")
                    }
                    completion(ok)
                }
            }
        }
    }

    /// Runs a SpringBoard RemoteCall action off the main thread and reports the
    /// result on the main thread. The session is bound idempotently on the
    /// shared serial worker thread under the operation gate.
    static func runSpringBoard(_ mgr: laramgr, name: String,
                               work: @escaping () -> Bool,
                               completion: @escaping (Bool) -> Void) {
        runSpringBoardWithSession(mgr, name: name, work: { _ in work() }, completion: completion)
    }

    static func runIntSpringBoard(_ mgr: laramgr, name: String,
                                  work: @escaping () -> Int,
                                  completion: @escaping (Int) -> Void) {
        bootstrap()
        guard mgr.rcready, !mgr.appInBackground, !mgr.lifecycleTeardownInFlight,
              !mgr.backgroundSuspendInFlight, let proc = mgr.sbProc else {
            Alertinator.shared.alert(title: L("RemoteCall Not Ready"),
                                     body: L("Initialize RemoteCall on SpringBoard first (Applying tab)."))
            completion(-1)
            return
        }
        if proc.isBroken {
            let reason = proc.lastError ?? L("SpringBoard RemoteCall session is broken; respring or reinitialize.")
            mgr.rcLastError = reason
            mgr.logmsg("(ch) \(name) blocked: \(reason)")
            completion(-1)
            return
        }
        let generation = mgr.lifecycleGeneration
        mgr.logmsg("(ch) \(name)...")
        springBoardQueue.async {
            guard mgr.lifecycleGeneration == generation, !proc.isBroken,
                  ch_remote_begin_operation() else {
                DispatchQueue.main.async {
                    mgr.logmsg("(ch) \(name) -> skipped (stale, broken or draining session)")
                    completion(-1)
                }
                return
            }
            defer { ch_remote_end_operation() }
            guard mgr.lifecycleGeneration == generation, !proc.isBroken else {
                DispatchQueue.main.async {
                    mgr.logmsg("(ch) \(name) -> skipped (stale or broken session)")
                    completion(-1)
                }
                return
            }
            ch_remote_set_session(proc)
            let workValue = work()
            let broken = proc.isBroken
            let value = broken ? -1 : workValue
            let err = broken ? proc.lastError : nil
            DispatchQueue.main.async {
                let stale = mgr.lifecycleGeneration != generation
                if stale {
                    mgr.logmsg("(ch) \(name) -> stale (lifecycle changed)")
                    completion(-1)
                } else {
                    mgr.rcLastError = (err?.isEmpty == false) ? err : nil
                    mgr.logmsg("(ch) \(name) -> \(value)")
                    completion(value)
                }
            }
        }
    }
}

struct CyanideHomeStatusBanner: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            Section {
                Text(L(text))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

struct CyanideHomeRunButton: View {
    let title: String
    let systemImage: String
    let disabled: Bool
    let running: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: systemImage)
                Text(L(title))
                Spacer()
                if running { ProgressView() }
            }
        }
        .disabled(disabled || running)
    }
}
