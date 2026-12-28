import SwiftUI

/// Giro de "trabajando". Lo mueve Core Animation: no redibuja nada. Quieto con Reducir movimiento.
struct Spinner: View {
    var size = 12.0
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View { Ring(still: still).frame(width: size, height: size).accessibilityHidden(true) }
}

private struct Ring: NSViewRepresentable {
    let still: Bool
    func makeNSView(context: Context) -> RingView { RingView() }
    func updateNSView(_ v: RingView, context: Context) { v.still = still; v.spin() }
}

private final class RingView: NSView {
    var still = false
    private let arc = CAShapeLayer()
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        arc.fillColor = nil; arc.strokeColor = Palette.goldInk.cgColor; arc.lineWidth = 2; arc.lineCap = .round
        layer?.addSublayer(arc)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint() }
    private func tint() { effectiveAppearance.performAsCurrentDrawingAppearance { arc.strokeColor = Palette.goldInk.cgColor } }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        arc.frame = bounds
        let p = CGMutablePath()
        p.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: max(0, bounds.width / 2 - 1), startAngle: 0, endAngle: 1.5 * .pi, clockwise: false)
        arc.path = p
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); tint(); spin() }
    func spin() {
        if still || window == nil { arc.removeAllAnimations(); return }
        guard arc.animation(forKey: "giro") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0; a.toValue = -2 * Double.pi; a.duration = 0.9; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
        arc.add(a, forKey: "giro")
    }
}
