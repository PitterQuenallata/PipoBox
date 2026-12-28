import SwiftUI

/// Vista Clásica: una sola onda de un color, que muestra lo que suena.
enum RulerUnit: String, CaseIterable { case db = "dB", percent = "%" }

/// Componentes de 0 a 255, para pintar fuera del hilo principal. La onda es del dorado de la marca; lo demás no se le parece.
struct ClassicPalette: Equatable, Sendable {
    var back, wave, grid, center, cursor, mark, proposal: SIMD3<Float>
    static func rgb(_ c: NSColor) -> SIMD3<Float> {
        let c = c.usingColorSpace(.sRGB) ?? c
        return (SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)) * 255).rounded(.toNearestOrEven)
    }
    static func theme(dark: Bool) -> ClassicPalette {
        var p = ClassicPalette(back: [0, 0, 0], wave: [0, 0, 0], grid: [0, 0, 0], center: [0, 0, 0], cursor: [0, 0, 0], mark: [0, 0, 0], proposal: [0, 0, 0])
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            p = ClassicPalette(back: rgb(Palette.well), wave: rgb(Palette.goldInk),
                               grid: dark ? [34, 34, 38] : [228, 224, 214], center: dark ? [78, 78, 84] : [164, 158, 146],
                               cursor: dark ? [255, 255, 255] : [27, 27, 30], mark: rgb(Palette.soft), proposal: rgb(Palette.proposal))
        }
        return p
    }
    /// La selección: fondo y onda cambiados, con los mismos dos colores.
    var inverted: ClassicPalette {
        func mix(_ k: Float) -> SIMD3<Float> { wave + (back - wave) * k }
        return ClassicPalette(back: wave, wave: back, grid: mix(0.14), center: mix(0.4), cursor: cursor, mark: mix(0.8), proposal: back)
    }
    static func color(_ c: SIMD3<Float>) -> NSColor { NSColor(srgbRed: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255, alpha: 1) }
}

struct ClassicLook: Equatable { var unit: RulerUnit }

extension WavePaint {
    static let classicFill = 0.98
    /// Líneas de la rejilla y de la regla, sin el cero: texto y amplitud. `half`: puntos del cero a 0 dB; `limit`: hasta dónde hay lugar.
    static func marks(_ unit: RulerUnit, half: Double, limit: Double) -> [(text: String, amp: Double)] {
        if unit == .db { return dbMarks(half: half, limit: limit).map { ($0.text(0), Preview.lin($0)) } }
        let step = [5.0, 10, 20, 25, 50].first { $0 / 100 * half >= 16 } ?? 100
        return stride(from: step, through: 100, by: step).filter { $0 / 100 * half <= limit + 0.5 }.map { ($0.text(0), $0 / 100) }
    }
}

/// Regla vertical: clic cambia entre dB y %.
struct ClassicScale: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let unit = model.rulerUnit, tall = model.tall
        Canvas { g, size in
            let mid = size.height / 2, amp = mid * WavePaint.classicFill * tall
            func mark(_ t: String, _ y: Double) {
                g.fill(Path(CGRect(x: 0, y: y, width: 5, height: 1)), with: .color(.wash(0.4)))
                g.draw(Text(t).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft), at: CGPoint(x: 10, y: y.clamped(8, size.height - 8)), anchor: .leading)
            }
            mark(unit == .db ? "−∞" : "0", mid)
            var last = [mid, mid]
            for m in WavePaint.marks(unit, half: amp, limit: mid) {
                for (k, y) in [mid - m.amp * amp, mid + m.amp * amp].enumerated() {
                    let at = y.clamped(8, size.height - 8)
                    if abs(at - last[k]) >= 13 { mark(m.text, y); last[k] = at }
                }
            }
        }
        .contentShape(Rectangle()).onTapGesture { model.rulerUnit = unit == .db ? .percent : .db }
        .help("Clic: regla en dB o en %").accessibilityLabel("Regla en \(unit.rawValue)").accessibilityAddTraits(.isButton)
    }
}

/// Segunda línea del transporte: la selección, lo visible y «Antes».
struct ClassicBar: View {
    @Environment(DeskModel.self) var model
    let wide: Bool
    var body: some View {
        let r = model.range?.span, v = model.visible
        HStack(spacing: 10) {
            group("Selección", r?.lowerBound, r?.upperBound)
            if wide { Divider().frame(height: 26); group("Visible", max(0, v.lowerBound), min(model.duration, v.upperBound)) }
            Spacer(minLength: 0)
            BeforeButton()
        }
    }
    private func group(_ title: String, _ a: Double?, _ b: Double?) -> some View {
        HStack(spacing: 10) {
            Text(title).fontWeight(.semibold).frame(width: 64, alignment: .leading)
            stat("Inicio", a); stat("Fin", b); stat("Duración", a.flatMap { a in b.map { $0 - a } })
        }.accessibilityElement(children: .combine)
    }
    private func stat(_ t: String, _ v: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.system(size: 11)).foregroundStyle(Color.soft)
            Text(v?.clock ?? "–").monospacedDigit().lineLimit(1).fixedSize()
        }.frame(width: 62, alignment: .leading)
    }
}

/// Mientras se mantiene, se ve y se oye el original.
private struct BeforeButton: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        Text("Antes").fontWeight(.semibold).padding(.horizontal, 16).frame(height: 30)
            .foregroundStyle(model.holding ? Color.onGold : .primary)
            .background(model.holding ? Color.gold : .wash(0.12), in: Capsule()).contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in model.holdBefore(true) }.onEnded { _ in model.holdBefore(false) })
            .help("Mantené apretado (o la tecla A) para ver y oír el original")
            .accessibilityAddTraits(.isButton).accessibilityAction { model.holdBefore(!model.holding) }
    }
}
