//
//  ComicImageListExtractor.swift
//  mtsk
//
//  PR-1 漫画基线：从章节正文 HTML 提取有序图片清单。
//  对齐 Android `BookHelp.flowImages` 外部行为：按 DOM 顺序、以章节 URL 为基准绝对化；
//  在此之上处理 iOS 已验证的扩展语义：data-src 懒加载、Legado `{...}` 请求选项、
//  data: 内联图片。重复图片按页保留（身份问题归 PR-2 manifest 解决）。
//
//  本阶段只生成清单，不下载、不解码（见 PR-3 管线）。
//

import Foundation

/// 章节中的一张图片引用（PR-2 manifest 的输入）。
struct ComicImageReference: Sendable, Equatable {
    /// 标签中的原始引用（含可能的 Legado 请求选项）。
    let originalReference: String
    /// 解析后的真实请求地址（相对 URL 已按章节地址绝对化，`{...}` 选项已分离）。
    let resolvedURL: String
    /// 是否携带 Legado 请求选项（`{...}` 部分，需要走 AnalyzeUrl 语义）。
    let hasRequestOptions: Bool
    /// 是否为 data: 内联数据（本地资源，不走网络）。
    let isDataURL: Bool
}

/// 图片清单提取失败（结构化诊断，区分“解析失败”与“列表为空”）。
enum ComicImageListError: Error, Equatable, Sendable {
    /// 输入为空（上游规则解析失败或章节无正文）。
    case emptyContent
    /// 有正文但未提取到任何图片。
    case noImagesFound
}

enum ComicImageListExtractor {
    /// 按 DOM 顺序提取图片引用；重复保留，空引用/`javascript:` 跳过。
    /// 与 `LegadoHtmlFormatter.formatKeepImg` 共用同一 img 正则与参数切分，
    /// 两处行为不一致即为回归。
    static func extract(
        from html: String?,
        chapterURL: String
    ) -> Result<[ComicImageReference], ComicImageListError> {
        guard let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyContent)
        }
        let cleanBase = LegadoURLOptionSplitter.splitRawURLOptions(chapterURL).url
        let baseURL = URL(string: cleanBase)
        var references: [ComicImageReference] = []
        let nsHtml = html as NSString
        let matches = LegadoHtmlFormatter.formatImagePattern.matches(
            in: html,
            range: NSRange(location: 0, length: nsHtml.length)
        )
        for match in matches {
            var targetURL = ""
            var rawReference = ""
            var hasOptions = false
            if match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound {
                // src 携带 Legado 请求选项：分离真实 URL 与 `{...}` 参数。
                // originalReference 保留完整原文（含选项），resolvedURL 只含可请求地址。
                let group = nsHtml.substring(with: match.range(at: 1))
                rawReference = group
                let nsGroup = group as NSString
                let paramMatches = LegadoHtmlFormatter.paramPattern.matches(
                    in: group,
                    range: NSRange(location: 0, length: nsGroup.length)
                )
                if let firstParam = paramMatches.first {
                    targetURL = nsGroup.substring(to: firstParam.range.location)
                    hasOptions = true
                } else {
                    targetURL = group
                }
            } else if match.numberOfRanges > 2 && match.range(at: 2).location != NSNotFound {
                targetURL = nsHtml.substring(with: match.range(at: 2))
                rawReference = targetURL
            } else if match.numberOfRanges > 3 && match.range(at: 3).location != NSNotFound {
                targetURL = nsHtml.substring(with: match.range(at: 3))
                rawReference = targetURL
            }
            let trimmed = targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed == XBSMediaContent.unavailableComicReference {
                references.append(ComicImageReference(originalReference: trimmed, resolvedURL: XBSMediaContent.unavailableComicPage,
                                                      hasRequestOptions: false, isDataURL: false))
                continue
            }
            if trimmed.lowercased().hasPrefix("javascript") { continue }
            if trimmed.lowercased().hasPrefix("data:") {
                references.append(ComicImageReference(
                    originalReference: rawReference.trimmingCharacters(in: .whitespacesAndNewlines),
                    resolvedURL: trimmed,
                    hasRequestOptions: false,
                    isDataURL: true
                ))
                continue
            }
            let resolved = LegadoHtmlFormatter.getAbsoluteURL(redirectURL: baseURL, relativePath: trimmed)
            guard !resolved.isEmpty else { continue }
            references.append(ComicImageReference(
                originalReference: rawReference.trimmingCharacters(in: .whitespacesAndNewlines),
                resolvedURL: resolved,
                hasRequestOptions: hasOptions,
                isDataURL: false
            ))
        }
        guard !references.isEmpty else {
            return .failure(.noImagesFound)
        }
        return .success(references)
    }
}
