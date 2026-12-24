import Foundation

/// 只改用户明确编辑的字段，保留原清单中未在表单展示的颜色、行为和排版参数。
struct ThemeDraft: Identifiable {
    let id: String
    let originalID: String?
    private(set) var fields: [String: Any]

    static func builtinManifest(_ theme: AppTheme) throws -> Data {
        let fields: [String: Any] = [
            "schemaVersion": 2, "id": "local." + String(theme.id.dropFirst("builtin.".count)),
            "name": theme.title, "base": theme.base.rawValue, "preset": theme.id,
            "version": "1.0.0"
        ]
        return try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
    }

    init(data: Data, copy: Bool) throws {
        let source = try ThemeManifest.parse(data)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ThemePackage.ReadError.notAPackage
        }
        originalID = copy ? nil : source.summary.id
        id = copy ? "local." + UUID().uuidString.lowercased() : source.summary.id
        if copy {
            root["schemaVersion"] = 2
            root["version"] = "1.0.0"
            root["id"] = id
            root["name"] = String(source.summary.name.prefix(35)) + " 副本"
        }
        fields = root
    }

    var schema: Int { fields["schemaVersion"] as? Int ?? 1 }

    mutating func setMetadata(_ key: String, _ value: String) {
        if value.isEmpty && key != "name" {
            fields.removeValue(forKey: key)
        } else {
            fields[key] = value
        }
    }

    mutating func set(_ sectionName: String, _ key: String, _ value: Any?) {
        if sectionName == "layout", key == "bookDetail" {
            fields.removeValue(forKey: "components")
        }
        var section = fields[sectionName] as? [String: Any] ?? [:]
        section[key] = value
        if section.isEmpty { fields.removeValue(forKey: sectionName) }
        else { fields[sectionName] = section }
    }

    mutating func moveActionLeft(_ action: ThemeDetailAction, in order: [ThemeDetailAction]) {
        guard let index = order.firstIndex(of: action), index > 0 else { return }
        var updated = order
        updated.swapAt(index, index - 1)
        set("components", "detailActions", ["order": updated.map(\.rawValue)])
    }

    func data() throws -> Data {
        try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    func candidate() throws -> ThemePackage.Candidate {
        try ThemePackage.read(data: data(), fileName: ThemeManifest.fileName)
    }

    /// 名称或版本输入到一半时也保持表单与配色预览稳定。
    func preview() throws -> AppTheme {
        var display = self
        display.setMetadata("name", "预览")
        display.setMetadata("version", "1.0.0")
        display.setMetadata("description", "")
        display.setMetadata("author", "")
        return try display.candidate().theme
    }
}

extension ThemePackage {
    /// 每次分享独占一个临时目录，系统分享完成后由调用方清理。
    static func exportFile(manifest: Data, archive: Bool) throws -> URL {
        let summary = try ThemeManifest.parse(manifest).summary
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent(summary.id).appendingPathExtension(archive ? fileExtension : "json")
        do {
            if archive {
                var writer = try StoredZipWriter(url: url)
                try writer.add(name: ThemeManifest.fileName, data: manifest)
                try writer.finish()
            } else {
                try manifest.write(to: url, options: .atomic)
            }
            let roundTrip = try read(from: url)
            guard roundTrip.manifestData == manifest else { throw ReadError.unreadable }
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
