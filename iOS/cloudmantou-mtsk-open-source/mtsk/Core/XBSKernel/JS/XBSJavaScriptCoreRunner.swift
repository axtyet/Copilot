//
//  XBSJavaScriptCoreRunner.swift
//  mtsk
//
//  新内核的脚本执行：独立的 JavaScriptCore，不经过 Legado 的 `JSRuntime`（那是 `java.*` 桥）。
//
//  对应官方的 `LCJSExecute`（白皮书 §9.1）：
//  - `JSVirtualMachine` 复用池；
//  - 一次动作（一页的 parse）用同一个 `XBSJSSession`，即同一个 JSContext，1000 章的列表不必建 1000 个上下文；
//  - `params.nativeTool` 每次调用时注入（官方在 `-[LPNetWork customParserParams:]` 里无条件注入）。
//  一个会话只在一个线程上顺序使用；不同动作各取各的会话，可以并发。
//

import Foundation
import JavaScriptCore

struct XBSJavaScriptError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// 虚拟机池。官方用 `useJSVMachineCache` 控制，默认开启。
final class XBSJSEngine: @unchecked Sendable {
    static let shared = XBSJSEngine()

    private let lock = NSLock()
    private var freeMachines: [JSVirtualMachine] = []
    private let maximumPooled: Int

    init(maximumPooled: Int = 8) {
        self.maximumPooled = maximumPooled
    }

    /// 开一个会话；用完调用 `close()` 把虚拟机还回池里。
    func makeSession(nativeTool: XBSNativeTool = XBSNativeTool()) throws -> XBSJSSession {
        let machine = checkout()
        guard let context = JSContext(virtualMachine: machine) else {
            checkin(machine)
            throw XBSJavaScriptError(message: "无法创建 JSContext")
        }
        return XBSJSSession(engine: self, machine: machine, context: context, nativeTool: nativeTool)
    }

    var pooledCount: Int {
        lock.lock(); defer { lock.unlock() }
        return freeMachines.count
    }

    private func checkout() -> JSVirtualMachine {
        lock.lock()
        defer { lock.unlock() }
        return freeMachines.popLast() ?? JSVirtualMachine()
    }

    fileprivate func checkin(_ machine: JSVirtualMachine) {
        lock.lock()
        defer { lock.unlock() }
        if freeMachines.count < maximumPooled { freeMachines.append(machine) }
    }
}

/// 一次动作内的脚本上下文。每次调用重新求值脚本（重新定义 `functionName`），再调用它。
final class XBSJSSession: XBSJSRunning {
    let nativeTool: XBSNativeTool
    private weak var engine: XBSJSEngine?
    private var machine: JSVirtualMachine?
    private var context: JSContext?
    private var hasThrown = false
    private var thrownException: JSValue?

    fileprivate init(engine: XBSJSEngine, machine: JSVirtualMachine, context: JSContext, nativeTool: XBSNativeTool) {
        self.engine = engine
        self.machine = machine
        self.context = context
        self.nativeTool = nativeTool
        context.exceptionHandler = { [weak self] _, exception in
            self?.hasThrown = true
            self?.thrownException = exception
        }
    }

    deinit { close() }

    func close() {
        if let context {
            JSContextExceptionSupport.resetExceptionHandler(on: context)
        }
        hasThrown = false
        thrownException = nil
        context = nil
        if let machine { engine?.checkin(machine) }
        machine = nil
    }

    private func consumeThrownMessage(in context: JSContext) -> String? {
        guard hasThrown else { return nil }
        let exception = thrownException
        hasThrown = false
        thrownException = nil
        return JSContextExceptionSupport.formatException(exception, in: context, fallback: "未知脚本错误")
    }

    func call(script: String, arguments: [Any], legacyFunction: String?) throws -> Any? {
        guard let context else { throw XBSJavaScriptError(message: "脚本会话已关闭") }
        if let name = legacyFunction {
            // LCJSExecute execute:script:arguments:error: 复用 VM，但每次求值都新建全局作用域。
            guard !name.isEmpty, !script.isEmpty else { throw XBSJavaScriptError(message: "function/script empty") }
            guard let isolated = JSContext(virtualMachine: context.virtualMachine) else {
                throw XBSJavaScriptError(message: "无法创建 JSContext")
            }
            isolated.evaluateScript(script)
            guard let function = isolated.objectForKeyedSubscript(name), !function.isUndefined, !function.isNull else {
                throw XBSJavaScriptError(message: "找不到js函数:\(name)")
            }
            return function.call(withArguments: withNativeTool(arguments))?.toObject()
        }
        hasThrown = false
        thrownException = nil
        context.evaluateScript(script)
        if let message = consumeThrownMessage(in: context) {
            throw XBSJavaScriptError(message: message)
        }
        guard let function = context.objectForKeyedSubscript(XBSJSFunction.name),
              !function.isUndefined, !function.isNull else {
            throw XBSJavaScriptError(message: "找不到js函数:\(XBSJSFunction.name)")
        }
        let callArguments = withNativeTool(arguments)
        var value = function.call(withArguments: callArguments)
        var remainingRetries = 4
        while let currentThrown = consumeThrownMessage(in: context) {
            guard remainingRetries > 0,
                  let missingIdentifier = Self.extractUndeclaredNonASCIIIdentifier(from: currentThrown),
                  context.objectForKeyedSubscript(missingIdentifier)?.isUndefined != false else {
                throw XBSJavaScriptError(message: currentThrown)
            }
            remainingRetries -= 1
            context.setObject(missingIdentifier, forKeyedSubscript: missingIdentifier as NSString)
            value = function.call(withArguments: callArguments)
        }
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        return value.toObject()
    }

    /// 兼容香色书源常见的未加引号中文常量（如 `${encodeURIComponent(小说)}`、`encodeURIComponent(短剧)`）：
    /// 仅当 JSC 报 `ReferenceError: Can't find variable: <非ASCII标识符>` 时将其视作同名字符串字面量。
    private static func extractUndeclaredNonASCIIIdentifier(from message: String) -> String? {
        let prefix = "ReferenceError: Can't find variable:"
        guard let range = message.range(of: prefix) else { return nil }
        let candidate = message[range.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
              candidate.unicodeScalars.contains(where: { !$0.isASCII }),
              !candidate.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return candidate
    }

    /// 第 2 个参数是 params：没有 `nativeTool` 就补上。
    private func withNativeTool(_ arguments: [Any]) -> [Any] {
        guard arguments.count >= 2, var params = arguments[1] as? [String: Any], params["nativeTool"] == nil else {
            return arguments
        }
        params["nativeTool"] = nativeTool
        var patched = arguments
        patched[1] = params
        return patched
    }
}

/// 一次性执行：每次调用开一个会话（测试与零散调用用）。动作编排里应当整页共用一个 `XBSJSSession`。
struct XBSJavaScriptCoreRunner: XBSJSRunning {
    var engine: XBSJSEngine = .shared
    /// 书源的 Cookie 要经 `XBSSourceCookieReader` 读（见 `XBSTransport`），缺省读系统共享的 Cookie。
    var nativeTool = XBSNativeTool()

    func call(script: String, arguments: [Any], legacyFunction: String?) throws -> Any? {
        let session = try engine.makeSession(nativeTool: nativeTool)
        defer { session.close() }
        return try session.call(script: script, arguments: arguments, legacyFunction: legacyFunction)
    }
}
