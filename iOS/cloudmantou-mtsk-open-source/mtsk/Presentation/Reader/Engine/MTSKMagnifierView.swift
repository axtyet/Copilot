//
//  MTSKMagnifierView.swift
//  mtsk
//
//  Ported from 香色闺阁 (LCMagnifierView).
//  1.5x text selection magnifier loupe.
//

import CoreGraphics
import UIKit

public final class MTSKMagnifierView: UIView {
    public static let magnifierSize = CGSize(width: 120, height: 120)

    public var pageBackgroundColor: UIColor = .systemBackground {
        didSet {
            guard oldValue != pageBackgroundColor else { return }
            setNeedsDisplay()
        }
    }

    public var touchPoint: CGPoint = .zero {
        didSet {
            updatePosition()
            setNeedsDisplay()
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: CGRect(origin: frame.origin, size: Self.magnifierSize))
        setupView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        backgroundColor = .clear
        isOpaque = false
        layer.cornerRadius = Self.magnifierSize.width / 2
        layer.masksToBounds = true
        layer.borderWidth = 2.5
        layer.borderColor = UIColor.white.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 8
    }

    private func updatePosition() {
        // 放大镜显示在触控点上方偏上位置（避开手指遮挡）
        center = CGPoint(x: touchPoint.x, y: touchPoint.y - Self.magnifierSize.height * 0.75)
    }

    public override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard !isHidden, touchPoint != .zero, window != nil, let ctx = UIGraphicsGetCurrentContext(), let superview else { return }

        ctx.saveGState()
        // 剪裁为圆形透镜
        let circlePath = UIBezierPath(ovalIn: bounds)
        circlePath.addClip()

        // 填充底色防止透光
        ctx.setFillColor(pageBackgroundColor.cgColor)
        ctx.fill(bounds)

        // 平移并放大 1.5x
        ctx.translateBy(x: bounds.width / 2, y: bounds.height / 2)
        ctx.scaleBy(x: 1.5, y: 1.5)
        ctx.translateBy(x: -touchPoint.x, y: -touchPoint.y)

        // 临时隐藏透明度以避免递归截屏
        let savedAlpha = alpha
        alpha = 0
        superview.layer.render(in: ctx)
        alpha = savedAlpha

        ctx.restoreGState()
    }
}
