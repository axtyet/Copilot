import UIKit

enum MTSKWaterRippleTransition {
    struct Ring {
        let bounds: CGRect
        let opacity: Float
    }

    static func rings(in size: CGSize, progress: CGFloat, forwards: Bool) -> [Ring] {
        guard size.width > 1, size.height > 1, progress > 0, progress < 1 else { return [] }
        let center = CGPoint(x: forwards ? size.width : 0, y: size.height * 0.55)
        let distance = hypot(size.width, size.height * 0.55)
        let fade = min(progress * 5, 1) * min((1 - progress) * 5, 1)
        return (0..<3).compactMap { index in
            let radius = distance * (progress * 1.15 - CGFloat(index) * 0.065)
            guard radius > 0 else { return nil }
            return Ring(bounds: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2),
                        opacity: Float(fade * (0.21 - CGFloat(index) * 0.052)))
        }
    }
}

@MainActor
final class MTSKWaterRippleLayer {
    private let overlay = CALayer()
    private let rings = (0..<3).map { _ in CAShapeLayer() }

    init() {
        overlay.masksToBounds = true
        overlay.isHidden = true
        for ring in rings {
            ring.fillColor = nil
            ring.lineWidth = 2
            overlay.addSublayer(ring)
        }
    }

    func update(in viewport: UIView, progress: CGFloat, forwards: Bool, color: UIColor) {
        let geometry = MTSKWaterRippleTransition.rings(in: viewport.bounds.size, progress: progress, forwards: forwards)
        guard !geometry.isEmpty else { reset(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if overlay.superlayer !== viewport.layer { viewport.layer.addSublayer(overlay) }
        overlay.frame = viewport.bounds
        overlay.isHidden = false
        for (index, ring) in rings.enumerated() {
            if geometry.indices.contains(index) {
                let value = geometry[index]
                ring.path = UIBezierPath(ovalIn: value.bounds).cgPath
                ring.strokeColor = color.cgColor
                ring.opacity = value.opacity
            } else {
                ring.opacity = 0
            }
        }
        CATransaction.commit()
    }

    func reset() {
        guard !overlay.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.isHidden = true
        CATransaction.commit()
    }
}
