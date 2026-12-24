import CoreImage
import UIKit

enum ReaderDialogueHighlightRenderer {
    static func apply(to text: NSMutableAttributedString, settings: ReaderDialogueHighlightSettings) {
        guard settings.enabled else { return }
        let string = text.string
        let spans = ReaderDialogueHighlighter.spans(in: string, includesQuotationMarks: settings.includesQuotationMarks)
        guard !spans.isEmpty else { return }
        let source = string as NSString
        let stops = settings.colors.map(ReaderAppearanceColor.uiColor)
        let palette = settings.mode == .gradient ? gradientRamp(between: stops) : stops

        func paint(_ range: NSRange, _ color: UIColor) {
            // Synthetic font strokes follow the text color at the current weight.
            text.addAttributes([.foregroundColor: color, .strokeColor: color], range: range)
        }

        text.beginEditing()
        defer { text.endEditing() }
        switch settings.mode {
        case .solid:
            // 单色方案按最外层对话统一上色，嵌套引号的内容和引号沿用外层颜色。
            let color = stops[0]
            for span in spans { paint(span.range, color) }
        case .alternating:
            // 逐句换色按最外层对话序号交替，嵌套引号向下一层取下一颜色，外层文字随后恢复外层颜色。
            for span in spans {
                paint(span.range, stops[(span.rootIndex + span.depth) % stops.count])
            }
        case .mixed, .gradient:
            var grouped: [Int: [NSRange]] = [:]
            var depths: [Int: Int] = [:]
            var order: [Int] = []
            for span in spans {
                if grouped[span.pairIndex] == nil {
                    order.append(span.pairIndex)
                    depths[span.pairIndex] = span.depth
                }
                grouped[span.pairIndex, default: []].append(span.range)
            }
            var gradientRampsByShift: [Int: [UIColor]] = settings.mode == .gradient ? [0: palette] : [:]
            for pairIndex in order {
                let depth = depths[pairIndex] ?? 0
                let characters = visibleCharacters(in: grouped[pairIndex] ?? [], source: source)
                guard let last = characters.indices.last else { continue }
                let denominator = max(last, 1)
                let colors: [UIColor]
                if settings.mode == .gradient {
                    let shift = stops.isEmpty ? 0 : depth % stops.count
                    if let cached = gradientRampsByShift[shift] {
                        colors = cached
                    } else {
                        let ramp = gradientRamp(between: rotated(stops, by: shift))
                        gradientRampsByShift[shift] = ramp
                        colors = ramp
                    }
                } else {
                    colors = palette
                }
                for (position, range) in characters.enumerated() {
                    let colorIndex = settings.mode == .mixed
                        ? (position + depth) % colors.count
                        : Int((Double(position) * Double(colors.count - 1) / Double(denominator)).rounded())
                    paint(range, colors[colorIndex])
                }
            }
        }
    }

    /// 嵌套对话从下一色开始渐变，使内层与外层保持可区分的颜色走向。
    private static func rotated(_ colors: [UIColor], by offset: Int) -> [UIColor] {
        guard !colors.isEmpty else { return colors }
        let shift = offset % colors.count
        guard shift != 0 else { return colors }
        return Array(colors[shift...]) + Array(colors[..<shift])
    }

    private static func visibleCharacters(in spans: [NSRange], source: NSString) -> [NSRange] {
        var characters: [NSRange] = []
        for span in spans {
            source.enumerateSubstrings(in: span, options: [.byComposedCharacterSequences, .substringNotRequired]) { _, range, _, _ in
                guard NSIntersectionRange(range, span) == range else { return }
                if let scalar = Unicode.Scalar(source.character(at: range.location)),
                   CharacterSet.whitespacesAndNewlines.contains(scalar) { return }
                characters.append(range)
            }
        }
        return characters
    }

    /// Reuse the same sRGB samples throughout the chapter, including across page boundaries.
    private static func gradientRamp(between colors: [UIColor]) -> [UIColor] {
        var ramp = [colors[0]]
        let steps = 64
        for (first, last) in zip(colors, colors.dropFirst()) {
            let a = CIColor(color: first)
            let b = CIColor(color: last)
            for step in 1..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                ramp.append(UIColor(red: a.red + (b.red - a.red) * t,
                                    green: a.green + (b.green - a.green) * t,
                                    blue: a.blue + (b.blue - a.blue) * t, alpha: 1))
            }
            ramp.append(last)
        }
        return ramp
    }
}
