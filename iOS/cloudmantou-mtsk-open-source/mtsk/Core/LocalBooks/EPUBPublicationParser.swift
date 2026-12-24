import Foundation
import CryptoKit
import SwiftSoup

/// Small XML tree for OPF/container/NCX. External entities are never resolved.
private final class PublicationXML: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        init(_ name: String, _ attributes: [String: String] = [:]) {
            self.name = name.components(separatedBy: ":").last ?? name
            self.attributes = attributes
        }
        func descendants(_ name: String) -> [Node] {
            children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) }
        }
    }
    let root = Node("root")
    private var stack: [Node] = []
    private var count = 0
    private var rejected = false
    static func read(_ url: URL) throws -> Node {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8 * 1024 * 1024 else { throw LocalBookImportError.invalid("EPUB 目录文件过大。") }
        let delegate = PublicationXML()
        delegate.stack = [delegate.root]
        let parser = XMLParser(data: try Data(contentsOf: url))
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.rejected else { throw LocalBookImportError.invalid("EPUB 目录 XML 损坏。") }
        return delegate.root
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        count += 1
        guard count <= 50_000, stack.count < 64 else { rejected = true; parser.abortParsing(); return }
        let node = Node(elementName, attributeDict)
        stack.last?.children.append(node)
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { if stack.count > 1 { stack.removeLast() } }
}

enum EPUBPublicationParser {
    struct Result {
        let title: String
        let author: String
        let chapters: [LocalBook.Chapter]
        let navigation: [LocalBook.Chapter]
        let cover: String?
    }

    enum PageLayout: Equatable, Sendable {
        case reflowable
        case fixed
    }

    struct SpineLayout: Sendable {
        static let unknown = SpineLayout(pages: [:], isEntirelyFixed: false)
        let pages: [String: PageLayout]
        let isEntirelyFixed: Bool

        var containsFixedPage: Bool { pages.values.contains(.fixed) }

        subscript(document: URL) -> PageLayout? {
            pages[document.standardizedFileURL.path]
        }
    }

    /// EPUB standard font obfuscation is a packaging transform, not DRM. Restore
    /// only fonts using the publication identifier; actual encrypted resources fail.
    private static func restoreEmbeddedFonts(at root: URL, package: PublicationXML.Node) throws {
        let encryptionURL = root.appendingPathComponent("META-INF/encryption.xml")
        guard FileManager.default.fileExists(atPath: encryptionURL.path) else { return }
        let encryption = try PublicationXML.read(encryptionURL)
        let identifierID = package.descendants("package").first?.attributes["unique-identifier"]
        let identifier = package.descendants("identifier").first(where: { $0.attributes["id"] == identifierID })?.text ?? ""
        let compact = identifier.filter { ![" ", "\t", "\r", "\n"].contains($0) }
        var seenFonts = Set<String>()
        for encrypted in encryption.descendants("EncryptedData") {
            guard let algorithm = encrypted.descendants("EncryptionMethod").first?.attributes["Algorithm"],
                  let uri = encrypted.descendants("CipherReference").first?.attributes["URI"] else {
                throw LocalBookImportError.invalid("EPUB 加密信息不完整。")
            }
            let key: [UInt8]
            let count: Int
            switch algorithm {
            case "http://www.idpf.org/2008/embedding":
                guard !compact.isEmpty else { throw LocalBookImportError.invalid("EPUB 字体缺少书籍标识符。") }
                key = Array(Insecure.SHA1.hash(data: Data(compact.utf8)))
                count = 1040
            case "http://ns.adobe.com/pdf/enc#RC":
                guard let uuid = UUID(uuidString: compact.replacingOccurrences(of: "urn:uuid:", with: "")) else {
                    throw LocalBookImportError.invalid("EPUB 字体标识符无效。")
                }
                var bytes = uuid.uuid
                key = withUnsafeBytes(of: &bytes) { Array($0) }
                count = 1024
            default: throw LocalBookImportError.invalid("此 EPUB 含加密资源，暂不支持 DRM 书籍。")
            }
            let fontURL = try LocalBookFiles.resource(uri, in: root)
            guard seenFonts.insert(fontURL.path).inserted, ["ttf", "otf", "ttc", "woff", "woff2"].contains(fontURL.pathExtension.lowercased()) else {
                throw LocalBookImportError.invalid("EPUB 将非字体资源标记为混淆字体。")
            }
            var bytes = try Data(contentsOf: fontURL)
            for i in 0..<min(count, bytes.count) { bytes[i] ^= key[i % key.count] }
            try bytes.write(to: fontURL, options: .atomic)
        }
    }

