//
//  MemoryPressureCoordinator.swift
//  mtsk
//
//  PR-5b: 统一内存告警协调器。
//  监听系统内存告警，向已注册的可释放缓存（图片、响应、页面排版、空闲 WebView 等）广播回收。
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif

/// 可在内存压力下释放自身缓存的对象协议。
public protocol MemoryPressureReleasable: AnyObject {
    func releaseCachesUnderPressure()
}

public final class MemoryPressureCoordinator: @unchecked Sendable {
    public static let shared = MemoryPressureCoordinator()

    private struct WeakReleasable {
        weak var value: (any MemoryPressureReleasable)?
    }

    private let lock = NSLock()
    private var releasables: [WeakReleasable] = []
    private var handlers: [String: @Sendable () -> Void] = [:]
    private var isListening = false
    private var observer: NSObjectProtocol?

    public init() {
        registerDefaults()
        startListening()
    }

    deinit {
        stopListening()
    }

    public func startListening() {
        lock.lock()
        defer { lock.unlock() }
        guard !isListening else { return }
        isListening = true
        #if canImport(UIKit)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.respondToMemoryPressure()
        }
        #endif
    }

    public func stopListening() {
        lock.lock()
        defer { lock.unlock() }
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        isListening = false
    }

    public func register(_ releasable: any MemoryPressureReleasable) {
        lock.lock()
        defer { lock.unlock() }
        releasables.removeAll { $0.value == nil }
        if !releasables.contains(where: { $0.value === releasable }) {
            releasables.append(WeakReleasable(value: releasable))
        }
    }

    public func unregister(_ releasable: any MemoryPressureReleasable) {
        lock.lock()
        defer { lock.unlock() }
        releasables.removeAll { $0.value == nil || $0.value === releasable }
    }

    public func registerHandler(name: String, handler: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        handlers[name] = handler
    }

    public func unregisterHandler(name: String) {
        lock.lock()
        defer { lock.unlock() }
        handlers.removeValue(forKey: name)
    }

    public func registerDefaults() {
        // 1. DisplayImageDecoder (4b)
        #if canImport(UIKit)
        registerHandler(name: "DisplayImageDecoder") {
            DisplayImageDecoder.shared.clearMemoryCache()
            // 封面位记住的图与解码缓存是同一批对象，不一起清掉就释放不了。
            RecentCoverImages.removeAll()
        }
        #endif

        // 2. ResponseRuntimeCache (5a)
        registerHandler(name: "ResponseRuntimeCache") {
            Task { await ResponseRuntimeCache.shared.removeAll() }
        }

        // 3. ReaderInlineMedia parsedMediaCache & SVG renderer
        #if canImport(UIKit)
        registerHandler(name: "ReaderInlineMedia") {
            ReaderInlineMedia.clearParsedMediaCache()
            Task { @MainActor in
                ReaderSVGImageRenderer.shared.clearMemory()
            }
        }
        #endif

        // 4. ReaderChapterPageCache (5a)
        registerHandler(name: "ReaderChapterPageCache") {
            Task { await ReaderChapterPageCache.shared.removeAll() }
        }

        // 5. WebViewPool idle instances (only idle, never in-use)
        #if canImport(WebKit)
        registerHandler(name: "WebViewPoolIdle") {
            Task { @MainActor in
                SourceWebsiteDataStoreProvider.shared.clearIdleWebViews()
            }
        }
        #endif
    }

    public func simulateMemoryPressure() {
        respondToMemoryPressure()
    }

    public func respondToMemoryPressure() {
        lock.lock()
        releasables.removeAll { $0.value == nil }
        let currentReleasables = releasables.compactMap(\.value)
        let currentHandlers = Array(handlers.values)
        lock.unlock()

        for releasable in currentReleasables {
            releasable.releaseCachesUnderPressure()
        }
        for handler in currentHandlers {
            handler()
        }
    }
}
