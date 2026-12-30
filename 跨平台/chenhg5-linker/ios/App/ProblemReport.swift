import CoreTransferable
import Foundation

/// The problem report (GET /v1/diagnostics, as a zip) for the share sheet.
/// It is made when the person picks where it goes. Only the last one is
/// kept, in the temporary directory.
struct ProblemReport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .zip) { _ in
            SentTransferredFile(try await Task.detached { try write(LinkerClient.shared().report()) }.value)
        }
    }

    static func write(_ zip: Data, at date: Date = .now, in temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let dir = temporary.appendingPathComponent("report", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(fileName(date))
        try zip.write(to: file, options: .atomic)
        return file
    }

    /// As the daemon names it (DiagnosticsFilename):
    /// "linker-diagnostics-20261229-083000.zip", in UTC.
    static func fileName(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "linker-diagnostics-\(f.string(from: date)).zip"
    }
}
