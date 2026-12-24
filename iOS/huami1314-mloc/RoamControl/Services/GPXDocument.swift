import CoreLocation
import Foundation

enum GPXError: LocalizedError {
    case unreadable
    case noPoints

    var errorDescription: String? {
        switch self {
        case .unreadable: "无法解析该 GPX 文件，请确认文件格式正确。"
        case .noPoints: "该 GPX 文件中没有可用的轨迹点。"
        }
    }
}

/// GPX 轨迹文件的读写。
///
/// 坐标系说明：GPX 标准使用 WGS-84，而本应用内部统一使用 GCJ-02
/// （与中国大陆的苹果地图显示一致）。因此：
///
/// - 导入时把 WGS-84 转为 GCJ-02，使轨迹能正确叠在地图上；
/// - 导出时把 GCJ-02 转回 WGS-84，保证生成的文件符合 GPX 标准。
///
/// 境外坐标不会被转换，转换函数内部已做区域判断。
enum GPXDocument {
    /// 从 GPX 数据中读取坐标序列，返回值已转换为应用内部使用的 GCJ-02。
    static func coordinates(from data: Data) throws -> (
        coordinates: [CLLocationCoordinate2D],
        name: String?
    ) {
        let parser = XMLParser(data: data)
        let collector = GPXPointCollector()
        parser.delegate = collector

        guard parser.parse() else { throw GPXError.unreadable }
        guard !collector.rawCoordinates.isEmpty else { throw GPXError.noPoints }

        let converted = collector.rawCoordinates.map { raw in
            let shifted = CoordinateConverter.wgs84ToGcj02(
                latitude: raw.latitude,
                longitude: raw.longitude
            )
            return CLLocationCoordinate2D(
                latitude: shifted.latitude,
                longitude: shifted.longitude
            )
        }

        return (converted, collector.trackName)
    }

    /// 把应用内部的 GCJ-02 坐标序列导出为符合标准的 GPX 数据。
    static func data(
        from coordinates: [CLLocationCoordinate2D],
        name: String
    ) -> Data {
        var lines: [String] = []
        lines.append("<?xml version=" + quoted("1.0") + " encoding=" + quoted("UTF-8") + "?>")
        lines.append("<gpx version=" + quoted("1.1") + " creator=" + quoted("wloc")
            + " xmlns=" + quoted("http://www.topografix.com/GPX/1/1") + ">")
        lines.append("  <trk>")
        lines.append("    <name>" + escaped(name) + "</name>")
        lines.append("    <trkseg>")

        for coordinate in coordinates {
            let wgs = CoordinateConverter.gcj02ToWgs84(
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
            let latitude = String(format: "%.7f", wgs.latitude)
            let longitude = String(format: "%.7f", wgs.longitude)
            lines.append("      <trkpt lat=" + quoted(latitude) + " lon=" + quoted(longitude) + " />")
        }

        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")

        let joined = lines.joined(separator: "\n") + "\n"
        return Data(joined.utf8)
    }

    // MARK: - 内部

    private static func quoted(_ value: String) -> String {
        let mark = String(UnicodeScalar(34))
        return mark + value + mark
    }

    private static func escaped(_ value: String) -> String {
        var result = value
        result = result.replacingOccurrences(of: "&", with: "&amp;")
        result = result.replacingOccurrences(of: "<", with: "&lt;")
        result = result.replacingOccurrences(of: ">", with: "&gt;")
        return result
    }
}

/// 收集 GPX 中的轨迹点。
///
/// 同时接受 `trkpt`、`rtept` 与 `wpt` 三种点位标签，
/// 以兼容不同工具导出的文件。
private final class GPXPointCollector: NSObject, XMLParserDelegate {
    private(set) var rawCoordinates: [CLLocationCoordinate2D] = []
    private(set) var trackName: String?

    private var isReadingName = false
    private var pendingName = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let element = elementName.lowercased()

        if element == "name", trackName == nil {
            isReadingName = true
            pendingName = ""
            return
        }

        guard element == "trkpt" || element == "rtept" || element == "wpt" else { return }
        guard
            let latitudeText = attributeDict["lat"] ?? attributeDict["latitude"],
            let longitudeText = attributeDict["lon"] ?? attributeDict["longitude"],
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText)
        else { return }

        guard latitude >= -90, latitude <= 90, longitude >= -180, longitude <= 180 else { return }

        rawCoordinates.append(
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        )
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isReadingName else { return }
        pendingName += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard elementName.lowercased() == "name", isReadingName else { return }
        isReadingName = false
        let trimmed = pendingName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            trackName = trimmed
        }
        pendingName = ""
    }
}
