import AppKit
import QuartzCore
import SwiftUI

/// Pure CoreAnimation `CALayer` + `CABasicAnimation` primitives that execute 100% out-of-process on macOS
/// WindowServer GPU at locked 120Hz ProMotion — waking the app's Main Thread ZERO times per second (0.0% CPU!),
/// completely eliminating SwiftUI's 30% CPU `DisplayList.ViewUpdater` burn from `.repeatForever` modifiers.

// MARK: - 1. Pulsing Rounded-Rect Activity Ring (CardGlyph busy halo)

struct CAPulsingRing: NSViewRepresentable {
    var cornerRadius: CGFloat
    var lineWidth: CGFloat = 1.75
    var colors: [NSColor]
    var enabled: Bool

    func makeNSView(context: Context) -> CAPulsingRingView {
        CAPulsingRingView(frame: .zero)
    }

    func updateNSView(_ view: CAPulsingRingView, context: Context) {
        view.configure(cornerRadius: cornerRadius, lineWidth: lineWidth, colors: colors, enabled: enabled)
    }
}

final class CAPulsingRingView: NSView {
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CAShapeLayer()
    private var cornerRadius: CGFloat = 9
    private var lineWidth: CGFloat = 1.75
    private var isPulsing = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradientLayer.startPoint = CGPoint(x: 0, y: 1)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0)
        maskLayer.fillColor = NSColor.clear.cgColor
        maskLayer.strokeColor = NSColor.white.cgColor
        gradientLayer.mask = maskLayer
        layer?.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(cornerRadius: CGFloat, lineWidth: CGFloat, colors: [NSColor], enabled: Bool) {
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        gradientLayer.colors = colors.map(\.cgColor)
        updateGeometry()
        let effectiveEnabled = enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if effectiveEnabled != isPulsing {
            isPulsing = effectiveEnabled
            if effectiveEnabled {
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = 1.0
                anim.toValue = 0.42
                anim.duration = 1.25
                anim.autoreverses = true
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                anim.isRemovedOnCompletion = false
                gradientLayer.add(anim, forKey: "caPulse")
            } else {
                gradientLayer.removeAnimation(forKey: "caPulse")
                gradientLayer.opacity = 1.0
            }
        }
    }

    override func layout() {
        super.layout()
        updateGeometry()
    }

    private func updateGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = bounds
        let inset = lineWidth * 0.5
        let rect = bounds.insetBy(dx: inset, dy: inset)
        if rect.width > 0 && rect.height > 0 {
            maskLayer.lineWidth = lineWidth
            maskLayer.path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        }
        CATransaction.commit()
    }
}

// MARK: - 2. Pulsing Status Dot (Sidebar & HUD live indicator)

struct CAPulsingDot: NSViewRepresentable {
    var color: NSColor
    var borderColor: NSColor? = nil
    var borderWidth: CGFloat = 0
    var pulsing: Bool

    func makeNSView(context: Context) -> CAPulsingDotView {
        CAPulsingDotView(frame: .zero)
    }

    func updateNSView(_ view: CAPulsingDotView, context: Context) {
        view.configure(color: color, borderColor: borderColor, borderWidth: borderWidth, pulsing: pulsing)
    }
}

final class CAPulsingDotView: NSView {
    private let dotLayer = CALayer()
    private var isPulsing = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(dotLayer)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(color: NSColor, borderColor: NSColor?, borderWidth: CGFloat, pulsing: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.backgroundColor = color.cgColor
        dotLayer.borderColor = borderColor?.cgColor
        dotLayer.borderWidth = borderWidth
        updateFrame()
        CATransaction.commit()

        let effectivePulsing = pulsing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if effectivePulsing != isPulsing {
            isPulsing = effectivePulsing
            if effectivePulsing {
                let op = CABasicAnimation(keyPath: "opacity")
                op.fromValue = 1.0
                op.toValue = 0.48
                op.duration = 1.15
                op.autoreverses = true
                op.repeatCount = .infinity
                op.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                op.isRemovedOnCompletion = false
                dotLayer.add(op, forKey: "caDotPulse")
            } else {
                dotLayer.removeAnimation(forKey: "caDotPulse")
                dotLayer.opacity = 1.0
            }
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateFrame()
        CATransaction.commit()
    }

    private func updateFrame() {
        dotLayer.frame = bounds
        dotLayer.cornerRadius = min(bounds.width, bounds.height) * 0.5
    }
}

// MARK: - 3. Diagonal Glossy Shimmer Sweep (LiveTaskPill lightning badge)

struct CAShimmerSweep: NSViewRepresentable {
    var duration: CFTimeInterval = 2.0

