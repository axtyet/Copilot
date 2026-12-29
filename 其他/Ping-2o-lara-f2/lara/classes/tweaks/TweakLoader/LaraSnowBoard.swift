import Foundation
import TweakCore

extension LaraTweakHost {
    /// SnowBoard Lite imports a new theme and selects it on every call. Keep
    /// this explicit and separate from slider updates, reapply and rollback.
    static func copyIcons(_ theme: IconTheme) async throws -> String {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try await Task.detached(priority: .userInitiated) {
            try theme.write(to: folder)
        }.value
        defer { try? FileManager.default.removeItem(at: folder) }

        var error = cyCStringBuffer()
        let imported = folder.path.withCString { path in
            theme.name.withCString { name in
                cy_sbl_import_folder(path, name, &error, error.count)
            }
        }
        guard imported else { throw LoaderError(cyString(from: error)) }

        // The importer can accept a theme while skipping individual files
        // or mapping aliases. Report the actual counts from its local manifest.
        struct Record: Decodable {
            let id: String
            let iconCount: Int
            let skippedCount: Int
        }
        let manifest = URL.documentsDirectory.appendingPathComponent("SnowBoardLite/Manifest.plist")
        guard let selected = UserDefaults.standard.string(forKey: "SnowBoardLiteSelectedThemeID"),
              let data = try? Data(contentsOf: manifest),
              let records = try? PropertyListDecoder().decode([Record].self, from: data),
              let record = records.first(where: { $0.id == selected }) else {
            return "Imported. Check the selection in SnowBoard Lite."
        }
        return "Selected · \(record.iconCount) icons · \(record.skippedCount) skipped"
    }
}
