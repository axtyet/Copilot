//
//  MTSKCursorView.swift
//  mtsk
//
//  Ported from 香色闺阁 (LCCursorView).
//  Water-drop style selection cursor handle.
//

import CoreGraphics
import UIKit

public final class MTSKCursorView: UIView {
    public var isLeft: Bool = true {
        didSet { setNeedsDisplay() }
    }

    public var tint: UIColor = BookHighlightColor.terracotta.strokeUIColor {
        didSet { setNeedsDisplay() }
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -20, dy: -20).contains(point)
    }

    public static let handleRadius: CGFloat = 5.0
    public static let handleDiameter: CGFloat = 10.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        backgroundColor = .clear
        isOpaque = false
    }

    public override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        ctx.setFillColor(tint.cgColor)
        ctx.setStrokeColor(tint.cgColor)
        ctx.setLineWidth(2.0)

        // 绘制竖直光标线
        let lineX = isLeft ? bounds.width - 1 : 1
        ctx.move(to: CGPoint(x: lineX, y: 0))
        ctx.addLine(to: CGPoint(x: lineX, y: bounds.height))
        ctx.strokePath()

        // 绘制水滴手柄圆点
        let dotCenter: CGPoint
        if isLeft {
            // 左手柄位于顶部
            dotCenter = CGPoint(x: lineX, y: -Self.handleRadius)
        } else {
            // 右手柄位于底部
            dotCenter = CGPoint(x: lineX, y: bounds.height + Self.handleRadius)
        }

        let dotRect = CGRect(
            x: dotCenter.x - Self.handleRadius,
            y: dotCenter.y - Self.handleRadius,
            width: Self.handleDiameter,
            height: Self.handleDiameter
        )
        ctx.fillEllipse(in: dotRect)
    }
}
