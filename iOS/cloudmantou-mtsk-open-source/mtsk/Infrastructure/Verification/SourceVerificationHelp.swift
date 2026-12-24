//
//  SourceVerificationHelp.swift
//  mtsk
//
//  对齐 Android SourceVerificationHelp.kt
//  提供书源验证结果的全局存取 + park/unpark 等待机制
//

import Foundation

/// 源验证帮助类 —— 对齐 Android `SourceVerificationHelp`
///
/// 核心流程（对齐 Android）：
/// ```
/// JS 调用 → clearResult → 启动 UI(Activity/VC) → park 等待
///                                              ↓
///                                     用户在 UI 层完成操作
///                                              ↓
///                              setResult(结果) + unpark(唤醒)
///                                              ↓
///                                    返回结果给JS ←──┘
/// ```
final class SourceVerificationHelp: @unchecked Sendable {

    static let shared = SourceVerificationHelp()

    private let lock = NSRecursiveLock()
    private var results: [String: String] = [:]
    /// 每个等待线程对应的 condition，用于精确唤醒
    private var conditions: [String: NSCondition] = [:]
    /// 默认轮询间隔：1 分钟（与 Android waitTime 一致）
    /// 等待切片。取消检查只能在醒来后做，所以切片要短；这个等待本身很少见（验证码/登录），
    /// 多醒几次的代价远小于「取消了还占着协作线程池的线程」。
    private static let waitInterval: TimeInterval = 0.25

    private init() {}

    // MARK: - Key 构建

    func verificationResultKey(for sourceKey: String) -> String {
        "\(sourceKey)_verificationResult"
    }

    // MARK: - 结果存取（线程安全）

    /// 设置验证结果并唤醒等待线程 —— 对应 Android setResult + unpark
    func setResult(sourceKey: String, result: String?) {
        lock.lock()
        results[sourceKey] = result ?? ""
        conditions[sourceKey]?.lock()
        conditions[sourceKey]?.broadcast()
        conditions[sourceKey]?.unlock()
        lock.unlock()
    }

    /// 获取验证结果
    func getResult(sourceKey: String) -> String? {
        lock.lock()
        let value = results[sourceKey]
        lock.unlock()
        return value
    }

    /// 清除验证结果
    func clearResult(sourceKey: String) {
        lock.lock()
        results.removeValue(forKey: sourceKey)
        if conditions[sourceKey] == nil {
            conditions[sourceKey] = NSCondition()
        }
        conditions[sourceKey]?.lock()
        // 重置 condition 以备复用
        conditions[sourceKey]?.unlock()
        lock.unlock()
    }

    /// 检查结果：如果尚未设置则设为空字符串，然后唤醒等待线程
    /// 对应 Android checkResult()
    func checkResult(sourceKey: String) {
        lock.lock()
        if results[sourceKey] == nil {
            results[sourceKey] = ""
        }
        conditions[sourceKey]?.lock()
        conditions[sourceKey]?.broadcast()
        conditions[sourceKey]?.unlock()
        lock.unlock()
    }

    // MARK: - 阻塞等待（park/unpark 对齐）

    /// 阻塞当前线程直到验证结果可用（或超时）
    /// 对应 Android 的 LockSupport.parkNanos 循环
    ///
    /// - Parameters:
    ///   - sourceKey: 书源唯一标识
    ///   - timeoutSeconds: 超时秒数（默认 5 分钟）
    /// - Returns: 验证结果字符串，超时返回 nil
    @discardableResult
    func waitForResult(sourceKey: String, timeoutSeconds: TimeInterval = 300) -> String? {
        lock.lock()
        let condition: NSCondition
        if let existing = conditions[sourceKey] {
            condition = existing
        } else {
            condition = NSCondition()
            conditions[sourceKey] = condition
        }
        lock.unlock()

        let deadline = Date(timeIntervalSinceNow: timeoutSeconds)
        var waited = false

        condition.lock()
        while true {
            guard getResult(sourceKey: sourceKey) == nil else {
                condition.unlock()
                break
            }
            if !waited {
                emitLog("等待返回验证结果... source=\(sourceKey)")
                waited = true
            }
            // 调用方（搜索/换源的任务）被取消后不能继续干等：这个等待占的是协作线程池的线程，
            // 占满了整个 App 的异步任务都排不上队（见 docs/KERNEL_MIGRATION_AND_HANG_AUDIT_2026-10-24.md）。
            if Task.isCancelled {
                condition.unlock()
                emitLog("验证等待被取消 source=\(sourceKey)")
                return nil
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                condition.unlock()
                emitLog("验证等待超时 source=\(sourceKey), timeout=\(timeoutSeconds)s")
                return nil
            }
            condition.wait(until: Date().addingTimeInterval(min(remaining, Self.waitInterval)))
        }
        condition.unlock()

        let result = getResult(sourceKey: sourceKey)
        clearResult(sourceKey: sourceKey)
        return result
    }

    // MARK: - 日志

    private func emitLog(_ message: String) {
        #if DEBUG
        print("[SourceVerificationHelp] \(message)")
        #endif
    }
}