    static func parse(at root: URL, fallbackTitle: String) throws -> Result {
        let marker = try String(contentsOf: root.appendingPathComponent("mimetype"), encoding: .utf8)
        guard marker.trimmingCharacters(in: .whitespacesAndNewlines) == "application/epub+zip" else {
            throw LocalBookImportError.invalid("此文件不是有效的 EPUB。")
        }
        let packageURL = try packageDocument(in: root)
        let opf = try PublicationXML.read(packageURL)
        try restoreEmbeddedFonts(at: root, package: opf)
        let base = packageURL.deletingLastPathComponent()
        let items = opf.descendants("item")
        var manifest: [String: PublicationXML.Node] = [:]
        for item in items { if let id = item.attributes["id"] { manifest[id] = item } }
        guard let spine = opf.descendants("spine").first else { throw LocalBookImportError.invalid("EPUB 缺少阅读顺序。") }
        var titles: [String: String] = [:]
        var navigation: [LocalBook.Chapter] = []
        var seenNavigation = Set<String>()
        let rootPrefix = root.standardizedFileURL.path + "/"
        func appendNavigation(_ reference: String, title: String, relativeTo documentURL: URL) {
            let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reference.isEmpty,
                  let escaped = reference.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(CharacterSet(charactersIn: "#%?"))),
                  let url = URL(string: escaped, relativeTo: documentURL)?.absoluteURL,
                  url.isFileURL, url.standardizedFileURL.path.hasPrefix(rootPrefix) else { return }
            let relative = String(url.standardizedFileURL.path.dropFirst(rootPrefix.count))
            let filePath = relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "%#?"))) ?? relative
            let fragment = url.fragment.map { "#" + $0 } ?? ""
            let target = filePath + fragment
            guard let resource = try? LocalBookFiles.resource(target, in: root),
                  (try? resource.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
            if seenNavigation.insert(target).inserted { navigation.append(.init(path: target, title: title)) }
            if titles[relative] == nil { titles[relative] = title }
        }
        if let nav = items.first(where: { ($0.attributes["properties"] ?? "").split(whereSeparator: \.isWhitespace).contains("nav") }),
           let href = nav.attributes["href"],
           let navURL = try? manifestResource(href, relativeTo: base, in: root).url,
           let document = try? SwiftSoup.parse(String(contentsOf: navURL, encoding: .utf8)) {
            let toc = try document.select("nav[epub:type~=toc], nav[role=doc-toc]").first()
                ?? document.select("nav:not([epub:type]):not([role]), nav[role=navigation]:not([epub:type])").first()
            for link in try toc?.select("a[href]").array() ?? [] {
                try appendNavigation(link.attr("href"), title: link.text(), relativeTo: navURL)
            }
        }
        if navigation.isEmpty {
            let ncxMediaType = "application/x-dtbncx+xml"
            let declaredNCX = spine.attributes["toc"].flatMap { manifest[$0] }
            let legacyNCX = items.first { $0.attributes["media-type"] == ncxMediaType }
            let preferredHref = declaredNCX?.attributes["media-type"] == ncxMediaType ? declaredNCX?.attributes["href"] : nil
            if let href = preferredHref ?? legacyNCX?.attributes["href"],
               let ncxURL = try? manifestResource(href, relativeTo: base, in: root).url,
               let document = try? PublicationXML.read(ncxURL) {
                for point in document.descendants("navPoint") {
                    if let src = point.descendants("content").first?.attributes["src"] {
                        appendNavigation(src, title: point.descendants("text").first?.text ?? "章节", relativeTo: ncxURL)
                    }
                }
            }
        }
        let readableMediaTypes: Set<String> = ["application/xhtml+xml", "text/html", "image/svg+xml"]
        let itemRefs = spine.children.filter { $0.name == "itemref" }
        func extractChapters(from refs: [PublicationXML.Node]) throws -> [LocalBook.Chapter] {
            var list: [LocalBook.Chapter] = []
            var seenChapters = Set<String>()
            for ref in refs {
                guard let id = ref.attributes["idref"], let item = manifest[id], let href = item.attributes["href"] else {
                    throw LocalBookImportError.invalid("EPUB 存在无法读取的章节。")
                }
                let mediaType = (item.attributes["media-type"] ?? "")
                    .split(separator: ";").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased() ?? ""
                let ext = URL(fileURLWithPath: href).pathExtension.lowercased()
                let isReadable = readableMediaTypes.contains(mediaType)
                    || (mediaType.isEmpty && ["xhtml", "html", "htm", "svg"].contains(ext))
                guard isReadable else {
                    throw LocalBookImportError.invalid("EPUB 存在无法读取的章节。")
                }
                let resource = try manifestResource(href, relativeTo: base, in: root)
                guard seenChapters.insert(resource.path).inserted else { throw LocalBookImportError.invalid("EPUB 阅读顺序包含重复章节。") }
                guard FileManager.default.fileExists(atPath: resource.url.path) else { throw LocalBookImportError.invalid("EPUB 缺少章节文件。") }
                let title = titles[resource.path.removingPercentEncoding ?? resource.path] ?? "第 \(list.count + 1) 节"
                list.append(.init(path: resource.path, title: title))
            }
            return list
        }
        var chapters = try extractChapters(from: itemRefs.filter { $0.attributes["linear"] != "no" })
        if chapters.isEmpty {
            chapters = try extractChapters(from: itemRefs)
        }
        guard !chapters.isEmpty else { throw LocalBookImportError.invalid("EPUB 没有可阅读章节。") }
        let coverID = opf.descendants("meta").first(where: { $0.attributes["name"] == "cover" })?.attributes["content"]
        let coverItem = items.first(where: { ($0.attributes["properties"] ?? "").split(separator: " ").contains("cover-image") }) ?? coverID.flatMap { manifest[$0] }
        let cover = try coverItem?.attributes["href"].map { try manifestResource($0, relativeTo: base, in: root).path }
        return Result(title: opf.descendants("title").first?.text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackTitle,
                      author: opf.descendants("creator").map(\.text).joined(separator: "、"), chapters: chapters, navigation: navigation, cover: cover)
    }

    /// Reads the installed package without running the import-time font transform.
    static func spineLayout(in root: URL) throws -> SpineLayout {
        let packageURL = try packageDocument(in: root)
        let opf = try PublicationXML.read(packageURL)
        let metadata = opf.descendants("metadata").first?.children ?? []
        let globalLayout = metadata.first {
            $0.name == "meta" && $0.attributes["property"] == "rendition:layout" && $0.attributes["refines"] == nil
        }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLayout: PageLayout?
        switch globalLayout {
        case nil, "reflowable": defaultLayout = .reflowable
        case "pre-paginated": defaultLayout = .fixed
        default: defaultLayout = nil
        }
        let spine = opf.descendants("spine").first?.children.filter { $0.name == "itemref" } ?? []
        let linear = spine.filter { $0.attributes["linear"] != "no" }
        let readingOrder = linear.isEmpty ? spine : linear
        var manifest: [String: String] = [:]
        for item in opf.descendants("item") {
            if let id = item.attributes["id"], let href = item.attributes["href"] { manifest[id] = href }
        }
        let base = packageURL.deletingLastPathComponent()
        var pages: [String: PageLayout] = [:]
        var fixedIDs = Set<String>()
        for ref in spine {
            guard let id = ref.attributes["idref"], let href = manifest[id],
                  let resource = try? manifestResource(href, relativeTo: base, in: root) else { continue }
            let properties = (ref.attributes["properties"] ?? "").split(whereSeparator: \.isWhitespace)
            let layout: PageLayout?
            if properties.contains("rendition:layout-pre-paginated") { layout = .fixed }
            else if properties.contains("rendition:layout-reflowable") { layout = .reflowable }
            else { layout = defaultLayout }
            pages[resource.url.standardizedFileURL.path] = layout
            if layout == .fixed { fixedIDs.insert(id) }
        }
        let isEntirelyFixed = !readingOrder.isEmpty && readingOrder.allSatisfy { ref in
            ref.attributes["idref"].map { fixedIDs.contains($0) } ?? false
        }
        return SpineLayout(pages: pages, isEntirelyFixed: isEntirelyFixed)
    }

    private static func packageDocument(in root: URL) throws -> URL {
        let container = try PublicationXML.read(root.appendingPathComponent("META-INF/container.xml"))
        guard let packagePath = container.descendants("rootfile").first?.attributes["full-path"] else {
            throw LocalBookImportError.invalid("EPUB 缺少 OPF 文件。")
        }
        let escaped = packagePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "%#?"))) ?? packagePath
        return try LocalBookFiles.resource(escaped, in: root)
    }

    private static func manifestResource(_ href: String, relativeTo base: URL, in root: URL) throws -> (path: String, url: URL) {
        let escaped = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(CharacterSet(charactersIn: "#%?"))) ?? href
        let prefix = root.standardizedFileURL.path + "/"
        guard let url = URL(string: escaped, relativeTo: base.appendingPathComponent("", isDirectory: true))?.absoluteURL,
              url.isFileURL, url.standardizedFileURL.path.hasPrefix(prefix) else {
            throw LocalBookImportError.invalid("EPUB 资源超出本书目录。")
        }
        let raw = String(url.standardizedFileURL.path.dropFirst(prefix.count))
        let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "%#?"))) ?? raw
        let path = encoded + (url.fragment.map { "#" + $0 } ?? "")
        return (path, try LocalBookFiles.resource(path, in: root))
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
