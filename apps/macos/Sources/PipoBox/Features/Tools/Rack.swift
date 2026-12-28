import SwiftUI

/// Frentes de los compresores, con perillas y aguja.
struct OpticalRack: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let d = Optical()
        Faceplate(fill: [Color(hex: 0xDAD6CC), Color(hex: 0xBDB8AC)], light: true) {
            HStack(alignment: .bottom, spacing: 6) {
                Knob(label: "Ganancia", range: 0...18, step: 0.5, unit: " dB", initial: d.gain, size: 66, value: model.bind(\.optical.gain))
                Needle().frame(maxWidth: .infinity).frame(height: 92).padding(.bottom, 10)
                Knob(label: "Reducción", range: 0...100, step: 1, unit: "", initial: d.reduction, size: 66, value: model.bind(\.optical.reduction))
            }
            HStack(spacing: 10) {
                Segments(label: "Tipo", items: ["2A", "3A"], title: { $0 }, value: model.bind(\.optical.type))
                Segments(label: "Modo", items: [false, true], title: { $0 ? "Limit" : "Compress" }, value: model.bind(\.optical.limit))
            }
        }
    }
}

struct FETRack: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let d = FET(), now = model.chain.fet.ratio
        Faceplate(fill: [Color(hex: 0x2A2B2E), Color(hex: 0x151618)]) {
            HStack(spacing: 10) {
                Needle().frame(maxWidth: .infinity).frame(height: 92)
                VStack(spacing: 3) {
                    Text("Ratio").font(.system(size: 11, weight: .medium))
                    ForEach(FET.ratios.reversed(), id: \.self) { r in
                        Button { model.tune { $0.fet.ratio = r } } label: {
                            Text(r).font(.system(size: 10, weight: .semibold)).frame(width: 54, height: 14)
                                .foregroundStyle(r == now ? .black : .white)
                                .background(r == now ? Color(white: 0.88) : Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 3)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Ratio \(r)").accessibilityAddTraits(r == now ? .isSelected : [])
                    }
                }
            }
            HStack(spacing: 0) {
                Knob(label: "Entrada", range: -30...40, step: 0.5, unit: " dB", initial: d.input, size: 74, look: .silver, value: model.bind(\.fet.input)).frame(maxWidth: .infinity)
                Knob(label: "Salida", range: -30...40, step: 0.5, unit: " dB", initial: d.output, size: 74, look: .silver, value: model.bind(\.fet.output)).frame(maxWidth: .infinity)
            }
            HStack(spacing: 0) {
                Knob(label: "Ataque", range: 0...100, step: 1, unit: "", initial: d.attack, size: 44, look: .silver, value: model.bind(\.fet.attack)).frame(maxWidth: .infinity)
                Knob(label: "Relajación", range: 0...100, step: 1, unit: "", initial: d.release, size: 44, look: .silver, value: model.bind(\.fet.release)).frame(maxWidth: .infinity)
                Knob(label: "Mezcla", range: 0...100, step: 1, unit: " %", initial: d.mix, size: 44, look: .silver, value: model.bind(\.fet.mix)).frame(maxWidth: .infinity)
            }
        }
        Text("Entrada empuja contra un umbral fijo y Salida compensa. En Ataque y Relajación, 100 es lo más rápido.")
            .foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
    }
}

