import AppKit
import QuartzCore

/// 아이폰 느낌의 움직임 (빠르게 출발해서 부드럽게 멈춤, 살짝 튕기는 스프링)
enum Motion {
    /// 자리 바꾸기·쪽 넘기기 곡선
    static let ease = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    static let reorderDuration: TimeInterval = 0.32
    static let pageDuration: TimeInterval = 0.42

    /// layer 를 (위 레이어 좌표의) `from` 사각형에서 지금 자리로 스프링으로 펼친다. reverse 면 반대로 접는다.
    static func zoom(_ layer: CALayer, from rect: CGRect, reverse: Bool = false,
                     completion: (() -> Void)? = nil) {
        let t = transform(layer, mapping: layer.frame, to: rect)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let anim: CABasicAnimation
        if reverse {
            let a = CABasicAnimation(keyPath: "transform")
            a.duration = 0.26
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.6, 1.0)
            anim = a
            anim.fromValue = CATransform3DIdentity
            anim.toValue = t
            anim.fillMode = .forwards
            anim.isRemovedOnCompletion = false
        } else {
            let s = CASpringAnimation(keyPath: "transform")
            s.mass = 1
            s.stiffness = 320
            s.damping = 26
            s.initialVelocity = 0
            s.duration = s.settlingDuration
            anim = s
            anim.fromValue = t
            anim.toValue = CATransform3DIdentity
        }
        layer.add(anim, forKey: "zoom")
        CATransaction.commit()
    }

    /// 투명도 애니메이션 (모델 값도 바꾼다)
    static func fade(_ layer: CALayer, to value: Float, duration: TimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = layer.presentation()?.opacity ?? layer.opacity
        a.toValue = value
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.opacity = value
        layer.add(a, forKey: "fade")
    }

    /// 레이어(프레임 `src`)를 위 레이어 좌표의 `dst` 사각형 위에 그려지게 하는 transform
    static func transform(_ layer: CALayer, mapping src: CGRect, to dst: CGRect) -> CATransform3D {
        guard src.width > 0, src.height > 0 else { return CATransform3DIdentity }
        let a = layer.position  // 기준점(anchor) 의 위 레이어 좌표
        let sx = dst.width / src.width, sy = dst.height / src.height
        let tx = dst.minX - a.x - sx * (src.minX - a.x)
        let ty = dst.minY - a.y - sy * (src.minY - a.y)
        var t = CATransform3DMakeTranslation(tx, ty, 0)
        t = CATransform3DScale(t, sx, sy, 1)
        return t
    }

    /// 가운데 c 를 기준으로 s 배 확대한 transform
    static func scale(_ layer: CALayer, by s: CGFloat, around c: CGPoint) -> CATransform3D {
        let a = layer.position
        var t = CATransform3DMakeTranslation((1 - s) * (c.x - a.x), (1 - s) * (c.y - a.y), 0)
        t = CATransform3DScale(t, s, s, 1)
        return t
    }
}
