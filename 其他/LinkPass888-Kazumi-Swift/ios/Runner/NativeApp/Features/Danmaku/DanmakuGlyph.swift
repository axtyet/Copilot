import SwiftUI
import UIKit

/// B 款「屏幕框 · 三道弹幕条」弹幕图标：开 / 关 / 设置 / 检索四个变体共用同一套归一化几何。
///
/// 画布是正方形，所有坐标与线宽按 0...1 定义后乘 `size`；用 `UIGraphicsImageRenderer`（3x）
/// 画成纯矢量模板图（`.alwaysTemplate`），由外层 `foregroundStyle` / `tint` 上色，
/// SwiftUI、`UIMenu`、设置页、播放器栏通用，深浅色自动适配。
enum DanmakuGlyph: String, CaseIterable, Hashable {
    /// 弹幕开：实心填充外框，三条弹幕条用 `.clear` 镂空（和 SF Symbols 的 `.fill` 风格一致）。
    case on
    /// 弹幕关：空心描边外框 + 三条弹幕条（无斜杠）。
    case off
    /// 弹幕设置：描边外框 + 三条弹幕条 + 右下角 8 齿齿轮角标。
    case settings
    /// 弹幕检索：描边外框 + 三条弹幕条 + 右下角放大镜角标。
    case search

    /// 各处实际渲染的画布尺寸（pt）。
    ///
    /// 画布自带留白：可见外框只占 `x: 0.10...0.90, y: 0.17...0.83`（宽 0.80 × size、高 0.66 × size），
    /// 所以下面这几档是按相邻原生 SF Symbols 的可见墨迹倒推的，不是按画布外框凑数。
    enum Size {
        /// 播放器顶栏 / 底栏：23pt 画布 → 可见外框约 18.4 × 15.2pt，与相邻 18pt SF Symbols 的光学大小一致
        /// （与之前那枚 20 × 18pt 画布、18.5 × 15.5pt 外框的设置图标同量级）。
        static let toolbar: CGFloat = 23
        /// UIMenu 菜单项：24pt 画布，和菜单里其它 18pt SF Symbol 图标（UIImage 约 22~25pt）视觉一致。
        static let menu: CGFloat = 24
        /// 设置首页分类磁贴：25.5pt 画布（可见外框约 20.4 × 16.8pt），只比第一版 24pt 大一点点，
        /// 高度对齐设置页「播放设置」原生图标的 56px。
        static let settingsTile: CGFloat = 25.5
        /// 与 17pt 正文并排的行内图标。
        static let inline: CGFloat = 20
    }

    // MARK: - 几何（归一化 0...1）

    private enum Geometry {
        static let frameMinX: CGFloat = 0.10
        static let frameMaxX: CGFloat = 0.90
        static let frameMinY: CGFloat = 0.17
        static let frameMaxY: CGFloat = 0.83
        static let frameCornerRadius: CGFloat = 0.15
        static let lineWidth: CGFloat = 0.072

        static let barHeight: CGFloat = 0.070
        static let barCornerRadius: CGFloat = 0.035
        /// 三条错落弹幕条：(起点 x, 终点 x, 中心 y)。
        static let bars: [(startX: CGFloat, endX: CGFloat, centerY: CGFloat)] = [
            (0.21, 0.56, 0.34),
            (0.42, 0.79, 0.50),
            (0.21, 0.66, 0.66),
        ]

        static let gearCenter = CGPoint(x: 0.76, y: 0.74)
        static let gearClearRadius: CGFloat = 0.24
        static let gearOuterRadius: CGFloat = 0.185
        static let gearInnerRadius: CGFloat = 0.134
        static let gearTeeth = 8
        static let gearHoleRadius: CGFloat = 0.058

