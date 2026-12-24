//
//  BookSourceKind.swift
//  mtsk
//
//  PR-1 漫画基线：统一书源类型模型。
//  对齐 Android `BookSourceType`（0 文本 / 1 音频 / 2 图片 / 3 下载站 / 4 视频）。
//  导入、持久化、筛选、搜索与阅读器选择必须使用同一套映射，禁止按名称猜漫画。
//

import Foundation

/// 书源内容类型（rawValue 与 Android `BookSourceType` 完全一致）。
enum BookSourceKind: Int, CaseIterable, Hashable, Sendable, Codable {
    case text = 0
    case audio = 1
    case comic = 2
    case file = 3
    case video = 4

    /// 规范字符串（持久化/兼容报告/JS 作用域共用）。
    var stringValue: String {
        switch self {
        case .text: return "text"
        case .audio: return "audio"
        case .comic: return "comic"
        case .file: return "file"
        case .video: return "video"
        }
    }

    var displayName: String {
        switch self {
        case .text: return String(localized: "文本")
        case .audio: return String(localized: "音频")
        case .comic: return String(localized: "漫画")
        case .file: return String(localized: "下载")
        case .video: return String(localized: "视频")
        }
    }

    init(intValue: Int?) {
        self = BookSourceKind(rawValue: intValue ?? 0) ?? .text
    }

    /// 字符串输入兼容：Android 侧偶见 "image" 指代漫画类型，详情/发现链路还有
    /// "manga"/"picture" 写法，一并归一到 comic；**Android 的数字类型串**
    /// （"0"/"1"/"2"/"3"/"4"，见 `BookSourceType`）同样归一，否则未归一化的调用方
    /// 传 "2" 会被当成文字源。未知字符串回退 .text（与旧导入行为一致，不静默丢弃书源）。
    init(stringValue: String?) {
        switch stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "audio", "1":
            self = .audio
        case "comic", "image", "manga", "picture", "2":
            self = .comic
        case "file", "3":
            self = .file
        case "video", "4":
            self = .video
        case "text", "0":
            self = .text
        default:
            self = .text
        }
    }

    /// 阅读器分流判定：详情层的 "image" 与书架层的 "comic" 在此统一，
    /// 禁止按书源名称猜测，也禁止在各调用方重复写字符串比对。
    static func isComic(_ rawValue: String?) -> Bool {
        BookSourceKind(stringValue: rawValue) == .comic
    }
}
