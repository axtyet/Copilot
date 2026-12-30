//
//  JSSourceExecution.swift
//  mtsk
//
//  在后台线程执行一段同步的脚本求值，并自己负责超时与取消。
//
//  `JSRuntime.evaluateSync` / `LegadoRuleAnalyzer.evaluateLegadoJS` 不设期限，直接在调用方
//  线程上跑。JS 源的提取和每次函数调用都可能执行来路不明的脚本，所以这里统一包一层：
//  成功、超时、取消三者谁先到谁说了算，续体只恢复一次。语义同 `JSRuntime.evaluate`：
//  调用方按期返回，已开始的脚本无法被 JavaScriptCore 中断（既存边界，见契约第 7 节）。
//

import Foundation

enum JSSourceExecution {
    static func run<T>(timeout: TimeInterval, work: @escaping () throws -> T) async throws -> T {
        try await ScriptWorkerPool.shared.run(
            timeout: timeout,
            makeTimeoutError: { ReaderError.jsTimeout("\($0)s") },
            work: work
        )
    }
}
