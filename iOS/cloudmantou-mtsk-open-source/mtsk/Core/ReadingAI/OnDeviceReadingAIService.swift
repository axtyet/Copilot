//
//  OnDeviceReadingAIService.swift
//  mtsk
//
//  端侧 AI 查词 + 防剧透 PR6：对 FoundationModels（iOS 26+ 端侧大模型）的薄封装。
//  全部调用严格隔离在 `#if canImport(FoundationModels)` + `@available(iOS 26, *)` 内，
//  主工程部署目标仍是 iOS 15：旧系统/旧设备下 `isAvailable` 直接返回 false，调用方据此
//  隐藏入口，不强行触发不可用的功能。
//
//  上下文的"绝不包含未读内容"约束由调用方通过 ReadingAIContextBuilder 保证——本文件
//  只管把已经截断好的文本喂给模型、把结果取出来，不做任何额外的内容裁剪或校验。
//

import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

enum OnDeviceReadingAIError: Error, Equatable {
    case unavailable
}

enum OnDeviceReadingAIService {
    /// 系统版本/设备不支持 Apple Intelligence、或模型暂不可用（下载中/被家长控制关闭等）时为 false。
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    /// 结合上文解释选中的词句：人名、俚语、梗、或单纯的生僻词义。
    /// `context` 必须是调用方已经用 `ReadingAIContextBuilder.boundedPrecedingContext` 截断过的文本
    /// （只到选区为止，不含选区之后的内容）。
    static func explainTerm(_ term: String, context: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else {
                throw OnDeviceReadingAIError.unavailable
            }
            let session = LanguageModelSession(
                instructions: "你是中文小说阅读助手。根据给出的上下文，简洁解释用户选中的词语或句子" +
                    "（人名、俚语、典故、生僻词义均可），2-3 句话，不要复述原文，不要输出与解释无关的内容。"
            )
            let prompt = "上下文：\n\(context)\n\n请解释其中的「\(term)」。"
            let response = try await session.respond(to: prompt)
            return response.content
        }
        #endif
        throw OnDeviceReadingAIError.unavailable
    }

    /// 防剧透前情回顾：`chapterExcerpts` 必须是调用方已经按
    /// `ReadingAIContextBuilder.recapChapterIndexRange` 限定过范围、且已用
    /// `boundedChapterExcerpt` 截断过的章节内容，本方法不做二次校验，原样拼给模型。
    static func recap(bookTitle: String, chapterExcerpts: [(title: String, text: String)]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else {
                throw OnDeviceReadingAIError.unavailable
            }
            guard !chapterExcerpts.isEmpty else { throw OnDeviceReadingAIError.unavailable }
            let session = LanguageModelSession(
                instructions: "你是中文小说阅读助手。根据提供的最近几章正文，为久未阅读、即将继续读下去的用户" +
                    "写一段「前情回顾」，概括人物、情节走向与当前处境，3-5 句话，不要编造原文未提到的内容。"
            )
            let joined = chapterExcerpts
                .map { "【\($0.title)】\n\($0.text)" }
                .joined(separator: "\n\n")
            let prompt = "书名：《\(bookTitle)》\n\n以下是最近几章正文：\n\(joined)\n\n请写前情回顾。"
            let response = try await session.respond(to: prompt)
            return response.content
        }
        #endif
        throw OnDeviceReadingAIError.unavailable
    }
}
