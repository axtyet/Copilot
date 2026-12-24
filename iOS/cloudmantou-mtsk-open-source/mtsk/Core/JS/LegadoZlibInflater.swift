import Foundation
import zlib

enum LegadoZlibInflater {
    enum Failure: Error, Equatable {
        case invalidStream
        case outputLimit
    }

    static let maximumOutputBytes = 16 * 1024 * 1024

    static func decode(
        _ data: Data, windowBits: Int32, limit: Int = maximumOutputBytes,
        checkCancellation: () throws -> Void
    ) throws -> Data {
        try checkCancellation()
        guard !data.isEmpty, let inputSize = uInt(exactly: data.count) else { throw Failure.invalidStream }
        var stream = z_stream()
        guard inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure.invalidStream
        }
        defer { inflateEnd(&stream) }

        return try data.withUnsafeBytes { rawBuffer in
            stream.next_in = UnsafeMutablePointer(mutating: rawBuffer.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = inputSize
            var output = Data()
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                try checkCancellation()
                let status = try chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    let status = zlib.inflate(&stream, Z_NO_FLUSH)
                    let produced = buffer.count - Int(stream.avail_out)
                    guard produced <= limit - output.count else { throw Failure.outputLimit }
                    if let base = buffer.baseAddress, produced > 0 {
                        output.append(base, count: produced)
                    }
                    return status
                }
                if status == Z_STREAM_END {
                    try checkCancellation()
                    return output
                }
                guard status == Z_OK else { throw Failure.invalidStream }
            }
        }
    }
}
