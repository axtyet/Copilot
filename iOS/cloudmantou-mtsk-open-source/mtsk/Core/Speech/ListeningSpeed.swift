//
//  ListeningSpeed.swift
//  mtsk
//
//  听书统一：语速只有一套档位。
//  以前四处各写一套：阅读器听书面板 0.5–2.0 连续滑杆（显示 1.3x）、朗读播放器 0.75–2.0 六档、
//  有声书播放器 0.5–2.0 七档、语音服务设置 0.05 一步的滑杆。现在都用这 7 档，显示统一为「1.25×」。
//

import Foundation

enum ListeningSpeed {
    static let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let normalIndex = 2

    /// 「1×」「1.25×」「0.5×」：去掉多余的 0。
    static func title(_ rate: Double) -> String {
        let text = String(format: "%.2f", rate)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        return text + "×"
    }

    /// 最接近的档位下标（旧版滑杆存下的 1.3 之类落到 1.25）。
    static func nearestIndex(to rate: Double) -> Int {
        guard rate.isFinite else { return normalIndex }
        var best = normalIndex
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, preset) in presets.enumerated() {
            let distance = abs(preset - rate)
            if distance < bestDistance - 0.0001 {
                best = index
                bestDistance = distance
            }
        }
        return best
    }

    static func nearestPreset(to rate: Double) -> Double {
        presets[nearestIndex(to: rate)]
    }

    /// 菜单打勾 / 高亮判断：与某档相差不到 0.05 视为同一档。
    static func matches(_ rate: Double, _ preset: Double) -> Bool {
        abs(rate - preset) < 0.05
    }

    /// 滑杆位置（0...1）↔ 档位：滑杆按 7 个停靠点走。
    static func sliderFraction(for rate: Double) -> Double {
        Double(nearestIndex(to: rate)) / Double(presets.count - 1)
    }

    static func rate(forSliderFraction fraction: Double) -> Double {
        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : sliderFraction(for: 1)
        return presets[Int((clamped * Double(presets.count - 1)).rounded())]
    }
}
