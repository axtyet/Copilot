//
//  JSTweakEngine.swift
//  lara
//
//  JavaScriptCore runner for QuickLoader / RepoTweaks scripts.
//  Uses lara's existing RemoteCall primitives (remote_sel / remote_getClass /
//  remote_msg / remote_NSString) and lara's VFS page-zero primitive.
//  Timer/queue lifecycle follows Cyanide's QuickLoader (AGPL-3.0).
//

import Foundation
import JavaScriptCore

let cyRemoteLock = NSRecursiveLock()
private let cyMaterialKitAssetsPath = "/System/Library/PrivateFrameworks/MaterialKit.framework/Assets.car"

final class JSTweakEngine {
    private let label: String
    private let queue: DispatchQueue
    private let stateLock = NSRecursiveLock()
    private var generation: UInt64 = 1
    private var shuttingDown = false
    private var context: JSContext?
    private var timers: [Int: DispatchSourceTimer] = [:]
    private var nextTimerID = 0
    private var values: [String: String] = [:]
    private var selCache: [String: UInt64] = [:]
    private var classCache: [String: UInt64] = [:]
    private var logHandler: ((String) -> Void)?

    init(label: String) {
        self.label = label
        self.queue = DispatchQueue(label: "com.roooot.lara.jstweak.\(label)")
        self.logHandler = { message in
            laramgr.shared.logmsg("(js) \(message)")
        }
    }

    deinit {
        cancelAllTimers()
    }

    var hasActiveTimers: Bool {
        withState { !timers.isEmpty }
    }

    func setLogHandler(_ handler: @escaping (String) -> Void) {
        logHandler = handler
    }

    private func log(_ message: String) {
        if let handler = logHandler {
            handler(message)
        } else {
            cyLog("[\(label)] \(message)")
        }
    }

    private func withState<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func isActive(_ gen: UInt64) -> Bool {
        withState { !shuttingDown && generation == gen }
    }

    private func cancelAllTimers() {
        stateLock.lock()
        let sources = timers.values
        timers.removeAll()
        stateLock.unlock()
        for source in sources {
            source.cancel()
        }
    }

    private func bumpGeneration(shuttingDown down: Bool) -> UInt64 {
        stateLock.lock()
        generation &+= 1
        if generation == 0 { generation = 1 }
        shuttingDown = down
        let gen = generation
        stateLock.unlock()
        return gen
    }

    func run(script: String, name: String, values: [String: String], completion: ((Bool) -> Void)? = nil) {
        let gen = bumpGeneration(shuttingDown: false)
        withState {
            self.values = values
            self.selCache.removeAll()
            self.classCache.removeAll()
        }
        cancelAllTimers()
        queue.async { [weak self] in
            guard let self else { return }
            guard self.isActive(gen) else { return }
            self.log("[\(name)] initializing JS environment")
            let ctx = JSContext()
            guard let ctx else {
                self.log("[\(name)] failed to create JSContext")
                DispatchQueue.main.async { completion?(false) }
                return
            }
            ctx.exceptionHandler = { _, exception in
                self.log("[\(name)] JS ERROR: \(exception?.toString() ?? "unknown")")
            }
            self.installBridge(into: ctx, gen: gen, name: name)
            self.withState { self.context = ctx }
            self.log("[\(name)] executing script")
            _ = ctx.evaluateScript(script)
            let failed = ctx.exception != nil
            if failed {
                self.log("[\(name)] execution failed")
            } else {
                self.log("[\(name)] execution complete")
            }
            DispatchQueue.main.async { completion?(!failed) }
        }
    }

