//
//  SourceFormat.swift
//  mtsk
//
//  书源的格式：香色（.xbs / 香色 JSON，原生香色内核执行）、阅读（Legado 规则）、JS（单文件 mainJs 书源）。
//  用于站点管理的标签与筛选、导入预览的分类计数、书源详情。只看书源自己声明的东西，不做推断。
//

import Foundation

enum SourceFormat: String, CaseIterable, Sendable {
    case xiangse
    case legado
    case js

    var title: String {
        switch self {
        case .xiangse: return "香色"
        case .legado: return "阅读"
        case .js: return "JS"
        }
    }

    /// 书源详情里说明由哪个内核执行。
    var engineDescription: String {
        switch self {
        case .xiangse: return "香色原生内核"
        case .legado: return "Legado 内核"
        case .js: return "JS 书源引擎"
        }
    }

    init(ruleEngine: String?, mainJs: String?) {
        if SourceRuntimeEngine.isNativeXiangse(ruleEngine) {
            self = .xiangse
        } else if let mainJs, !mainJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self = .js
        } else {
            self = .legado
        }
    }
}

extension StoredSource {
    var format: SourceFormat {
        SourceFormat(ruleEngine: normalized.ruleEngine, mainJs: source.legadoSource?.mainJs)
    }
}
