//
//  ComicCatalogResolver.swift
//  mtsk
//
//  漫画目录解析：装配层快照优先；缺席时走与文字阅读器同一条策略 ——
//  先由详情规则（`ruleBookInfo.tocUrl`）解析出**真实目录地址**，再取目录。
//
//  从 `ComicReaderBootstrapView` 抽出来是为了可测：这条路径正是
//  「书架点漫画却把 detailURL 直接当 TOC」那个线上缺陷的位置，
//  埋在 SwiftUI View 的私有方法里就只能靠真机回归。
//

import Foundation

/// 目录获取失败分类：不允许把网络/鉴权/规则错误一律说成「本书暂无可用目录」。
enum ComicCatalogError: LocalizedError, Equatable {
    /// 书架/深链路径缺少详情地址，无法解析目录地址。
    case missingDetailURL
    /// 候选里挑不出目录地址（防御分支，见 `resolve` 的说明）。
    case unresolvedChapterListURL
    /// 目录请求成功但没有任何章节（这本书确实没有目录）。
    case empty
    /// 目录请求失败，携带书源给出的原因。
    case unavailable(reason: String)

    var errorDescription: String? {
        switch self {
        case .missingDetailURL:
            return "缺少书籍详情地址，无法解析目录地址。"
        case .unresolvedChapterListURL:
            return "书源没有给出可用的目录地址。"
        case .empty:
            return "书源返回的目录里没有任何章节。"
        case .unavailable(let reason):
            return reason.isEmpty ? "目录请求失败，书源未给出原因。" : "目录请求失败：\(reason)"
        }
    }
}

/// 书源上下文（漫画模块私有）。仓库里详情/目录/正文各链路历来各持一份
/// `legadoBookContext`，此处只保证漫画自己的两个入口（目录解析 / 章节正文）取值一致。
func comicBookContext(
    context: ComicLaunchContext,
    bookURL: String? = nil,
    chapterListURL: String? = nil
) -> [String: String] {
    let detail = (bookURL ?? context.bookURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let toc = (chapterListURL ?? context.tocURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let name = context.title.trimmingCharacters(in: .whitespacesAndNewlines)
    var values = [
        "bookUrl": detail.isEmpty ? toc : detail,
        "url": detail.isEmpty ? toc : detail,
        "tocUrl": toc.isEmpty ? detail : toc,
        "chapterListUrl": toc.isEmpty ? detail : toc,
        "bookName": name,
        "name": name,
        "title": name
    ]
    if let author = context.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
        values["author"] = author
    }
    return values.filter { !$0.value.isEmpty }
}

/// 目录解析。两个数据依赖用闭包注入，测试可以直接断言「先详情、后目录」的调用顺序与参数。
struct ComicCatalogResolver {
    typealias FetchDetail = (String, String, [String: String]) async throws -> BookDetailModel
    typealias FetchChapterList = (String, String, [String: String]) async throws -> ([ChapterItem], SourceRunReport)

    let fetchDetail: FetchDetail
    let fetchChapterList: FetchChapterList

    /// 解析目录。
    ///
    /// 详情地址不等于目录地址：书架路径只带 `detailURL`，把它直接喂给 `ruleToc`
    /// 只在「详情页恰好是目录页」的源上碰巧成立。`context.tocURL` 已知时
    /// （详情页入口）直接用，不重复请求。
    ///
    /// 注意 `preferredChapterListURL(for:fallback:)` 的候选顺序是
    /// `[detail.chapterListUrl, fallback(detailURL), detail.url]`：只要详情地址非空，
    /// 就**一定**能挑出一个候选。所以「详情规则没有给出目录地址」不会变成
    /// `unresolvedChapterListURL`，而是静默退化成「拿详情地址当目录」——
    /// 与文字阅读器现有兼容策略一致，是已知取舍，不是本层能拦下的错误。
    /// `unresolvedChapterListURL` 因此只是防御分支（详情地址为空时才会走到）。
    ///
    /// 失败必须如实抛出：网络、鉴权、规则、脚本错误都不允许被伪装成「本书没有目录」。
    func resolve(
        _ context: ComicLaunchContext, latestShelfChapters: [ChapterItem]? = nil
    ) async throws -> [ComicChapterDescriptor] {
        if let latestShelfChapters {
            let refreshed = descriptors(for: latestShelfChapters, context: context, tocURL: context.tocURL)
            if !refreshed.isEmpty { return refreshed }
        }
        if !context.chapters.isEmpty { return context.chapters }

        let knownChapterListURL = (context.tocURL ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tocURL: String
        if !knownChapterListURL.isEmpty {
            tocURL = knownChapterListURL
        } else {
            let detailURL = (context.bookURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !detailURL.isEmpty else {
                throw ComicCatalogError.missingDetailURL
            }
            // 与文字阅读器同一条策略（同 SwitchBookSourceUseCase / BookshelfViewModel）。
            let detail = try await fetchDetail(
                context.sourceID,
                detailURL,
                comicBookContext(context: context, chapterListURL: detailURL)
            )
            let resolved = preferredChapterListURL(for: detail, fallback: detailURL)
            guard !resolved.isEmpty else {
                throw ComicCatalogError.unresolvedChapterListURL
            }
            tocURL = resolved
        }

        let (items, report) = try await fetchChapterList(
            context.sourceID,
            tocURL,
            comicBookContext(context: context, chapterListURL: tocURL)
        )
        let chapters = descriptors(for: items, context: context, tocURL: tocURL)
        guard !chapters.isEmpty else {
            // 空目录与「取目录失败」必须分开：书源自己说失败时带出它的原因。
            throw report.success
                ? ComicCatalogError.empty
                : ComicCatalogError.unavailable(reason: report.message ?? "")
        }
        return chapters
    }

    private func descriptors(
        for items: [ChapterItem], context: ComicLaunchContext, tocURL: String?
    ) -> [ComicChapterDescriptor] {
        items
            .filter { !$0.isVolume }
            .map { ComicChapterDescriptor(chapter: $0, bookURL: context.bookURL, tocURL: tocURL) }
    }
}
