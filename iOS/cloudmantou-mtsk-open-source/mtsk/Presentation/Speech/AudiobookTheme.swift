//
//  AudiobookTheme.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/19.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 听书播放器语义化主题：统一管理浅色/深色色彩，避免硬编码色与到处判断 colorScheme。
enum AudiobookTheme {
    /// 页面底色：深色沉浸 #0D0D0F，浅色跟随系统背景
    static let background = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(red: 0.051, green: 0.051, blue: 0.059, alpha: 1.0)
        } else {
            return UIColor.systemBackground
        }
    })

    /// 卡片/次级容器背景色
    static let surface = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.08)
        } else {
            return UIColor.secondarySystemBackground
        }
    })

    /// 主要文本（当前高亮句、主标题、强调文字）
    static let primaryText = Color.primary

    /// 次要文本（上下文临近句、作者、次级信息）
    static let secondaryText = Color.secondary

    /// 远景正文或更次要标签（远句、空闲提示、弱化说明）
    static let tertiaryText = Color(uiColor: .tertiaryLabel)

    /// 分割线
    static let divider = Color(uiColor: .separator)

    /// 进度条背景底轨
    static let progressTrack = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.12)
        } else {
            return UIColor.separator.withAlphaComponent(0.35)
        }
    })

    /// 控制按钮轻质底色 / 胶囊背景
    static let controlPillBackground = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.12)
        } else {
            return UIColor.secondarySystemBackground
        }
    })

    /// 控制按钮前景色（-15s / +15s / 顶部操作等）
    static let controlForeground = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.90)
        } else {
            return UIColor.label
        }
    })

    /// 次要操作文字色（速度、音色、目录等次要按钮）
    static let secondaryControlForeground = Color(uiColor: UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.75)
        } else {
            return UIColor.secondaryLabel
        }
    })

    /// 唯一强调主色：与主界面共用 `XiangseStyle.accent`，不再单独维护一套橙色。
    static var accent: Color { XiangseStyle.accent }

    /// 强调按钮内部前景色（与 `AppPrimaryButtonStyle` 一致，深橙红底上用白色）
    static let accentButtonForeground = Color.white
}
