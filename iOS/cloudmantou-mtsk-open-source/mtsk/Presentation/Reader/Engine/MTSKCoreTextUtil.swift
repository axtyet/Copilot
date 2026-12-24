//
//  MTSKCoreTextUtil.swift
//  mtsk
//
//  Ported from 香色闺阁 (LCCoreTextUtil) CoreText utility algorithms.
//

import CoreGraphics
import CoreText
import Foundation
import UIKit

/// 实际绘制用的行与行原点。页底对齐会移动原点，续段末行两端对齐会替换行对象，
/// 命中与高亮必须和绘制读同一份，否则选区会错位。
public struct MTSKLaidOutLines {
    public let lines: [CTLine]
    public let origins: [CGPoint]
    var offsets = MTSKHyphenationOffsets()
}

public final class MTSKCoreTextUtil {
    public static let shared = MTSKCoreTextUtil()

    private init() {}

    /// 获取 CoreText 文本行中触碰点命中的字符索引（兼容行距间隙：允许向最近文本行吸附 14pt）。
    public func characterIndex(at point: CGPoint, in frame: CTFrame, viewHeight: CGFloat, layout: MTSKLaidOutLines? = nil) -> CFIndex? {
        let (lines, origins) = resolved(layout, frame: frame)
        let count = lines.count
        guard count > 0 else { return nil }

        // CoreText 坐标原点在左下角，UIKit 在左上角，进行 Y 轴反转
        let ctPoint = CGPoint(x: point.x, y: viewHeight - point.y)

        var bestCandidate: (index: CFIndex, distanceY: CGFloat)?
        for i in 0..<count {
            let line = lines[i]
            let origin = origins[i]

            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

            let lineTop = origin.y + ascent + leading
            let lineBottom = origin.y - descent
            let relativeX = ctPoint.x - origin.x
            guard relativeX >= -16 && relativeX <= width + 24 else { continue }

            let clampedX = min(max(relativeX, 0), width)
            if ctPoint.y <= lineTop && ctPoint.y >= lineBottom {
                let relativePoint = CGPoint(x: clampedX, y: ctPoint.y - origin.y)
                let index = CTLineGetStringIndexForPosition(line, relativePoint)
                return layout?.offsets.sourceOffset(forLayout: index) ?? index
            }

            let gapDistance: CGFloat
            if ctPoint.y > lineTop {
                gapDistance = ctPoint.y - lineTop
            } else {
                gapDistance = lineBottom - ctPoint.y
            }
            if gapDistance <= 14, bestCandidate == nil || gapDistance < bestCandidate!.distanceY {
                let relativePoint = CGPoint(x: clampedX, y: 0)
                bestCandidate = (CTLineGetStringIndexForPosition(line, relativePoint), gapDistance)
            }
        }
        return bestCandidate.map { layout?.offsets.sourceOffset(forLayout: $0.index) ?? $0.index }
    }

    /// 拖动选区光标时使用的吸附命中：始终解析到最近文本行与字符索引，跨行距间隙/左右边距不丢帧。
    public func nearestCharacterIndex(at point: CGPoint, in frame: CTFrame, viewHeight: CGFloat, layout: MTSKLaidOutLines? = nil) -> CFIndex? {
        let (lines, origins) = resolved(layout, frame: frame)
        let count = lines.count
        guard count > 0 else { return nil }

        let ctPoint = CGPoint(x: point.x, y: viewHeight - point.y)
        var bestLineIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for i in 0..<count {
            let line = lines[i]
            let origin = origins[i]
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let lineTop = origin.y + ascent + leading
            let lineBottom = origin.y - descent
            if ctPoint.y <= lineTop && ctPoint.y >= lineBottom {
                bestLineIndex = i
                bestDistance = 0
                break
            }
            let distance = ctPoint.y > lineTop ? (ctPoint.y - lineTop) : (lineBottom - ctPoint.y)
            if distance < bestDistance {
                bestDistance = distance
                bestLineIndex = i
            }
        }

        let line = lines[bestLineIndex]
        let origin = origins[bestLineIndex]
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let clampedX = min(max(ctPoint.x - origin.x, 0), width)
        let idx = CTLineGetStringIndexForPosition(line, CGPoint(x: clampedX, y: 0))
        let lineRange = CTLineGetStringRange(line)
        let maxLineIndex = lineRange.location + lineRange.length
        let index = min(max(idx, lineRange.location), max(lineRange.location, maxLineIndex))
        return layout?.offsets.sourceOffset(forLayout: index) ?? index
    }

    /// 合并选区矩形的整体包围盒（供浮窗选单定位使用）。
    public func boundingRect(for rects: [CGRect]) -> CGRect? {
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    /// 根据字符 Range 计算在 View 坐标系下的所有矩形包围盒（用于选区高亮底色和 TTS 朗读高亮）
    public func rects(for range: NSRange, in frame: CTFrame, viewHeight: CGFloat, layout: MTSKLaidOutLines? = nil) -> [CGRect] {
        guard range.length > 0 else { return [] }

        let (lines, origins) = resolved(layout, frame: frame)
        let count = lines.count
        guard count > 0 else { return [] }

        var rects: [CGRect] = []
        let start = layout?.offsets.layoutOffset(forSource: range.location) ?? range.location
        let end = layout?.offsets.layoutOffset(forSource: NSMaxRange(range)) ?? NSMaxRange(range)

        for i in 0..<count {
            let line = lines[i]
            let origin = origins[i]
            let lineRange = CTLineGetStringRange(line)

            // 计算重叠 Range
            let intersectionStart = max(lineRange.location, start)
            let intersectionEnd = min(lineRange.location + lineRange.length, end)

            if intersectionEnd > intersectionStart {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

                let startOffset = CTLineGetOffsetForStringIndex(line, intersectionStart, nil)
                let endOffset = CTLineGetOffsetForStringIndex(line, intersectionEnd, nil)

                let rectWidth = abs(endOffset - startOffset)
                let rectHeight = ascent + descent + leading

                // 将 CoreText 坐标转回 UIKit 坐标
                let rectX = origin.x + min(startOffset, endOffset)
                let rectY = viewHeight - (origin.y + ascent + leading)

                rects.append(CGRect(x: rectX, y: rectY, width: rectWidth, height: rectHeight))
            }
        }
        return rects
    }

    /// 调用方给出的实际绘制布局优先；不完整时退回 frame 自身的行与原点。
    private func resolved(_ layout: MTSKLaidOutLines?, frame: CTFrame) -> ([CTLine], [CGPoint]) {
        if let layout, layout.lines.count == layout.origins.count { return (layout.lines, layout.origins) }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), &origins)
        return (lines, origins)
    }

    /// 长按触碰点，快速选中触碰段落或词句范围
    public func paragraphRange(at point: CGPoint, in frame: CTFrame, viewHeight: CGFloat, text: String, layout: MTSKLaidOutLines? = nil) -> NSRange? {
        paragraphSelection(at: point, in: frame, viewHeight: viewHeight, text: text, layout: layout)?.range
    }

    func paragraphSelection(at point: CGPoint, in frame: CTFrame, viewHeight: CGFloat, text: String,
                            layout: MTSKLaidOutLines?) -> (range: NSRange, anchor: Int)? {
        guard let charIndex = characterIndex(at: point, in: frame, viewHeight: viewHeight, layout: layout) else { return nil }
        let nsText = text as NSString
        guard charIndex >= 0 && charIndex < nsText.length else { return nil }

        return (nsText.paragraphRange(for: NSRange(location: charIndex, length: 0)), charIndex)
    }
}
