import SwiftUI

/// Perilla: arrastrar arriba o abajo, Shift para ir fino, doble clic vuelve al inicio, clic en el número para escribirlo.
struct Knob: View {
    enum Look { case black, silver }
    let label: String, range: ClosedRange<Double>, step: Double, unit: String, initial: Double
    var size: CGFloat = 54, look = Look.black, log = false // log: para tiempos, da más recorrido a los cortos
    @Binding var value: Double
    @State private var turn: Double? // posición sin redondear mientras se arrastra
    @State private var lastY: CGFloat = 0

    static let travel: CGFloat = 170 // puntos de punta a punta
    static func position(_ v: Double, _ r: ClosedRange<Double>, log: Bool) -> Double {
        let v = v.clamped(r.lowerBound, r.upperBound)
        return log ? Foundation.log(v / r.lowerBound) / Foundation.log(r.upperBound / r.lowerBound) : (v - r.lowerBound) / (r.upperBound - r.lowerBound)
    }
    static func value(_ p: Double, _ r: ClosedRange<Double>, step: Double, log: Bool) -> Double {
        let p = p.clamped(0, 1)
        let v = log ? r.lowerBound * pow(r.upperBound / r.lowerBound, p) : r.lowerBound + p * (r.upperBound - r.lowerBound)
        return ((v / step).rounded() * step).clamped(r.lowerBound, r.upperBound)
    }
    /// La posición (0 a 1) tras arrastrar `up` puntos hacia arriba. Es relativo: tocar no mueve nada.
    static func dragged(_ position: Double, up: CGFloat, travel: CGFloat, fine: Bool) -> Double {
        (position + Double(up / travel) * (fine ? 0.15 : 1)).clamped(0, 1)
    }
    private var text: String { value.text(step.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + unit }

    var body: some View {
        VStack(spacing: 3) {
            Text(label).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
            Dial(position: Self.position(value, range, log: log), look: look).equatable().frame(width: size + 14, height: size + 14)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                    if turn == nil { turn = Self.position(value, range, log: log); lastY = g.startLocation.y }
                    turn = Self.dragged(turn!, up: lastY - g.location.y, travel: Self.travel, fine: NSEvent.modifierFlags.contains(.shift)); lastY = g.location.y
                    let v = Self.value(turn!, range, step: step, log: log)
                    if v != value { value = v }
                }.onEnded { _ in turn = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = initial })
                .help("\(label): arrastrá arriba o abajo. Shift: fino. Doble clic: \(initial.text(1))\(unit)")
            Readout(label: label, text: text, range: range, step: step, width: size + 10, size: 12, value: $value)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(text)
        .accessibilityAdjustableAction { d in
            let p = Self.position(value, range, log: log) + (d == .increment ? 0.05 : -0.05)
            value = Self.value(p, range, step: step, log: log)
        }
    }
}

/// El número de una perilla o un fader: clic para escribirlo.
struct Readout: View {
    let label: String, text: String, range: ClosedRange<Double>, step: Double, width: CGFloat, size: CGFloat
    @Binding var value: Double
    @State private var typing = false
    @State private var typed = 0.0
    @FocusState private var focus: Bool
    var body: some View {
        if typing {
            TextField(label, value: $typed, format: .number.precision(.fractionLength(0...1)).grouping(.never))
                .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: size, weight: .semibold)).frame(width: width, height: 16).focused($focus)
                .onSubmit { value = ((typed / step).rounded() * step).clamped(range.lowerBound, range.upperBound); typing = false }
                .onExitCommand { typing = false }
                .onChange(of: focus) { if !focus { typing = false } }
        } else {
            Text(text).font(.system(size: size, weight: .semibold)).monospacedDigit().fixedSize().frame(height: 16)
                .contentShape(Rectangle()).onTapGesture { typed = value; typing = true; focus = true }
        }
    }
}

private struct Dial: View, Equatable {
    let position: Double, look: Knob.Look
    var body: some View {
        Canvas { c, size in
            let m = CGPoint(x: size.width / 2, y: size.height / 2), r = size.width / 2 - 7
            func at(_ p: Double, _ d: CGFloat) -> CGPoint { let a = (135 + 270 * p) * .pi / 180; return CGPoint(x: m.x + cos(a) * d, y: m.y + sin(a) * d) }
            for i in 0...10 {
                var t = Path(); t.move(to: at(Double(i) / 10, r + 3)); t.addLine(to: at(Double(i) / 10, r + (i % 5 == 0 ? 7 : 5.5)))
                c.stroke(t, with: .color(.primary.opacity(i % 5 == 0 ? 0.8 : 0.45)), lineWidth: 1.2)
            }
            let dark = look == .black
            let body = Path(ellipseIn: CGRect(x: m.x - r, y: m.y - r, width: 2 * r, height: 2 * r))
            var s = c; s.addFilter(.shadow(color: .black.opacity(0.45), radius: 3, y: 2))
            s.fill(body, with: .linearGradient(Gradient(colors: dark ? [Color(white: 0.30), Color(white: 0.09)] : [Color(white: 0.93), Color(white: 0.56)]),
                                              startPoint: CGPoint(x: m.x, y: m.y - r), endPoint: CGPoint(x: m.x, y: m.y + r)))
            let k = r * 0.76, cap = Path(ellipseIn: CGRect(x: m.x - k, y: m.y - k, width: 2 * k, height: 2 * k))
            c.fill(cap, with: .linearGradient(Gradient(colors: dark ? [Color(white: 0.15), Color(white: 0.22)] : [Color(white: 0.72), Color(white: 0.88)]),
                                             startPoint: CGPoint(x: m.x, y: m.y - k), endPoint: CGPoint(x: m.x, y: m.y + k)))
            var mark = Path(); mark.move(to: at(position, r * 0.38)); mark.addLine(to: at(position, r * 0.94))
            c.stroke(mark, with: .color(dark ? .white : .black), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }
}
