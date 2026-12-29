import Darwin
import Foundation
import IDevice

/// Small AFC wrapper for the AirFair files and IPA staging.
enum AfcIO {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func describe(_ err: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        let code = err.pointee.code
        if let message = err.pointee.message {
            return "code=\(code) \(String(cString: message))"
        }
        return "code=\(code)"
    }

    static func readFile(client: OpaquePointer, path: String) throws -> Data {
        var file: OpaquePointer? = nil
        if let err = path.withCString({ afc_file_open(client, $0, AfcRdOnly, &file) }) {
            let detail = describe(err)
            idevice_error_free(err)
            throw Failure(message: String(format: L("打开 %@ 失败：%@"), String(path), String(detail)))
        }
        guard let file else { throw Failure(message: String(format: L("AFC 文件句柄为空：%@"), String(path))) }
        defer { if let err = afc_file_close(file) { idevice_error_free(err) } }

        var dataPtr: UnsafeMutablePointer<UInt8>? = nil
        var length = 0
        if let err = afc_file_read_entire(file, &dataPtr, &length) {
            let detail = describe(err)
            idevice_error_free(err)
            throw Failure(message: String(format: L("读取 %@ 失败：%@"), String(path), String(detail)))
        }
        guard let dataPtr, length > 0 else {
            return Data()
        }
        let data = Data(bytes: dataPtr, count: length)
        afc_file_read_data_free(dataPtr, length)
        return data
    }

    static func writeFile(client: OpaquePointer, path: String, data: Data,
                          log: ((String) -> Void)? = nil) throws {
        var file: OpaquePointer? = nil
        log?("AFC 打开写入 \(path)（\(data.count) 字节）")
        if let err = path.withCString({ afc_file_open(client, $0, AfcWrOnly, &file) }) {
            let detail = describe(err)
            idevice_error_free(err)
            throw Failure(message: String(format: L("打开 %@ 写入失败：%@"), String(path), String(detail)))
        }
        guard let file else { throw Failure(message: String(format: L("AFC 文件句柄为空：%@"), String(path))) }
        log?("AFC 打开成功 \(path)，开始写入")
        defer {
            if let err = afc_file_close(file) { idevice_error_free(err) }
            log?("AFC 关闭完成 \(path)")
        }

        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let chunk = min(4 * 1024, data.count - offset)
                log?("AFC 写入 \(path) 偏移=\(offset) 块=\(chunk)")
                if let err = afc_file_write(file, base + offset, chunk) {
                    let detail = describe(err)
                    idevice_error_free(err)
                    throw Failure(message: String(format: L("写入 %@ 失败：%@"), String(path), String(detail)))
                }
                offset += chunk
                log?("AFC 写入完成 \(path) 偏移=\(offset)")
            }
        }
    }

    final class WriteHandle {
        let file: OpaquePointer
        let path: String
        init(file: OpaquePointer, path: String) {
            self.file = file
            self.path = path
        }
    }

    static func openWrite(client: OpaquePointer, path: String) throws -> WriteHandle {
        var file: OpaquePointer? = nil
        if let err = path.withCString({ afc_file_open(client, $0, AfcWrOnly, &file) }) {
            let detail = describe(err)
            idevice_error_free(err)
            throw Failure(message: String(format: L("打开 %@ 写入失败：%@"), String(path), String(detail)))
        }
        guard let file else { throw Failure(message: String(format: L("AFC 文件句柄为空：%@"), String(path))) }
        return WriteHandle(file: file, path: path)
    }

    static func write(handle: WriteHandle, data: Data, checkCancelled: (() throws -> Void)? = nil) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress, !data.isEmpty else { return }
            var offset = 0
            while offset < data.count {
                try checkCancelled?()
                let chunk = min(64 * 1024, data.count - offset)
                if let err = afc_file_write(handle.file, base + offset, chunk) {
                    let detail = describe(err)
                    idevice_error_free(err)
                    throw Failure(message: String(format: L("写入 %@ 失败：%@"), String(handle.path), String(detail)))
                }
                offset += chunk
            }
        }
    }

    static func close(handle: WriteHandle) {
        if let err = afc_file_close(handle.file) {
            idevice_error_free(err)
        }
    }

    static func makeDirectory(client: OpaquePointer, path: String) {
        if let err = path.withCString({ afc_make_directory(client, $0) }) {
            idevice_error_free(err)
        }
    }

    /// Returns nil when the directory could not be listed (for example the
    /// connection is already closed), so callers never mistake a failed listing
    /// for an empty directory.
    static func listDirectory(client: OpaquePointer, path: String) -> [String]? {
        var entries: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = nil
        var count = 0
        if let err = path.withCString({ afc_list_directory(client, $0, &entries, &count) }) {
            idevice_error_free(err)
            return nil
        }
        guard let entries else { return [] }
        defer {
            for i in 0..<count {
                if let name = entries[i] { idevice_string_free(name) }
            }
            free(entries)
        }
        var names: [String] = []
        names.reserveCapacity(count)
        for i in 0..<count {
            if let name = entries[i] { names.append(String(cString: name)) }
        }
        return names
    }

    @discardableResult
    static func remove(client: OpaquePointer, path: String) -> Bool {
        if let err = path.withCString({ afc_remove_path(client, $0) }) {
            idevice_error_free(err)
            return false
        }
        return true
    }

    /// Opens an existing file for appending (used when an interrupted upload is
    /// resumed after reconnecting the tunnel).
    static func openAppend(client: OpaquePointer, path: String) throws -> WriteHandle {
        var file: OpaquePointer? = nil
        if let err = path.withCString({ afc_file_open(client, $0, AfcAppend, &file) }) {
            let detail = describe(err)
            idevice_error_free(err)
            throw Failure(message: String(format: L("打开 %@ 追加写入失败：%@"), String(path), String(detail)))
        }
        guard let file else { throw Failure(message: String(format: L("AFC 文件句柄为空：%@"), String(path))) }
        return WriteHandle(file: file, path: path)
    }

    /// Returns the size of a file on the device, or nil when it cannot be read.
    static func fileSize(client: OpaquePointer, path: String) -> Int? {
        var info = AfcFileInfo()
        let err = path.withCString { afc_get_file_info(client, $0, &info) }
        if let err {
            idevice_error_free(err)
            return nil
        }
        let size = Int(info.size)
        afc_file_info_free(&info)
        return size
    }
}