    func stop(completion: (() -> Void)? = nil) {
        let gen = bumpGeneration(shuttingDown: true)
        cancelAllTimers()
        withState {
            self.selCache.removeAll()
            self.classCache.removeAll()
        }
        queue.async { [weak self] in
            guard let self else { return }
            if self.withState({ self.generation == gen }) {
                self.withState {
                    self.context = nil
                }
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    // MARK: - Bridge

    private func install<T>(_ name: String, _ block: T, in ctx: JSContext) {
        ctx.setObject(unsafeBitCast(block, to: AnyObject.self), forKeyedSubscript: name as NSString)
    }

    private func jsToU64(_ value: JSValue?) -> UInt64 {
        guard let value else { return 0 }
        if value.isString {
            let text = (value.toString() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.lowercased().hasPrefix("0x") {
                return UInt64(text.dropFirst(2), radix: 16) ?? 0
            }
            return UInt64(text, radix: 16) ?? 0
        }
        if value.isNumber {
            let d = value.toDouble()
            if !d.isFinite || d < 0 { return 0 }
            return UInt64(d)
        }
        return 0
    }

    private func jsString(_ value: JSValue?) -> String {
        guard let value else { return "" }
        if value.isString || value.isNumber { return value.toString() ?? "" }
        return ""
    }

    private func hexString(_ value: UInt64) -> String {
        String(format: "0x%llx", value)
    }

    private func activeRemote() -> (RemoteCall, UInt64)? {
        let mgr = laramgr.shared
        guard mgr.dsready, mgr.rcready, let proc = mgr.sbProc else { return nil }
        return (proc, 0)
    }

    private func remoteSelector(_ proc: RemoteCall, _ name: String) -> UInt64 {
        if let cached = withState({ selCache[name] }) { return cached }
        let sel = name.withCString { remote_sel(proc, $0) }
        if sel != 0 { withState { selCache[name] = sel } }
        return sel
    }

    private func remoteClass(_ proc: RemoteCall, _ name: String) -> UInt64 {
        if let cached = withState({ classCache[name] }) { return cached }
        let cls = name.withCString { remote_getClass(proc, $0) }
        if cls != 0 { withState { classCache[name] = cls } }
        return cls
    }

    private func remoteMsg(selName: String, target: UInt64, args: [UInt64], onMain: Bool) -> UInt64 {
        guard target != 0 else { return 0 }
        cyRemoteLock.lock()
        defer { cyRemoteLock.unlock() }
        guard let (proc, _) = activeRemote() else { return 0 }
        let sel = remoteSelector(proc, selName)
        guard sel != 0 else { return 0 }
        var a = args
        while a.count < 4 { a.append(0) }
        if onMain {
            var result: UInt64 = 0
            _ = proc.doSync(onMainThread: {
                result = remote_msg(proc, target, sel, a[0], a[1], a[2], a[3])
                return true
            })
            return result
        }
        return remote_msg(proc, target, sel, a[0], a[1], a[2], a[3])
    }

    private func remoteResponds(target: UInt64, selector: String) -> Bool {
        guard target != 0 else { return false }
        cyRemoteLock.lock()
        defer { cyRemoteLock.unlock() }
        guard let (proc, _) = activeRemote() else { return false }
        let sel = remoteSelector(proc, selector)
        let respondsSel = remoteSelector(proc, "respondsToSelector:")
        guard sel != 0, respondsSel != 0 else { return false }
        return (remote_msg(proc, target, respondsSel, sel, 0, 0, 0) & 0xffffffff) != 0
    }

    private func remoteNSString(_ string: String) -> UInt64 {
        cyRemoteLock.lock()
        defer { cyRemoteLock.unlock() }
        guard let (proc, _) = activeRemote() else { return 0 }
        let raw = string.withCString { remote_NSString(proc, $0) }
        guard raw != 0 else { return 0 }
        let retainSel = remoteSelector(proc, "retain")
        guard retainSel != 0 else { return 0 }
        let retained = remote_msg(proc, raw, retainSel, 0, 0, 0, 0)
        return retained != 0 ? retained : 0
    }

    private func installBridge(into ctx: JSContext, gen: UInt64, name: String) {
        let logBlock: @convention(block) (JSValue) -> Void = { [weak self] value in
            guard let self, self.isActive(gen) else { return }
            self.log("[\(name)] \(value.toString() ?? "")")
        }
        install("log", logBlock, in: ctx)

        let prefStr: @convention(block) (JSValue) -> String = { [weak self] key in
            guard let self, self.isActive(gen) else { return "" }
            let k = key.toString() ?? ""
            return self.withState { self.values[k] ?? "" }
        }
        install("r_pref_str", prefStr, in: ctx)

        let prefNum: @convention(block) (JSValue) -> NSNumber = { [weak self] key in
            guard let self, self.isActive(gen) else { return NSNumber(value: 0) }
            let k = key.toString() ?? ""
            let raw = self.withState { self.values[k] ?? "" }
            return NSNumber(value: Double(raw) ?? 0)
        }
        install("r_pref_num", prefNum, in: ctx)

        let prefBool: @convention(block) (JSValue) -> NSNumber = { [weak self] key in
            guard let self, self.isActive(gen) else { return NSNumber(value: false) }
            let k = key.toString() ?? ""
            let raw = self.withState { self.values[k] ?? "" }
            return NSNumber(value: JSTweakParams.boolValue(raw))
        }
        install("r_pref_bool", prefBool, in: ctx)

        let rClass: @convention(block) (JSValue) -> String = { [weak self] nameVal in
            guard let self, self.isActive(gen), let (proc, _) = self.activeRemote() else { return "0x0" }
            let clsName = nameVal.toString() ?? ""
            cyRemoteLock.lock()
            let cls = self.remoteClass(proc, clsName)
            cyRemoteLock.unlock()
            return self.hexString(cls)
        }
        install("r_class", rClass, in: ctx)

        let rSel: @convention(block) (JSValue) -> String = { [weak self] selVal in
            guard let self, self.isActive(gen), let (proc, _) = self.activeRemote() else { return "0x0" }
            let selName = selVal.toString() ?? ""
            cyRemoteLock.lock()
            let sel = self.remoteSelector(proc, selName)
            cyRemoteLock.unlock()
            return self.hexString(sel)
        }
        install("r_sel", rSel, in: ctx)

        let rResponds: @convention(block) (JSValue, JSValue) -> NSNumber = { [weak self] targetVal, selVal in
            guard let self, self.isActive(gen) else { return NSNumber(value: false) }
            let target = self.jsToU64(targetVal)
            let sel = selVal.toString() ?? ""
            return NSNumber(value: self.remoteResponds(target: target, selector: sel))
        }
        install("r_responds", rResponds, in: ctx)

        let rMsg: @convention(block) (JSValue, JSValue, JSValue, JSValue, JSValue, JSValue) -> String = { [weak self] targetVal, selVal, a1, a2, a3, a4 in
            guard let self, self.isActive(gen) else { return "0x0" }
            let target = self.jsToU64(targetVal)
            let sel = selVal.toString() ?? ""
            let args = [self.jsToU64(a1), self.jsToU64(a2), self.jsToU64(a3), self.jsToU64(a4)]
            let res = self.remoteMsg(selName: sel, target: target, args: args, onMain: false)
            return self.hexString(res)
        }
        install("r_msg2", rMsg, in: ctx)

        let rMsgMain: @convention(block) (JSValue, JSValue, JSValue, JSValue, JSValue, JSValue) -> String = { [weak self] targetVal, selVal, a1, a2, a3, a4 in
            guard let self, self.isActive(gen) else { return "0x0" }
            let target = self.jsToU64(targetVal)
            let sel = selVal.toString() ?? ""
            let args = [self.jsToU64(a1), self.jsToU64(a2), self.jsToU64(a3), self.jsToU64(a4)]
            let res = self.remoteMsg(selName: sel, target: target, args: args, onMain: true)
            return self.hexString(res)
        }
        install("r_msg2_main", rMsgMain, in: ctx)

        let rNsStr: @convention(block) (JSValue) -> String = { [weak self] strVal in
            guard let self, self.isActive(gen) else { return "0x0" }
            let s = strVal.toString() ?? ""
            let ptr = self.remoteNSString(s)
            return self.hexString(ptr)
        }
        install("r_nsstr", rNsStr, in: ctx)

        let zeroPage: @convention(block) (JSValue, JSValue) -> NSNumber = { [weak self] pathVal, offsetVal in
            guard let self, self.isActive(gen) else { return NSNumber(value: false) }
            let path = pathVal.toString() ?? ""
            let offset = self.jsToU64(offsetVal)
            guard path == cyMaterialKitAssetsPath else {
                self.log("dz_zero_system_file_page refused: path not allowlisted")
                return NSNumber(value: false)
            }
            guard offset == 0 else {
                self.log("dz_zero_system_file_page refused: only offset 0 is allowed")
                return NSNumber(value: false)
            }
            guard laramgr.shared.vfsready else {
                self.log("dz_zero_system_file_page failed: vfs not ready")
                return NSNumber(value: false)
            }
            let ok = laramgr.shared.vfszeropage(at: path, dumb: false)
            return NSNumber(value: ok)
        }
        install("dz_zero_system_file_page", zeroPage, in: ctx)

        let setIntervalBlock: @convention(block) (JSValue, JSValue) -> NSNumber = { [weak self] fn, delay in
            guard let self, self.isActive(gen) else { return NSNumber(value: 0) }
            return self.makeTimer(fn: fn, delay: delay, repeating: true, gen: gen)
        }
        install("setInterval", setIntervalBlock, in: ctx)

        let clearIntervalBlock: @convention(block) (JSValue) -> Void = { [weak self] timerVal in
            guard let self, self.isActive(gen) else { return }
            self.clearTimer(id: Int(timerVal.toInt32()))
        }
        install("clearInterval", clearIntervalBlock, in: ctx)

        let setTimeoutBlock: @convention(block) (JSValue, JSValue) -> NSNumber = { [weak self] fn, delay in
            guard let self, self.isActive(gen) else { return NSNumber(value: 0) }
            return self.makeTimer(fn: fn, delay: delay, repeating: false, gen: gen)
        }
        install("setTimeout", setTimeoutBlock, in: ctx)

        let clearTimeoutBlock: @convention(block) (JSValue) -> Void = { [weak self] timerVal in
            guard let self, self.isActive(gen) else { return }
            self.clearTimer(id: Int(timerVal.toInt32()))
        }
        install("clearTimeout", clearTimeoutBlock, in: ctx)
    }

    private func makeTimer(fn: JSValue, delay: JSValue, repeating: Bool, gen: UInt64) -> NSNumber {
        var ms = delay.toUInt32()
        if repeating && ms < 16 { ms = 16 }
        if ms > 24 * 60 * 60 * 1000 { ms = 24 * 60 * 60 * 1000 }
        let interval = max(1, Int(ms))
        let id: Int = withState {
            nextTimerID += 1
            if nextTimerID == 0 { nextTimerID += 1 }
            return nextTimerID
        }
        let source = DispatchSource.makeTimerSource(queue: queue)
        if repeating {
            source.schedule(deadline: .now() + .milliseconds(interval),
                            repeating: .milliseconds(interval),
                            leeway: .milliseconds(max(1, interval / 10)))
        } else {
            source.schedule(deadline: .now() + .milliseconds(interval), repeating: .never)
        }
        source.setEventHandler { [weak self] in
            guard let self, self.isActive(gen) else { return }
            if !repeating {
                self.clearTimer(id: id, cancel: false)
                source.cancel()
            }
            _ = fn.call(withArguments: [])
        }
        withState {
            if isActive(gen) {
                timers[id] = source
            } else {
                source.cancel()
            }
        }
        if isActive(gen) {
            source.resume()
            return NSNumber(value: id)
        }
        return NSNumber(value: 0)
    }

    private func clearTimer(id: Int, cancel: Bool = true) {
        let key = id
        var source: DispatchSourceTimer?
        stateLock.lock()
        source = timers.removeValue(forKey: key)
        stateLock.unlock()
        if cancel { source?.cancel() }
    }
}
