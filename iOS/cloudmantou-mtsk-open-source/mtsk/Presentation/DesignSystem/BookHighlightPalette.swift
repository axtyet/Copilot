//
//  BookHighlightPalette.swift
//  mtsk
//
//  划线 / 批注的五种颜色。原来在 ReaderSelectionMenuBar.swift（UIKit）和
//  ReaderAnnotationSheets.swift（SwiftUI）各写了一份相同的 RGB，这里合成一份。
//  PR-T2：纯搬移，取值不变。
//

import SwiftUI
import UIKit

public extension BookHighlightColor {
    var strokeUIColor: UIColor {
        switch self {
        case .terracotta: return UIColor(red: 0.88, green: 0.41, blue: 0.22, alpha: 1.0)
        case .amber: return UIColor(red: 0.85, green: 0.59, blue: 0.08, alpha: 1.0)
        case .sage: return UIColor(red: 0.24, green: 0.57, blue: 0.42, alpha: 1.0)
        case .cerulean: return UIColor(red: 0.23, green: 0.49, blue: 0.84, alpha: 1.0)
        case .plum: return UIColor(red: 0.57, green: 0.36, blue: 0.72, alpha: 1.0)
        }
    }

    var highlightFillUIColor: UIColor {
        strokeUIColor.withAlphaComponent(0.24)
    }
}

extension BookHighlightColor {
    var swiftUIColor: Color { Color(uiColor: strokeUIColor) }
}
