//
//  ReaderDestinationKind.swift
//  mtsk
//
//  阅读目标分流：书架、书籍详情、深链三处必须给出同一个答案。
//  漫画源（bookSourceType=2）一旦落进文字阅读器，正文里的 <img src="…"> 会被
//  当作普通文本分页（formatKeepImg 已剥掉除 img 外的全部标签，正文只剩图片标签），
//  用户看到的就是一屏 HTML 原文。因此判定只能有一份，禁止调用方各写一份字符串比较。
//

import Foundation

/// 阅读目标类型与 `BookSourceKind` 对齐，并额外兼容视频源和旧数据里的音频别名。
enum ReaderDestinationKind: Equatable {
    case text
    case audio
    case comic
    case video

    /// `sourceType` 可为 nil（未带类型的分发结果）；未知值按文本兼容，
    /// 与 `BookSourceKind(stringValue:)` 的回退一致。
    init(sourceType: String?) {
        let raw = (sourceType ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalizedSourceType(raw) == "video" {
            self = .video
            return
        }
        // 归一化只走 BookSourceKind 一处：它同时认 "comic"/"image"/"manga"/"picture"
        // 与 Android 数字类型 "0"/"1"/"2"/"3"/"4"，调用方不必各自再写一份字符串比较。
        switch BookSourceKind(stringValue: raw) {
        case .comic:
            self = .comic
        case .audio:
            self = .audio
        case .video:
            self = .video
        case .text, .file:
            // 历史数据里 TTS 源另存在 "tts" 写法（原书架首页判定），仍归音频。
            self = raw == "tts" ? .audio : .text
        }
    }

    var isComic: Bool { self == .comic }

    var isAudio: Bool { self == .audio }

    var isVideo: Bool { self == .video }
}

extension BookshelfItemViewData {
    /// 缓存里的自动识别阅读类型（手动模式 > 已确认正文类型 > 目录脚本声明）；未识别到返回 nil。
    @MainActor
    func cachedReadingSourceType(using store: BookRuntimeKindStore? = nil) -> String? {
        (store ?? BookRuntimeKindStore.shared).sourceType(sourceID: sourceID, bookID: bookID, urls: readingModeLookupURLs)
    }
    /// 书架行解析后的阅读类型：自动识别优先，未识别时回退书源默认类型；书架打开、续读卡、历史、CarPlay 共用。
    @MainActor
    func resolvedReadingSourceType(using store: BookRuntimeKindStore? = nil) -> String? {
        (store ?? BookRuntimeKindStore.shared).resolvedSourceType(
            sourceID: sourceID, bookID: bookID, urls: readingModeLookupURLs, fallbackSourceType: sourceType
        )
    }
    @MainActor func resolvedReadingDestinationKind(using store: BookRuntimeKindStore? = nil) -> ReaderDestinationKind {
        ReaderDestinationKind(sourceType: resolvedReadingSourceType(using: store))
    }
}
