//
//  ComicChapterManifest.swift
//  mtsk
//
//  PR-2 漫画章节清单：漫画阅读器的唯一标准章节输入。
//  身份（章节）与资源身份（图片文件）分离：同一图片可被多页引用，
//  两页不因引用同一图片而变成同一页。签名过期刷新地址不改变页身份。
//

import Foundation

/// 漫画章节清单：有序页面 + 章节身份 + 内容版本。
struct ComicChapterManifest: Sendable, Equatable, Codable {
    let bookID: String
    let sourceID: String
    let chapterID: String
    let chapterURL: String
    let chapterIndex: Int
    let title: String
    /// 内容版本（正文指纹）：原文变化即失效，驱动清单缓存刷新。
    let revision: String
    let pages: [ComicPage]
    /// 章节级图片解码规则原文（imageDecode），由 PR-3 管线执行，本层只透传。
    let decodeRule: String?
    /// 章节级图片显示提示原文（imageStyle），由 PR-4 阅读器解释，本层只透传。
    let displayHintRaw: String?
    /// 混合内容块顺序（图文混排不断章；纯漫画章节可为空，按 pages 渲染）。
    let blocks: [ComicContentBlock]
    let fetchedAt: Date
    /// 章节正文请求最终响应地址（处理重定向后的实际 URL，用于相对图片基准与防盗链）。
    let finalURL: String?

    init(
        bookID: String,
        sourceID: String,
        chapterID: String,
        chapterURL: String,
        chapterIndex: Int,
        title: String,
        revision: String,
        pages: [ComicPage],
        decodeRule: String? = nil,
        displayHintRaw: String? = nil,
        blocks: [ComicContentBlock] = [],
        fetchedAt: Date = Date(),
        finalURL: String? = nil
    ) {
        self.bookID = bookID
        self.sourceID = sourceID
        self.chapterID = chapterID
        self.chapterURL = chapterURL
        self.chapterIndex = chapterIndex
        self.title = title
        self.revision = revision
        self.pages = pages
        self.decodeRule = decodeRule
        self.displayHintRaw = displayHintRaw
        self.blocks = blocks
        self.fetchedAt = fetchedAt
        self.finalURL = finalURL
    }

    /// 稳定页身份：章节 ID + 页序号（与图片 URL 无关，签名刷新不漂移）。
    static func pageID(chapterID: String, pageIndex: Int) -> String {
        "\(chapterID)#page-\(pageIndex)"
    }
}

/// 漫画页：位置 + 资源引用（不持有图片字节）。
struct ComicPage: Sendable, Equatable, Codable, Identifiable {
    var id: String { pageID }
    let pageID: String
    let pageIndex: Int
    let resource: ComicImageResource
}

/// 图片资源引用。
struct ComicImageResource: Sendable, Equatable, Codable {
    /// 标签中的原始引用（含可能的 Legado 请求选项）。
    let originalReference: String
    /// 解析后的请求地址（相对地址已绝对化，`{...}` 选项已分离）。
    let resolvedURL: String
    let hasRequestOptions: Bool
    let isDataURL: Bool
    var isNativeUnavailablePage: Bool {
        originalReference == XBSMediaContent.unavailableComicReference || resolvedURL == XBSMediaContent.unavailableComicReference
    }
    /// 是否为已落盘的本地文件（正文内联解码产物；管线按本地资源处理）。
    var isLocalFile: Bool {
        resolvedURL.lowercased().hasPrefix("file:")
    }
}

/// 图片请求上下文：书源身份 + 章节来源 + 授权作用域（PR-3 构造真实请求用）。
struct ComicImageRequestContext: Sendable, Equatable, Codable {
    let sourceID: String
    let bookID: String
    let chapterURL: String
    /// 构造请求时的章节最终响应地址（相对 URL 解析与 Referer 语义基准）。
    let finalURL: String?
}

/// 混合内容块：保留图文混排的正文块顺序。
enum ComicContentBlock: Sendable, Equatable, Codable {
    case text(String)
    case image(pageIndex: Int)
}
