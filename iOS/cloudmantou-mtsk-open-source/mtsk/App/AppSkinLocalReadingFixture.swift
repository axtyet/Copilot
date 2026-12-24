#if DEBUG
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Explicit local-only UI fixture. Imports exercise the production publication pipeline.
@MainActor
enum AppSkinLocalReadingFixture {
    static func seed(into library: LocalBookLibrary) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("skin-local-reading-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(where: { $0 == "-ui-test-epub-fixed-fixture" || $0 == "-ui-test-epub-mixed-fixture" }),
           arguments.indices.contains(index + 1) {
            try await seedEPUBFixedPages(in: library, directory: directory, suffix: arguments[index + 1],
                mixed: arguments[index] == "-ui-test-epub-mixed-fixture")
            return
        }
        if let index = arguments.firstIndex(of: "-ui-test-epub-image-fixture"), arguments.indices.contains(index + 1) {
            try await seedEPUBImages(in: library, directory: directory, suffix: arguments[index + 1])
            return
        }
        if let index = arguments.firstIndex(of: "-ui-test-epub-table-fixture"), arguments.indices.contains(index + 1) {
            try await seedEPUBTables(in: library, directory: directory, suffix: arguments[index + 1])
            return
        }
        if let index = arguments.firstIndex(of: "-ui-test-epub-mode-fixture"), arguments.indices.contains(index + 1) {
            try await seedEPUBMode(in: library, directory: directory, suffix: arguments[index + 1])
            return
        }
        if arguments.contains("-ui-test-listening-novel"),
           let text = ProcessInfo.processInfo.environment["MTSK_UI_TEST_LISTENING_NOVEL"], !text.isEmpty {
            let novel = directory.appendingPathComponent("儒林外史听书验收.txt")
            try Data(text.utf8).write(to: novel)
            try await library.importFile(novel)
            return
        }
        let aliasFixture = arguments.contains("-ui-test-role-alias-fixture")
        let reviewFixture = arguments.contains("-ui-test-role-ai-review-fixture")
        let roleFixture = aliasFixture || reviewFixture || arguments.contains("-ui-test-role-analysis-fixture")
        let title: String
        if reviewFixture { title = "AI对白测试TXT" }
        else if aliasFixture { title = "角色别名测试TXT" }
        else { title = roleFixture ? "自动角色测试TXT" : "皮肤审计TXT" }
        let textURL = directory.appendingPathComponent(title + ".txt")
        let text = "第一章 离线正文\n" + (roleFixture
            ? "小女孩问：“爷爷，我们要去哪里？”老爷爷说道：“去河边看看。”\n" + String(repeating: "安静的村庄迎来了清晨。", count: 80)
            : String(repeating: "本地皮肤回归正文，不依赖网络。", count: 80))
        var fixture = text
        if aliasFixture { fixture += "\n这是别名合并测试的正文。" }
        if reviewFixture { fixture += "\n“我们等天亮。”\n“这里也很安静。”\n“这段保留旁白。”" }
        try Data(fixture.utf8).write(to: textURL)
        try await library.importFile(textURL)
        if aliasFixture, let book = library.books.first(where: { $0.title == title }) {
            try SpeechRoleStore.shared.save(SpeechRoleConfiguration(), for: LocalBookReadAloudSource.bookID(for: book), notify: false)
        }
        if reviewFixture, let book = library.books.first(where: { $0.title == title }) {
            let source = LocalBookReadAloudSource.make(book: book, pdfPageCount: 0, transform: .original)
            if let chapter = try await source.chapter(at: 0) {
                let range = (chapter.text as NSString).range(of: "“这段保留旁白。”")
                var config = SpeechRoleConfiguration()
                config.assign(roleID: nil, sourceID: chapter.sourceID, chapterID: chapter.chapterID, text: chapter.text, range: range)
                try SpeechRoleStore.shared.save(config, for: source.context.bookID, notify: false)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-txt-catalog-fixture") {
            let numeric = directory.appendingPathComponent("目录规则审计.txt")
            try Data("1. 开始\n目录规则测试正文甲。\n2. 后来\n目录规则测试正文乙。".utf8).write(to: numeric)
            try await library.importFile(numeric)
        }

        let epubURL = directory.appendingPathComponent("皮肤审计EPUB.epub")
        try Data(base64Encoded: "UEsDBBQAAAAIAAAAV11vYassFgAAABQAAAAIAAAAbWltZXR5cGVLLCjIyUxOLMnMz9NPLShN0q7KLAAAUEsDBBQAAAAIAAAAV11mwJLFOwAAAFIAAAAWAAAATUVUQS1JTkYvY29udGFpbmVyLnhtbLNJzs8rSczMSy2ysynKzy9Jy8xJLUYwFdJKc3J0CxJLMmzV/QOC9ZPy87P18gvS1PXtbPSR1OsjjAEAUEsDBBQAAAAIAAAAV13nhkV/ugAAADkBAAAMAAAAT1BTL2Jvb2sub3BmjZA7DsIwEESv4s4FAl/AcYEEEh0NB1glG7IidixnQaHlGHSRqHMrRI5BvkBJN5pZvRmt9hCf4IhGW2RIgMFoJs7RvO5Ne3s8m7pt6s3+sNZq9HUcELgI5rATW6r4HFCr2dPqi7HgKMWSjSZGKyiJZJxJkQVMewWeMayqjG0uhcWEYMlXj5EE73OKgalwaogXVXeifjAOLjOnk/8zhA+Fx8CE5QhR/eDPzNKTw7GmY3dN09LhbArV/K83UEsDBBQAAAAIAAAAV10WGSBHXwAAAGYAAAANAAAAT1BTL25hdi54aHRtbLPJKMnNsbNJyk+ptLPJSyxTKMrPSbVVT8lP1i3JT1a3s0lUyChKTbNVT85ILChJLdKrAGlQt3u+Zs2THQ3PVy9QeL5s9/Nd+5+tXfxsWruNfqKdjT7QGCAJMVIfbD4AUEsDBBQAAAAIAAAAV11eN3QcegAAAEgHAAARAAAAT1BTL2NoYXB0ZXIueGh0bWyzySjJzbGzScpPqbSzyTC0e75mzZMdDc9XL1B4vmz38137n61d/Gxau40+UMqmwO7ZnDVP52x4Pmvdi6YlT2fPe7p3EkT+/Z6eJzt6n+yb+2LrtOd7Jz7fPedxQ9Oo4lHFo4pHFY8qHlU8zBTb6BfY2ehDKk19cA0KAFBLAQIUAxQAAAAIAAAAV11vYassFgAAABQAAAAIAAAAAAAAAAAAAACAAQAAAABtaW1ldHlwZVBLAQIUAxQAAAAIAAAAV11mwJLFOwAAAFIAAAAWAAAAAAAAAAAAAACAATwAAABNRVRBLUlORi9jb250YWluZXIueG1sUEsBAhQDFAAAAAgAAABXXeeGRX+6AAAAOQEAAAwAAAAAAAAAAAAAAIABqwAAAE9QUy9ib29rLm9wZlBLAQIUAxQAAAAIAAAAV10WGSBHXwAAAGYAAAANAAAAAAAAAAAAAACAAY8BAABPUFMvbmF2LnhodG1sUEsBAhQDFAAAAAgAAABXXV43dBx6AAAASAcAABEAAAAAAAAAAAAAAIABGQIAAE9QUy9jaGFwdGVyLnhodG1sUEsFBgAAAAAFAAUALgEAAMICAAAAAA==")!.write(to: epubURL)
        try await library.importFile(epubURL)

        let pdfURL = directory.appendingPathComponent("皮肤审计PDF.pdf")
        if FileManager.default.fileExists(atPath: pdfURL.path) {
            try await library.importFile(pdfURL)
            return
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 390, height: 600))
        let data = renderer.pdfData { context in
            for page in 1...2 {
                context.beginPage()
                ("Local PDF fixture page \(page)" as NSString).draw(at: CGPoint(x: 30, y: 50),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        try data.write(to: pdfURL)
        try await library.importFile(pdfURL)
    }

    private static func seedEPUBMode(in library: LocalBookLibrary, directory: URL, suffix: String) async throws {
        let first = "原书模式验收甲-" + suffix
        for title in [first, "原书模式验收乙-" + suffix] {
            let file = directory.appendingPathComponent(title + ".epub")
            var zip = try StoredZipWriter(url: file)
            try zip.add(name: "mimetype", data: Data("application/epub+zip".utf8))
            let paragraphs = (1...24).map { "<p>第二章旧位置测试，第 \($0) 段。用于核对竖向阅读进度。</p>" }.joined()
            let files = [
                "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
                  <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
                "OPS/book.opf": """
                <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
                  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:identifier id="book-id">urn:epub-fixture:\(title)</dc:identifier><dc:title>\(title)</dc:title>
                    <dc:language>zh</dc:language><meta property="dcterms:modified">2026-11-26T00:00:00Z</meta>
                  </metadata>
                  <manifest>
                    <item id="navigation" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                    <item id="first" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
                    <item id="second" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
                    <item id="appendix" href="appendix.xhtml" media-type="application/xhtml+xml"/>
                    <item id="footnote-image" href="figures/footnote.svg" media-type="image/svg+xml"/>
                  </manifest>
                  <spine><itemref idref="first"/><itemref idref="second"/></spine>
                </package>
                """,
                "OPS/nav.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
                  <head><title>目录</title></head><body><nav epub:type="toc"><ol>
                    <li><a href="chapter1.xhtml">第一章入口</a></li>
                    <li><a href="chapter2.xhtml#middle">第二章中段</a></li>
                    <li><a href="appendix.xhtml">附录预览</a></li>
                  </ol></nav></body>
                </html>
                """,
                "OPS/chapter1.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title>
                  <style>body::before { content: ''; position: fixed; right: 0; top: 35%; bottom: 35%;
                           width: 28px; background: rgb(179, 45, 66); }</style></head>
                  <body><h1>第一章出版标题</h1><p>本章用于验证上一章和下一章。</p>
                    <a href="chapter2.xhtml#middle">跳到第二章中段</a>
                    <p id="legacy-note">旧式脚注内容。</p>
                  </body>
                </html>
                """,
                "OPS/chapter2.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>第二章</title>
                  <style>p { margin-block: 1.25em; }
                    body::before { content: ''; position: fixed; right: 0; top: 35%; bottom: 35%;
                                   width: 28px; background: rgb(60, 103, 175); }
                    #middle { height: 72px; margin: 0; background: rgb(24, 136, 87); }
                    .fixture-note-links { display: flex; height: 64px; }
                    .fixture-note-links a { display: grid; flex: 1; place-items: center; }
                    .author-notes aside { min-height: 128px; padding: 8px; background: rgb(176, 73, 124); }
                  </style></head>
                  <body><h1>第二章出版标题</h1>\(paragraphs)
                    <h2 id="middle">第二章原书锚点</h2>
                    <div class="fixture-note-links">
                      <a epub:type="noteref" href="#同章注释">同章脚注</a>
                      <a role="doc-noteref" href="appendix.xhtml#cross-note">跨文件脚注</a>
                      <a href="chapter1.xhtml#legacy-note">旧式脚注</a>
                    </div>
                    \(paragraphs)
                    <p>第二章结束。</p>
                    <section class="author-notes">
                      <aside id="同章注释" epub:type="footnote" hidden="hidden"><strong>同一章的原样式脚注。</strong></aside>
                    </section>
                  </body>
                </html>
                """,
                "OPS/appendix.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml"><head><title>附录</title>
                  <style>body::before { content: ''; position: fixed; right: 0; top: 35%; bottom: 50%;
                           width: 28px; background: rgb(113, 64, 154); }
                    #cross-note img { display: block; width: 100%; height: 128px; }
                  </style></head>
                  <body><h1>附录离线内容</h1>
                    <aside id="cross-note" role="doc-footnote" hidden="hidden">
                      <img src="figures/footnote.svg" alt="跨文件脚注图示"/>
                      <p>这条脚注使用相对路径的书内插图。</p>
                    </aside>
                  </body>
                </html>
                """,
                "OPS/figures/footnote.svg": """
                <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32" preserveAspectRatio="none">
                  <rect width="32" height="32" fill="#7053be"/>
                </svg>
                """
            ]
            for name in files.keys.sorted() {
                try zip.add(name: name, data: Data(files[name, default: ""].utf8))
            }
            try zip.finish()
            try await library.importFile(file)
            if title == first, let book = library.books.first(where: { $0.title == title }), book.lastReadAt == nil {
                try await library.saveRestoredProgress(id: book.id, chapter: 1, progression: 0.46,
                    resourcePath: "OPS/chapter2.xhtml", textOffset: nil, comicPageOffset: nil)
            }
        }
    }

    private static func seedEPUBTables(in library: LocalBookLibrary, directory: URL, suffix: String) async throws {
        let title = "原书表格验收-" + suffix
        let file = directory.appendingPathComponent(title + ".epub")
        var zip = try StoredZipWriter(url: file)
        try zip.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        let rows = (1...24).map { "<tr><th scope='row'>项目 \($0)</th><td>同期数据</td><td>本期数据</td></tr>" }.joined()
        let files = [
            "META-INF/container.xml": """
            <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
              <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """,
            "OPS/book.opf": """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="book-id">urn:epub-table-fixture:\(suffix)</dc:identifier>
                <dc:title>\(title)</dc:title><dc:language>zh</dc:language>
                <meta property="dcterms:modified">2026-11-26T00:00:00Z</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="tables" href="tables.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine><itemref idref="tables"/></spine>
            </package>
            """,
            "OPS/nav.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>目录</title></head><body><nav epub:type="toc"><ol>
                <li><a href="tables.xhtml#table-anchor">表格样章</a></li>
              </ol></nav></body>
            </html>
            """,
            "OPS/tables.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>表格样章</title>
                <meta name="viewport" content="width=device-width,initial-scale=1"/>
                <style>
                  body { margin: 0 12px; }
                  .preface { height: 110vh; background: rgb(61, 102, 142); }
                  #table-anchor { height: 64px; margin: 0; background: rgb(29, 129, 94); }
                  #narrow { width: 220px; height: 56px; }
                  #samples > #narrow th { background: rgb(100, 73, 160); }
                  #wide { width: 672px; border-collapse: collapse; table-layout: fixed; margin-top: 12px; }
                  #wide caption { height: 30px; background: rgb(178, 116, 21); }
                  #wide th, #wide td { border: 1px solid; height: 55px; }
                  #left-heading { background: rgb(40, 87, 164); }
                  #right-heading { background: rgb(170, 48, 70); }
                  #right-heading a { display: grid; place-items: center; min-height: 54px; color: white; }
                  #tail { height: 380px; margin: 0; background: rgb(27, 114, 136); }
                  #table-note { min-height: 128px; padding: 8px; background: rgb(176, 73, 124); }
                </style>
              </head>
              <body>
                <div class="preface"><h1>出版表格样章</h1><p>离线表格示例，含合并表头及脚注。</p></div>
                <h2 id="table-anchor">表格原书锚点</h2>
                <section id="samples">
                  <table id="narrow"><tbody><tr><th>窄表标题</th><td>合计</td></tr></tbody></table>
                  <table id="wide">
                    <caption>出版表格标题</caption>
                    <thead>
                      <tr><th id="left-heading" rowspan="2">指标</th><th colspan="2">区间对照</th></tr>
                      <tr><th>同期</th><th id="right-heading"><a epub:type="noteref" href="#table-note">本期脚注</a></th></tr>
                    </thead>
                    <tbody>\(rows)</tbody>
                  </table>
                </section>
                <p id="tail">长表之后的正文。</p>
                <aside id="table-note" epub:type="footnote" hidden="hidden">保留原样式的表内脚注。</aside>
              </body>
            </html>
            """
        ]
        for (name, contents) in files.sorted(by: { $0.key < $1.key }) {
            try zip.add(name: name, data: Data(contents.utf8))
        }
        try zip.finish()
        try await library.importFile(file)
    }

    private static func seedEPUBImages(in library: LocalBookLibrary, directory: URL, suffix: String) async throws {
        let title = "原书插图验收-" + suffix
        let file = directory.appendingPathComponent(title + ".epub")
        var zip = try StoredZipWriter(url: file)
        try zip.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        let files = [
            "META-INF/container.xml": """
            <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
              <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """,
            "OPS/book.opf": """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="book-id">urn:epub-image-fixture:\(suffix)</dc:identifier>
                <dc:title>\(title)</dc:title><dc:language>zh</dc:language>
                <meta property="dcterms:modified">2026-11-26T00:00:00Z</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="gallery" href="text/gallery.xhtml" media-type="application/xhtml+xml"/>
                <item id="poster" href="text/poster.xhtml" media-type="application/xhtml+xml"/>
                <item id="detail" href="art/detail%20large.PNG" media-type="image/png"/>
                <item id="thumb" href="art/thumb.png" media-type="image/png"/>
                <item id="diagram" href="art/diagram.svg" media-type="image/svg+xml"/>
                <item id="animation" href="art/animation.gif" media-type="image/gif"/>
                <item id="photo" href="art/poster.jpg" media-type="image/jpeg"/>
              </manifest>
              <spine><itemref idref="gallery"/><itemref idref="poster"/></spine>
            </package>
            """,
            "OPS/nav.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>目录</title></head><body><nav epub:type="toc"><ol>
                <li><a href="text/gallery.xhtml#gallery">插图样章</a></li>
                <li><a href="text/poster.xhtml">满幅插图</a></li>
              </ol></nav></body>
            </html>
            """,
            "OPS/text/gallery.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xmlns:xlink="http://www.w3.org/1999/xlink">
              <head><title>插图样章</title><meta name="viewport" content="width=device-width,initial-scale=1"/>
                <style>
                  body { margin: 0 12px; }
                  .preface, .tail { height: 110vh; margin: 0; }
                  #gallery { height: 64px; margin: 0; background: rgb(29, 129, 94); }
                  table { width: 660px; border-collapse: collapse; table-layout: fixed; }
                  td { height: 156px; padding: 0; }
                  .filler { background: rgb(43, 100, 140); }
                  td img { display: block; width: 100%; height: 104px; }
                  .examples { display: flex; height: 104px; }
                  .examples > * { width: 50%; }
                  .examples img { display: block; width: 100%; height: 100%; }
                  .animation { display: block; width: 240px; height: 140px; margin: 0 auto; }
                  #illustration-note { min-height: 128px; padding: 8px; background: rgb(176, 73, 124); }
                </style>
              </head>
              <body>
                <p class="preface">从旧书已保存的锚点续读插图。</p>
                <h2 id="gallery">插图阅读锚点</h2>
                <table>
                  <colgroup><col style="width: 400px"/><col style="width: 260px"/></colgroup>
                  <tbody><tr><td class="filler">宽表内的原图</td>
                    <td><picture><source srcset="../art/detail%20large.PNG"/>
                      <img src="../art/thumb.png" alt="可放大的表格插图"/></picture></td></tr></tbody>
                </table>
                <div class="examples">
                  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 180 104" preserveAspectRatio="none">
                    <image xlink:href="../art/diagram.svg" width="180" height="104" aria-label="书内矢量插图"/>
                  </svg>
                  <a epub:type="noteref" href="#illustration-note"><img src="../art/thumb.png" alt="打开图片脚注"/></a>
                </div>
                <img class="animation" src="../art/animation.gif" alt="两帧交替的动图"/>
                <p class="tail">插图之后的正文。</p>
                <aside id="illustration-note" epub:type="footnote" hidden="hidden">图片链接仍可打开原书脚注。</aside>
              </body>
            </html>
            """,
            "OPS/text/poster.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>满幅插图</title><meta name="viewport" content="width=device-width,initial-scale=1"/>
                <style>body { margin: 0; } img { display: block; width: 100vw; height: 100vh; object-fit: cover; }</style>
              </head><body><img src="../art/poster.jpg" alt="整页 JPEG 插图"/></body>
            </html>
            """,
            "OPS/art/diagram.svg": """
            <svg xmlns="http://www.w3.org/2000/svg" width="180" height="104" viewBox="0 0 180 104">
              <rect width="180" height="104" fill="#7757b9"/>
            </svg>
            """
        ]
        for (name, contents) in files.sorted(by: { $0.key < $1.key }) {
            try zip.add(name: name, data: Data(contents.utf8))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let large = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1600), format: format)
        let stripes = large.pngData { context in
            UIColor(red: 209 / 255, green: 66 / 255, blue: 49 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 1600))
            UIColor(red: 40 / 255, green: 87 / 255, blue: 171 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 600, y: 0, width: 1200, height: 1600))
            UIColor(red: 30 / 255, green: 155 / 255, blue: 104 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 1800, y: 0, width: 600, height: 1600))
        }
        try zip.add(name: "OPS/art/detail large.PNG", data: stripes)
        let small = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90), format: format)
        func fill(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, in context: UIGraphicsImageRendererContext) {
            UIColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: CGSize(width: 120, height: 90)))
        }
        try zip.add(name: "OPS/art/thumb.png", data: small.pngData { fill(80, 114, 45, in: $0) })
        try zip.add(name: "OPS/art/poster.jpg", data: small.jpegData(withCompressionQuality: 0.95) { fill(184, 112, 32, in: $0) })
        let gif = NSMutableData()
        guard let animation = CGImageDestinationCreateWithData(gif, UTType.gif.identifier as CFString, 2, nil),
              let first = small.image(actions: { fill(199, 52, 116, in: $0) }).cgImage,
              let second = small.image(actions: { fill(26, 154, 153, in: $0) }).cgImage else {
            throw LocalBookImportError.invalid("无法生成 EPUB 动图样书。")
        }
        CGImageDestinationSetProperties(animation, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        CGImageDestinationAddImage(animation, first, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.65]] as CFDictionary)
        CGImageDestinationAddImage(animation, second, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.05]] as CFDictionary)
        guard CGImageDestinationFinalize(animation) else { throw LocalBookImportError.invalid("无法保存 EPUB 动图样书。") }
        try zip.add(name: "OPS/art/animation.gif", data: gif as Data)
        try zip.finish()
        try await library.importFile(file)
        if let book = library.books.first(where: { $0.title == title }) {
            UserDefaults.standard.set(true, forKey: book.originalEPUBPreferenceKey)
            if book.lastReadAt == nil {
                try await library.saveRestoredProgress(id: book.id, chapter: 0, progression: 0.4,
                    resourcePath: "OPS/text/gallery.xhtml#gallery", textOffset: nil, comicPageOffset: nil)
            }
        }
    }

    private static func seedEPUBFixedPages(in library: LocalBookLibrary, directory: URL, suffix: String, mixed: Bool) async throws {
        let cover = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>固定版式封面</title>
          <meta name="viewport" content="width=900, height=1200, initial-scale=2"/>
          <meta name="viewport" content="width=560, height=700"/>
          <style>
            html, body { margin: 0; width: 100%; height: 100%; background: rgb(245, 231, 204); }
            .corner { position: absolute; width: 140px; height: 140px; }
            .top-left { top: 0; left: 0; background: rgb(201, 50, 125); }
            @media (min-width: 850px) and (min-height: 1100px) {
              .top-left { background: rgb(209, 66, 49); }
            }
            .top-right { top: 0; left: 760px; background: rgb(40, 87, 171); }
            .bottom-left { top: 1060px; left: 0; background: rgb(30, 155, 104); }
            .bottom-right { top: 1060px; left: 760px; background: rgb(119, 87, 185); }
            #cover-label { position: absolute; top: 180px; left: 80px; color: black; }
            #next-panel { position: absolute; top: 505px; left: 360px; width: 180px; height: 190px;
                          background: rgb(178, 116, 21); color: black; }
          </style></head>
          <body><h1 id="cover-label">固定版式封面</h1>
            <div class="corner top-left"></div><div class="corner top-right"></div>
            <div class="corner bottom-left"></div><div class="corner bottom-right"></div>
            <img src="stamp.svg" alt="" style="position: absolute; top: 280px; left: 70px; width: 24px; height: 24px;"/>
            <a id="next-panel" href="plate.svg#plate-center" aria-label="打开横版 SVG"></a>
          </body>
        </html>
        """
        let plate = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
             width="300" height="195" viewBox="-60,-30,1200,780">
          <title>横版 SVG 插图</title>
          <rect id="plate-center" x="-60" y="-30" width="1200" height="780" fill="#506572"/>
          <rect x="-60" y="-30" width="150" height="110" fill="#b0497c"/>
          <rect x="990" y="-30" width="150" height="110" fill="#40aa70"/>
          <rect x="-60" y="640" width="150" height="110" fill="#544c95"/>
          <rect x="990" y="640" width="150" height="110" fill="#ba6e24"/>
          <image href="stamp.svg" x="210" y="150" width="24" height="24"/>
          <a xlink:href="cover.xhtml#cover-label">
            <rect x="360" y="285" width="360" height="150" fill="#ab4169"/>
            <text x="435" y="370" fill="white" font-size="28">返回封面</text>
          </a>
        </svg>
        """
        let flow = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>混排正文</title>
          <style>
            body::before { content: ''; position: fixed; right: 0; top: 35%; width: 28px; height: 30vh; background: rgb(60, 103, 175); }
            .intro, .tail { height: 110vh; margin: 0; }
            #flow-target { height: 72px; margin: 0; background: rgb(24, 136, 87); }
          </style></head>
          <body><p class="intro">这一节按设备宽度重新排版。</p>
            <h2 id="flow-target">混排章节目录锚点</h2><p class="tail">锚点之后仍可向下阅读。</p>
          </body>
        </html>
        """
        let fallback = """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>缺失尺寸的固定页</title>
          <meta name="viewport" content="width=device-width, height=0"/>
          <style>html, body { margin: 0; min-height: 100%; background: rgb(99, 72, 142); }</style>
          </head><body><h1>页面使用当前视口</h1><img src="stamp.svg" alt="" width="24" height="24"/></body>
        </html>
        """
        let title = (mixed ? "固定混排验收-" : "固定单页验收-") + suffix
        let spine = mixed
            ? #"<itemref idref="cover"/><itemref idref="flow" properties="rendition:layout-reflowable"/><itemref idref="plate"/>"#
            : #"<itemref idref="cover"/><itemref idref="plate"/><itemref idref="fallback"/>"#
        let navigation = mixed
            ? #"<li><a href="flow.xhtml#flow-target">混排正文中段</a></li><li><a href="plate.svg#plate-center">横版 SVG 插图</a></li>"#
            : #"<li><a href="plate.svg#plate-center">横版 SVG 插图</a></li><li><a href="fallback.xhtml">缺失尺寸的固定页</a></li>"#
        let files = [
            "META-INF/container.xml": "<container><rootfiles><rootfile full-path='OPS/book.opf'/></rootfiles></container>",
            "OPS/book.opf": """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="book-id">urn:epub-fixed-fixture:\(title)</dc:identifier>
                <dc:title>\(title)</dc:title><dc:language>zh</dc:language>
                <meta property="dcterms:modified">2026-11-26T00:00:00Z</meta>
                <meta property="rendition:layout">pre-paginated</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
                <item id="flow" href="flow.xhtml" media-type="application/xhtml+xml"/>
                <item id="plate" href="plate.svg" media-type="image/svg+xml"/>
                <item id="fallback" href="fallback.xhtml" media-type="application/xhtml+xml"/>
                <item id="stamp" href="stamp.svg" media-type="image/svg+xml"/>
              </manifest>
              <spine>\(spine)</spine>
            </package>
            """,
            "OPS/nav.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>目录</title></head><body><nav epub:type="toc"><ol>
                <li><a href="cover.xhtml#cover-label">固定版式封面</a></li>\(navigation)
              </ol></nav></body>
            </html>
            """,
            "OPS/cover.xhtml": cover,
            "OPS/plate.svg": plate,
            "OPS/flow.xhtml": flow,
            "OPS/fallback.xhtml": fallback,
            "OPS/stamp.svg": ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#355b6e"/></svg>"##
        ]
        let file = directory.appendingPathComponent(title + ".epub")
        var zip = try StoredZipWriter(url: file)
        try zip.add(name: "mimetype", data: Data("application/epub+zip".utf8))
        for (name, contents) in files.sorted(by: { $0.key < $1.key }) {
            try zip.add(name: name, data: Data(contents.utf8))
        }
        try zip.finish()
        try await library.importFile(file)
        if !mixed, let book = library.books.first(where: { $0.title == title }), book.lastReadAt == nil {
            // The saved resource is authoritative even when an older record has the wrong index and a scroll ratio.
            try await library.saveRestoredProgress(id: book.id, chapter: 0, progression: 0.64,
                resourcePath: "OPS/plate.svg#plate-center", textOffset: 16, comicPageOffset: nil)
        }
    }

    static func aiReviewSuggestions(for review: SpeechRoleAIReview) throws -> [Int: [SpeechRoleAIAnalyzer.Candidate]]? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-ui-testing"), arguments.contains("-ui-test-role-ai-review-fixture"),
              arguments.contains("-ui-test-role-ai-review-suggestions") else { return nil }
        let assignments = review.dialogues.map { dialogue -> [String: Any] in
            let names = dialogue.text.contains("等天亮") ? ["小女孩", "林子"] : []
            let candidates: [[String: Any]] = names.map {
                ["speaker": $0, "gender": "unknown", "age": "unknown", "confidence": 0.9]
            }
            return ["id": dialogue.id, "candidates": candidates]
        }
        let data = try JSONSerialization.data(withJSONObject: ["assignments": assignments])
        return try SpeechRoleAIAnalyzer.validated(data, dialogues: review.dialogues)
    }
}
#endif
