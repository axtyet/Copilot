//
//  XBSKernel.swift
//  mtsk
//
//  香色（.xbs）书源内核的入口：总开关、按动作的开启范围，以及新内核对上层的接口。
//
//  设计（docs/XBS_KERNEL_PLAN_2026-10-26.md）：底层设施与 Legado 共享，规则解释器各自独立，
//  产出同一套领域模型。香色源以前由 `LegadoExecutionSourceFactory` 合成 Legado 源去跑，
//  1-based 下标、`@path` 或回退、`@js` 第 3 参数、`#` 翻页哨兵等语义都保不住；
//  新内核按 StandarReader 2.56.1 的语义原生执行，不做规则翻译。
//
//  只新增、不改冻结文件：经 `XBSSourceActionRunner` 装饰器在依赖容器里接入。
//

import Foundation

/// 新内核能接管的动作。名字取香色的 Action ID（白皮书 §4.1）；
/// 只列 App 已有界面的 5 个，书单、书评、联想词以后再加。
enum XBSKernelAction: String, CaseIterable, Sendable {
    case searchBook
    case bookWorld
    case bookDetail
    case chapterList
    case chapterContent
}

/// 新内核的开启范围：总开关打开，且该动作已实现并通过验收，才改走新内核；其余照旧走现有链路。
/// 逐个动作开启，保证每一步合入都不影响现有书源。
struct XBSKernelRollout: Sendable, Equatable {
    let isEnabled: Bool
    let actions: Set<XBSKernelAction>

    func routes(_ action: XBSKernelAction) -> Bool {
        isEnabled && actions.contains(action)
    }

    static let disabled = XBSKernelRollout(isEnabled: false, actions: [])

    /// 已实现并通过验收的动作。
    static let supported = Set(XBSKernelAction.allCases)

    /// 当前发布的范围：X7 起打开。原生香色书源的五个动作都走新内核；段评、批量正文香色没有，照旧交给底层。
    /// 新旧对照见 docs/XBS_KERNEL_COMPARISON_2026-10-27.md。出问题时把 `isEnabled` 改回 false 即整体退回现有链路，
    /// 或从 `actions` 里去掉单个动作。
    static let current = XBSKernelRollout(isEnabled: true, actions: supported)
}

/// 新内核对上层的接口：吃香色原始书源，产出与 `SourceActionRunning` 相同的领域模型，
/// 书架、阅读器、换源、搜索因此不需要知道书源是哪种格式。
/// `normalized` 只用来填运行报告（alias、书源名），规则一律读 `source`。
protocol XBSKernelExecuting: Sendable {
    func search(
        source: XBSSource,
        normalized: NormalizedBookSource,
        keyword: String,
        page: Int,
        usesKeywordPrefilter: Bool
    ) async throws -> ([SearchBookItem], SourceRunReport)

    /// `filterValue`：`moreKeys.requestFilters` 里选中项的值，填进 `%@filter`（白皮书 §4.2）；
    /// `filters`：多组筛选时各组的选择，脚本里是 `params.filters`（1084 源里 1800 处）。
    func bookWorld(
        source: XBSSource,
        normalized: NormalizedBookSource,
        category: String,
        filterValue: String?,
        filters: [String: String],
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport)

    func bookDetail(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport)

    func chapterList(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> ([ChapterItem], SourceRunReport)

    func chapterContent(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        chapterTitle: String?,
        maxPageCount: Int,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport)
}

extension XBSKernelExecuting {
    func search(
        source: XBSSource,
        normalized: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await search(
            source: source,
            normalized: normalized,
            keyword: keyword,
            page: page,
            usesKeywordPrefilter: true
        )
    }
}
