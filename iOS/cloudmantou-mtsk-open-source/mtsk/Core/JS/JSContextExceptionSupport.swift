//
//  JSContextExceptionSupport.swift
//  mtsk
//
//  统一封装 JavaScriptCore 异常处理器重置与异常文本提取：
//  1. WebKit `-[JSContext notifyException:]` 调用 `exceptionHandler` 不判空，
//     归还或释放上下文时必须恢复为纯值赋值处理器，绝不能置 `nil`。
//  2. `-[JSValue toString]` 在转换失败时会回调 `-[JSContext notifyException:]`，
//     若在 `exceptionHandler` 内直接调用会形成原生栈自递归直至 SIGBUS 爆栈。
//  3. 捕获端仅保存 `JSValue` 引用，待求值退栈后经 JSC C API（局部 `JSValueRef`
//     异常出参）提取文本，避免触发二次 `notifyException:`。
//

import Foundation
import JavaScriptCore

enum JSContextExceptionSupport {
    /// 恢复 WebKit 默认的纯值捕获处理器并清除残留异常。
    /// 避免将 `exceptionHandler` 置 `nil` 导致后续 JS 抛错触发空回调崩溃。
    static func resetExceptionHandler(on context: JSContext) {
        context.exceptionHandler = { ctx, exception in
            ctx?.exception = exception
        }
        context.exception = nil
    }

    /// 通过 JavaScriptCore C API 安全提取异常描述，绝不触发 `-[JSContext notifyException:]`。
    /// 调用方应在 `evaluateScript` / `call(withArguments:)` 退栈后调用，避免在低栈余量下求值。
    static func formatException(
        _ exception: JSValue?,
        in context: JSContext? = nil,
        fallback: String
    ) -> String {
        guard let exception,
              let resolvedContext = context ?? exception.context,
              let ctxRef = resolvedContext.jsGlobalContextRef,
              let valueRef = exception.jsValueRef else {
            return fallback
        }

        // 1. 原始字符串异常：直接读取，不执行任何 JS 方法。
        if JSValueIsString(ctxRef, valueRef) {
            return copyString(from: valueRef, in: ctxRef) ?? fallback
        }

        // 2. 常规路径：用 C API 局部异常出参执行字符串化，保持 JS String(err) 语义，
        //    二次异常仅写入局部出参而不会回调 ObjC `exceptionHandler`。
        if let formatted = copyString(from: valueRef, in: ctxRef) {
            return formatted
        }

        // 3. 回退路径：异常对象 `toString()` 自身抛错、无原型对象（Object.create(null)）
        //    或 `Error.prototype.toString` 被破坏时，仅读取原始字符串型 `name` / `message`。
        if let formatted = formatErrorProperties(from: valueRef, in: ctxRef) {
            return formatted
        }

        return fallback
    }

    private static func copyString(from valueRef: JSValueRef, in ctxRef: JSGlobalContextRef) -> String? {
        var localException: JSValueRef?
        guard let jsString = JSValueToStringCopy(ctxRef, valueRef, &localException) else {
            return nil
        }
        defer { JSStringRelease(jsString) }
        guard localException == nil else { return nil }
        let length = JSStringGetLength(jsString)
        guard length > 0, let chars = JSStringGetCharactersPtr(jsString) else {
            return ""
        }
        return String(decoding: UnsafeBufferPointer(start: chars, count: length), as: UTF16.self)
    }

    private static func formatErrorProperties(from valueRef: JSValueRef, in ctxRef: JSGlobalContextRef) -> String? {
        guard JSValueIsObject(ctxRef, valueRef) else { return nil }
        var objectException: JSValueRef?
        guard let objectRef = JSValueToObject(ctxRef, valueRef, &objectException),
              objectException == nil else {
            return nil
        }
        let name = stringProperty("name", on: objectRef, in: ctxRef)
        let message = stringProperty("message", on: objectRef, in: ctxRef)
        switch (name, message) {
        case let (name?, message?) where !name.isEmpty && !message.isEmpty:
            return "\(name): \(message)"
        case let (name?, _) where !name.isEmpty:
            return name
        case let (_, message?) where !message.isEmpty:
            return message
        default:
            return nil
        }
    }

    private static func stringProperty(
        _ propertyName: String,
        on objectRef: JSObjectRef,
        in ctxRef: JSGlobalContextRef
    ) -> String? {
        guard let key = JSStringCreateWithUTF8CString(propertyName) else { return nil }
        defer { JSStringRelease(key) }
        var propertyException: JSValueRef?
        guard let valueRef = JSObjectGetProperty(ctxRef, objectRef, key, &propertyException),
              propertyException == nil,
              JSValueIsString(ctxRef, valueRef) else {
            return nil
        }
        return copyString(from: valueRef, in: ctxRef)
    }
}
