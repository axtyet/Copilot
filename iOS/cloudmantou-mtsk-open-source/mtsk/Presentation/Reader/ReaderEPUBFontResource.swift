import Foundation
import WebKit

/// WebKit does not inherit Core Text's process font registration. Only imported
/// font files in the resource manifest are served by this local URL scheme.
@MainActor
final class ReaderFontURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let library: ReaderAppearanceLibrary
    init(library: ReaderAppearanceLibrary? = nil) { self.library = library ?? .shared }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.scheme == "mtsk-reader-font",
              url.host == "resource",
              let font = library.fonts.first(where: { $0.id.uuidString == url.lastPathComponent }),
              let file = library.fontURL(for: font.postScriptName) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        do {
            let data = try Data(contentsOf: file)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": file.pathExtension == "otf" ? "font/otf" : "font/ttf",
                "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*"
            ])!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch { urlSchemeTask.didFailWithError(error) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
