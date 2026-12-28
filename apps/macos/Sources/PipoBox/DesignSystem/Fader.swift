import SwiftUI

/// Fader vertical con las mismas maneras que la perilla: arrastre relativo, Shift fino, doble clic al inicio y clic en el número.
struct Fader: View {
    let label: String, range: ClosedRange<Double>, step: Double, unit: String, initial: Double
    @Binding var value: Double
    @State private var at: Double?
    @State private var lastY: CGFloat = 0
    static let height: CGFloat = 150
    private var text: String { value.text(step.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + unit }

    var body: some View {
        VStack(spacing: 5) {
            Readout(label: label, text: text, range: range, step: step, width: 34, size: 11, value: $value)
            Canvas { c, size in
                let x = size.width / 2, travel = size.height - 12
                func y(_ v: Double) -> CGFloat { 6 + travel * (1 - Knob.position(v, range, log: false)) }
                c.fill(Path(roundedRect: CGRect(x: x - 2, y: 4, width: 4, height: size.height - 8), cornerRadius: 2), with: .color(.shade(0.6)))
                // Marca del punto neutro (0 dB, o 100 % en Master).
                c.fill(Path(CGRect(x: 1, y: y(initial) - 1, width: size.width - 2, height: 2)), with: .color(.goldInk.opacity(0.75)))
                let cap = Path(roundedRect: CGRect(x: x - 10, y: y(value) - 6, width: 20, height: 12), cornerRadius: 3)
                var s = c; s.addFilter(.shadow(color: .black.opacity(0.5), radius: 2, y: 1))
                s.fill(cap, with: .linearGradient(Gradient(colors: [Color(white: 0.93), Color(white: 0.56)]), startPoint: CGPoint(x: x, y: y(value) - 6), endPoint: CGPoint(x: x, y: y(value) + 6)))
                c.fill(Path(CGRect(x: x - 10, y: y(value) - 0.5, width: 20, height: 1)), with: .color(.black))
            }
            .frame(width: 30, height: Self.height).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if at == nil { at = Knob.position(value, range, log: false); lastY = g.startLocation.y }
                at = Knob.dragged(at!, up: lastY - g.location.y, travel: Self.height - 12, fine: NSEvent.modifierFlags.contains(.shift)); lastY = g.location.y
                let v = Knob.value(at!, range, step: step, log: false)
                if v != value { value = v }
            }.onEnded { _ in at = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = initial })
            .help("\(label): arrastrá arriba o abajo. Shift: fino. Doble clic: \(initial.text(0))\(unit)")
            Text(label).foregroundStyle(Color.soft)
        }
        .font(.system(size: 11)).lineLimit(1).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(text)
        .accessibilityAdjustableAction { d in
            let p = Knob.position(value, range, log: false) + (d == .increment ? 0.02 : -0.02)
            value = Knob.value(p, range, step: step, log: false)
        }
    }
}