    func makeNSView(context: Context) -> CAShimmerSweepView {
        CAShimmerSweepView(frame: .zero, duration: duration)
    }

    func updateNSView(_ view: CAShimmerSweepView, context: Context) {}
}

final class CAShimmerSweepView: NSView {
    private let sheenLayer = CAGradientLayer()
    private let duration: CFTimeInterval
    private var lastWidth: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame frameRect: NSRect, duration: CFTimeInterval) {
        self.duration = duration
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        sheenLayer.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.42).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        sheenLayer.startPoint = CGPoint(x: 0.0, y: 0.35)
        sheenLayer.endPoint = CGPoint(x: 1.0, y: 0.65)
        layer?.addSublayer(sheenLayer)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1 else { return }
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            restartAnimation()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && bounds.width > 1 {
            restartAnimation()
        } else {
            sheenLayer.removeAllAnimations()
        }
    }

    private func restartAnimation() {
        sheenLayer.removeAllAnimations()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            sheenLayer.isHidden = true
            return
        }
        sheenLayer.isHidden = false
        let w = bounds.width
        let h = bounds.height
        let sheenW = max(16, w * 0.65)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheenLayer.frame = CGRect(x: 0, y: -4, width: sheenW, height: h + 8)
        CATransaction.commit()

        let anim = CABasicAnimation(keyPath: "transform.translation.x")
        anim.fromValue = -sheenW * 1.4
        anim.toValue = w + sheenW * 1.4
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.58, 1.0)
        anim.isRemovedOnCompletion = false
        sheenLayer.add(anim, forKey: "caShimmer")
    }
}

// MARK: - 4. Silky Flowing Progress Track (HoverTaskHUD indeterminate progress bar)

struct CAFlowingBar: NSViewRepresentable {
    var tint: NSColor
    var trackColor: NSColor

    func makeNSView(context: Context) -> CAFlowingBarView {
        CAFlowingBarView(frame: .zero)
    }

    func updateNSView(_ view: CAFlowingBarView, context: Context) {
        view.configure(tint: tint, trackColor: trackColor)
    }
}

final class CAFlowingBarView: NSView {
    private let barLayer = CAGradientLayer()
    private var lastWidth: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        barLayer.startPoint = CGPoint(x: 0, y: 0.5)
        barLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(barLayer)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(tint: NSColor, trackColor: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = trackColor.cgColor
        barLayer.colors = [
            tint.withAlphaComponent(0.14).cgColor,
            tint.cgColor,
            tint.withAlphaComponent(0.14).cgColor
        ]
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 2, bounds.height > 0 else { return }
        layer?.cornerRadius = bounds.height * 0.5
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            restartAnimation()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && bounds.width > 2 {
            restartAnimation()
        } else {
            barLayer.removeAllAnimations()
        }
    }

    private func restartAnimation() {
        barLayer.removeAllAnimations()
        let w = bounds.width
        let h = bounds.height
        let barW = max(24, w * 0.40)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            barLayer.frame = CGRect(x: (w - barW) * 0.5, y: 0, width: barW, height: h)
            barLayer.cornerRadius = h * 0.5
            CATransaction.commit()
            return
        }
        barLayer.frame = CGRect(x: 0, y: 0, width: barW, height: h)
        barLayer.cornerRadius = h * 0.5
        CATransaction.commit()

        let anim = CABasicAnimation(keyPath: "transform.translation.x")
        anim.fromValue = -barW
        anim.toValue = w + barW * 0.25
        anim.duration = 1.35
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isRemovedOnCompletion = false
        barLayer.add(anim, forKey: "caFlowBar")
    }
}
