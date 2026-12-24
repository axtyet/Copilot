//
//  MangaSourceCompatibility.swift
//  mtsk
//
//  PR-1 漫画基线：漫画书源独立兼容性评估。
//  只看书源声明（类型 + 正文/分页/图片规则），不下载、不执行 JS。
//  章节级诊断（规则解析失败 vs 图片列表为空）归 ComicImageListError，下载失败归 PR-3 管线。
//

import Foundation

/// 漫画书源解析支持度评估。
struct MangaSourceAssessment: Hashable, Sendable, Codable {
    enum ParseSupport: String, Sendable, Codable {
        /// 漫画类型且有正文规则：可提取图片清单（PR-1 验收对象）。
        case supported
        /// 漫画类型但缺少正文规则：无法定位章节图片。
        case missingContentRule
    }

    let kind: BookSourceKind
    let hasContentRule: Bool
    let hasPaginatedContent: Bool
    let hasImageDecode: Bool
    let hasImageStyle: Bool
    let parseSupport: ParseSupport
}

enum MangaSourceCompatibility {
    /// 仅漫画类型返回评估；其他类型返回 nil（不适用，非失败）。
    /// 类型判定只用 `sourceKind`，禁止按书源名称猜测。
    static func assess(source: LegadoBookSource) -> MangaSourceAssessment? {
        guard source.sourceKind == .comic else { return nil }
        func nonEmpty(_ value: String?) -> Bool {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !value.isEmpty
        }
        let contentRule = source.ruleContent
        let hasContentRule = nonEmpty(contentRule?.content)
        return MangaSourceAssessment(
            kind: .comic,
            hasContentRule: hasContentRule,
            hasPaginatedContent: nonEmpty(contentRule?.nextContentUrl),
            hasImageDecode: nonEmpty(contentRule?.imageDecode),
            hasImageStyle: nonEmpty(contentRule?.imageStyle),
            parseSupport: hasContentRule ? .supported : .missingContentRule
        )
    }
}