struct ColorRack: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let d = ColorComp()
        Faceplate(fill: [Color(hex: 0x33454F), Color(hex: 0x1B272E)]) {
            Needle().frame(width: 190, height: 92)
            Segments(label: "Carácter", items: ["Cinta", "Válvula", "Transformador"], title: { $0 }, value: model.bind(\.color.character))
            HStack(spacing: 0) {
                Knob(label: "Umbral", range: -40...0, step: 0.5, unit: " dB", initial: d.threshold, size: 60, value: model.bind(\.color.threshold)).frame(maxWidth: .infinity)
                Knob(label: "Saturación", range: 0...100, step: 1, unit: " %", initial: d.saturation, size: 60, value: model.bind(\.color.saturation)).frame(maxWidth: .infinity)
                Knob(label: "Ganancia", range: 0...18, step: 0.5, unit: " dB", initial: d.gain, size: 60, value: model.bind(\.color.gain)).frame(maxWidth: .infinity)
            }
            HStack(spacing: 0) {
                Knob(label: "Ratio", range: 1...12, step: 0.1, unit: " : 1", initial: d.ratio, size: 42, log: true, value: model.bind(\.color.ratio)).frame(maxWidth: .infinity)
                Knob(label: "Ataque", range: 0.5...50, step: 0.5, unit: " ms", initial: d.attack, size: 42, log: true, value: model.bind(\.color.attack)).frame(maxWidth: .infinity)
                Knob(label: "Relajación", range: 20...1500, step: 10, unit: " ms", initial: d.release, size: 42, log: true, value: model.bind(\.color.release)).frame(maxWidth: .infinity)
                Knob(label: "Mezcla", range: 0...100, step: 1, unit: " %", initial: d.mix, size: 42, value: model.bind(\.color.mix)).frame(maxWidth: .infinity)
            }
        }
    }
}

private struct Faceplate<C: View>: View {
    let fill: [Color]
    var light = false
    @ViewBuilder let content: C
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(spacing: 14) { content }.padding(12).frame(maxWidth: .infinity)
            .background(LinearGradient(colors: fill, startPoint: .top, endPoint: .bottom), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(light ? 0.5 : 0.14)))
            .environment(\.colorScheme, light ? .light : .dark)
    }
}

/// Aguja de reducción del canal elegido, donde está el cursor. Sale de la misma onda que calcula el motor.
private struct Needle: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let r = model.reductionNow
        NeedleDial(reduction: (r * 5).rounded() / 5).equatable()
            .accessibilityElement(children: .ignore).accessibilityLabel("Reducción").accessibilityValue(r.text() + " dB")
    }
}
struct NeedleDial: View, Equatable {
    let reduction: Double
    /// 0 a la derecha, 20 a la izquierda; más lugar para los primeros dB.
    static func place(_ r: Double) -> Double { 1 - pow(r.clamped(0, 20) / 20, 0.7) }
    var body: some View {
        Canvas { c, size in
            let box = CGRect(origin: .zero, size: size), plate = Path(roundedRect: box, cornerRadius: 5)
            c.fill(plate, with: .linearGradient(Gradient(colors: [Color(hex: 0xFFF3CF), Color(hex: 0xEBCF8C)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            c.clip(to: plate)
            let pivot = CGPoint(x: size.width / 2, y: size.height * 1.22), reach = size.height * 0.98, half = min(0.72, asin(min(1, (size.width / 2 - 12) / reach)))
            func at(_ r: Double, _ d: CGFloat) -> CGPoint { let a = (Self.place(r) * 2 - 1) * half; return CGPoint(x: pivot.x + sin(a) * d, y: pivot.y - cos(a) * d) }
            let ink = Color(hex: 0x2A2118)
            var arc = Path(); arc.move(to: at(20, reach - 8)); for i in stride(from: 19.5, through: 0, by: -0.5) { arc.addLine(to: at(i, reach - 8)) }
            c.stroke(arc, with: .color(ink), lineWidth: 1)
            for r in [0.0, 1, 2, 3, 5, 7, 10, 15, 20] {
                var t = Path(); t.move(to: at(r, reach - 8)); t.addLine(to: at(r, reach - 3)); c.stroke(t, with: .color(ink), lineWidth: 1)
                if [0, 3, 5, 10, 20].contains(r) { c.draw(Text(r.text(0)).font(.system(size: 9, weight: .semibold)).foregroundStyle(ink), at: at(r, reach + 4)) }
            }
            c.draw(Text("Reducción dB").font(.system(size: 9, weight: .medium)).foregroundStyle(ink.opacity(0.75)), at: CGPoint(x: size.width / 2, y: size.height * 0.62))
            var n = Path(); n.move(to: pivot); n.addLine(to: at(reduction, reach - 5))
            c.stroke(n, with: .color(Color(hex: 0xB3261E)), lineWidth: 1.5)
            c.stroke(plate, with: .color(.black.opacity(0.55)), lineWidth: 2)
        }
    }
}
