//
//  SpeechRolePalette.swift
//  mtsk
//
//  多人朗读的角色色：听书设置页「演员表」的头像底色。旁白不用这组颜色（用正文墨色）。
//  按角色在本书角色表里的位置取色，同一个角色在各处颜色一致；不在表里的（AI 识别草稿里的新角色）按 id 取。
//  明暗各一套：浅色偏沉、深色提亮，头像上的白字两种底色都看得清。
//

import SwiftUI
import UIKit

enum SpeechRolePalette {
    private static let pairs: [(light: UIColor, dark: UIColor)] = [
        (UIColor(red: 0.761, green: 0.255, blue: 0.176, alpha: 1), UIColor(red: 0.910, green: 0.439, blue: 0.361, alpha: 1)), // 朱
        (UIColor(red: 0.184, green: 0.435, blue: 0.561, alpha: 1), UIColor(red: 0.373, green: 0.659, blue: 0.800, alpha: 1)), // 青
        (UIColor(red: 0.541, green: 0.416, blue: 0.180, alpha: 1), UIColor(red: 0.788, green: 0.631, blue: 0.353, alpha: 1)), // 赭
        (UIColor(red: 0.306, green: 0.478, blue: 0.290, alpha: 1), UIColor(red: 0.498, green: 0.698, blue: 0.478, alpha: 1)), // 绿
        (UIColor(red: 0.541, green: 0.310, blue: 0.490, alpha: 1), UIColor(red: 0.753, green: 0.514, blue: 0.706, alpha: 1)), // 紫
        (UIColor(red: 0.247, green: 0.353, blue: 0.604, alpha: 1), UIColor(red: 0.494, green: 0.592, blue: 0.839, alpha: 1)), // 靛
    ]

    static let colors: [Color] = pairs.map { pair in
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? pair.dark : pair.light })
    }

    static var count: Int { colors.count }

    /// 角色表里第 index 个角色的颜色（循环使用）。
    static func color(at index: Int) -> Color {
        colors[((index % colors.count) + colors.count) % colors.count]
    }

    /// 不在角色表里时按 id 取：同一个 id 每次启动都是同一种颜色（不用会随机化的 hashValue）。
    static func index(for id: UUID) -> Int {
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        return bytes.reduce(0) { ($0 &* 31 &+ Int($1)) & 0x7fff_ffff } % colors.count
    }

    static func color(for id: UUID) -> Color {
        colors[index(for: id)]
    }

    /// 头像上的名字首字：底色都是中等明度的彩色，白字在明暗两种外观下都可读。
    static let avatarText = Color.white
}
