//
//  FileUploadRegistry.swift
//  mtsk
//
//  Created by Codex on 2026/5/8.
//

import Foundation

/// 文件上传上下文注册表（对标 Android AnalyzeUrl.upload 的 fileRequest 占位符机制）。
final class FileUploadRegistry: @unchecked Sendable {
    static let shared = FileUploadRegistry()

    private let lock = NSLock()
    private var storage: [String: MultipartFileDescriptor] = [:]

    var registeredFieldNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys)
    }

    var hasRegistrations: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !storage.isEmpty
    }

    private init() {}

    func register(
        field fieldName: String,
        data: Data,
        fileName: String? = nil,
        contentType: String? = nil
    ) {
        let key = normalizedKey(fieldName)
        guard !key.isEmpty else { return }
        let descriptor = MultipartFileDescriptor(
            fieldName: fieldName,
            fileName: fileName ?? "upload",
            contentType: contentType,
            data: data
        )
        lock.lock()
        storage[key] = descriptor
        lock.unlock()
    }

    func registerFile(
        field fieldName: String,
        at fileURL: URL,
        contentType: String? = nil
    ) {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        register(
            field: fieldName,
            data: data,
            fileName: fileURL.lastPathComponent.isEmpty ? "upload" : fileURL.lastPathComponent,
            contentType: contentType
        )
    }

    func resolve(_ fieldName: String) -> MultipartFileDescriptor? {
        let key = normalizedKey(fieldName)
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func resolveAll(for fieldNames: [String]) -> [String: MultipartFileDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return fieldNames.reduce(into: [String: MultipartFileDescriptor]()) { result, fieldName in
            let key = normalizedKey(fieldName)
            if let descriptor = storage[key] {
                result[fieldName] = descriptor
            }
        }
    }

    func unregister(_ fieldName: String) {
        let key = normalizedKey(fieldName)
        lock.lock()
        storage.removeValue(forKey: key)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
    }

    private func normalizedKey(_ fieldName: String) -> String {
        fieldName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
