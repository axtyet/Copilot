import Foundation

/// The rule data the app carries, which the Rule Data build phase compresses.
enum RuleData {
    static func unpack(_ arguments: Any?) async throws {
        guard let map = arguments as? [String: String], let name = map["name"], let path = map["path"],
              let packed = Bundle.main.url(forResource: name, withExtension: "xz")
        else { throw CoreError("unpackData: no such data") }
        try await Task.detached {
            let data = try NSData(contentsOf: packed).decompressed(using: .lzma)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }.value
    }
}