        static let searchCenter = CGPoint(x: 0.73, y: 0.70)
        static let searchLensRadius: CGFloat = 0.125
        static let searchLensLineWidth: CGFloat = 0.060
        static let searchHandleWidth: CGFloat = 0.070
        static let searchClearMargin: CGFloat = 0.075
        static let searchHandleEnd = CGPoint(x: 0.935, y: 0.905)
        /// 手柄朝右下 45°。
        static let searchDirection = CGPoint(x: 0.70710678, y: 0.70710678)
    }

    // MARK: - 缓存与入口

    @MainActor private static var cache: [String: UIImage] = [:]

    /// 按 `kind` + `size` 缓存的模板图（`.alwaysTemplate`）。
    @MainActor
    static func image(_ kind: DanmakuGlyph, size: CGFloat) -> UIImage {
        let key = "\(kind.rawValue)@\(Int((size * 100).rounded()))"
        if let cached = cache[key] { return cached }
        let rendered = render(kind, size: size)
        cache[key] = rendered
        return rendered
    }

    @MainActor
    private static func render(_ kind: DanmakuGlyph, size: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: size, height: size),
            format: format
        )
        let image = renderer.image { context in
            draw(kind, in: context.cgContext, scale: size)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    // MARK: - 绘制

    private static func draw(_ kind: DanmakuGlyph, in cg: CGContext, scale s: CGFloat) {
        typealias G = Geometry

        // 模板图只取 alpha，颜色本身不重要，但统一设成不透明黑，避免依赖上下文默认值。
        cg.setFillColor(UIColor.black.cgColor)
        cg.setStrokeColor(UIColor.black.cgColor)

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * s, y: y * s)
        }

        func rect(_ minX: CGFloat, _ minY: CGFloat, _ maxX: CGFloat, _ maxY: CGFloat) -> CGRect {
            CGRect(x: minX * s, y: minY * s, width: (maxX - minX) * s, height: (maxY - minY) * s)
        }

        func circlePath(center: CGPoint, radius: CGFloat) -> UIBezierPath {
            UIBezierPath(
                ovalIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
            )
        }

        func fill(_ path: UIBezierPath, blend: CGBlendMode = .normal, evenOdd: Bool = false) {
            cg.saveGState()
            cg.setBlendMode(blend)
            cg.addPath(path.cgPath)
            if evenOdd {
                cg.fillPath(using: .evenOdd)
            } else {
                cg.fillPath()
            }
            cg.restoreGState()
        }

        func stroke(
            _ path: UIBezierPath,
            lineWidth: CGFloat,
            lineCap: CGLineCap = .round,
            blend: CGBlendMode = .normal
        ) {
            cg.saveGState()
            cg.setBlendMode(blend)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(lineCap)
            cg.setLineJoin(.round)
            cg.addPath(path.cgPath)
            cg.strokePath()
            cg.restoreGState()
        }

        // 外框：实心填充与描边共用同一条外轮廓，保证 on / off 切换时外沿完全重合、不跳动。
        let outerRect = rect(G.frameMinX, G.frameMinY, G.frameMaxX, G.frameMaxY)
        let outerRadius = G.frameCornerRadius * s
        let lineWidth = G.lineWidth * s
        let outerPath = UIBezierPath(roundedRect: outerRect, cornerRadius: outerRadius)
        let ringPath: UIBezierPath = {
            let ring = UIBezierPath()
            ring.append(outerPath)
            ring.append(
                UIBezierPath(
                    roundedRect: outerRect.insetBy(dx: lineWidth, dy: lineWidth),
                    cornerRadius: max(0, outerRadius - lineWidth)
                )
            )
            return ring
        }()

        func barPath(_ bar: (startX: CGFloat, endX: CGFloat, centerY: CGFloat)) -> UIBezierPath {
            let barRect = rect(
                bar.startX,
                bar.centerY - G.barHeight / 2,
                bar.endX,
                bar.centerY + G.barHeight / 2
            )
            return UIBezierPath(roundedRect: barRect, cornerRadius: G.barCornerRadius * s)
        }

        switch kind {
        case .on:
            fill(outerPath)
            for bar in G.bars {
                fill(barPath(bar), blend: .clear)
            }

        case .off:
            fill(ringPath, evenOdd: true)
            for bar in G.bars {
                fill(barPath(bar))
            }

        case .settings:
            fill(ringPath, evenOdd: true)
            for bar in G.bars {
                fill(barPath(bar))
            }
            let center = point(G.gearCenter.x, G.gearCenter.y)
            // 先擦出齿轮周围的圆形镂空区，再画齿轮，最后镂空中心圆孔。
            fill(circlePath(center: center, radius: G.gearClearRadius * s), blend: .clear)
            fill(
                gearPath(
                    center: center,
                    outerRadius: G.gearOuterRadius * s,
                    innerRadius: G.gearInnerRadius * s,
                    teeth: G.gearTeeth
                )
            )
            fill(circlePath(center: center, radius: G.gearHoleRadius * s), blend: .clear)

        case .search:
            fill(ringPath, evenOdd: true)
            for bar in G.bars {
                fill(barPath(bar))
            }
            let center = point(G.searchCenter.x, G.searchCenter.y)
            let lensRadius = G.searchLensRadius * s
            let clearMargin = G.searchClearMargin * s
            let handleEnd = point(G.searchHandleEnd.x, G.searchHandleEnd.y)
            let direction = G.searchDirection
            let handleWidth = G.searchHandleWidth * s

            // 先擦出镜片外扩 0.075 的圆区和斜柄通道。
            fill(circlePath(center: center, radius: lensRadius + clearMargin), blend: .clear)
            let channel = UIBezierPath()
            channel.move(to: center)
            channel.addLine(to: handleEnd)
            stroke(channel, lineWidth: handleWidth + clearMargin * 2, blend: .clear)

            // 圆镜片线框 + 朝右下延伸的圆头手柄（从镜片环上起笔，与线框连成一体）。
            stroke(circlePath(center: center, radius: lensRadius), lineWidth: G.searchLensLineWidth * s)
            let handle = UIBezierPath()
            handle.move(
                to: CGPoint(
                    x: center.x + direction.x * lensRadius,
                    y: center.y + direction.y * lensRadius
                )
            )
            handle.addLine(to: handleEnd)
            stroke(handle, lineWidth: handleWidth)
        }
    }

    /// 8 齿齿轮：齿顶 / 齿谷各占约一半角度，从 12 点方向均匀排布。
    private static func gearPath(
        center: CGPoint,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        teeth: Int
    ) -> UIBezierPath {
        let path = UIBezierPath()
        let period = 2 * CGFloat.pi / CGFloat(teeth)
        let toothHalfAngle = period * 0.21
        var angle = -CGFloat.pi / 2 - toothHalfAngle
        for _ in 0..<teeth {
            let toothStart = angle
            let toothEnd = toothStart + toothHalfAngle * 2
            let nextToothStart = toothStart + period
            path.addArc(
                withCenter: center,
                radius: outerRadius,
                startAngle: toothStart,
                endAngle: toothEnd,
                clockwise: true
            )
            path.addLine(
                to: CGPoint(
                    x: center.x + innerRadius * cos(toothEnd),
                    y: center.y + innerRadius * sin(toothEnd)
                )
            )
            path.addArc(
                withCenter: center,
                radius: innerRadius,
                startAngle: toothEnd,
                endAngle: nextToothStart,
                clockwise: true
            )
            path.addLine(
                to: CGPoint(
                    x: center.x + outerRadius * cos(nextToothStart),
                    y: center.y + outerRadius * sin(nextToothStart)
                )
            )
            angle = nextToothStart
        }
        path.close()
        return path
    }
}

extension Image {
    /// 统一的弹幕图标模板图：自动跟随外层 `foregroundStyle` / `tint`。
    @MainActor
    static func danmaku(_ kind: DanmakuGlyph, size: CGFloat) -> Image {
        Image(uiImage: DanmakuGlyph.image(kind, size: size))
            .renderingMode(.template)
    }
}
