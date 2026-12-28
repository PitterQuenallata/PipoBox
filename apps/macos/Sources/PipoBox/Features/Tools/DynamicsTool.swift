import SwiftUI

struct DynamicsTool: View {
    enum Tab: String, CaseIterable {
        case graphic = "Graphic", traditional = "Traditional", timing = "Attack/Release", band = "Band Limiting"
        var title: String { switch self { case .graphic: "Gráfico"; case .traditional: "Tradicional"; case .timing: "Tiempos"; case .band: "Banda" } }
    }
    @Environment(DeskModel.self) var model
    @AppStorage("pestanaDynamics") private var tab = Tab.graphic
    @AppStorage("verCurva") private var showCurve = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Comparator()
            switch model.chain.model {
            case .off: Text("El audio pasa sin comprimir. Los ajustes de cada compresor quedan guardados.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            case .curve: curveView
            case .optical:
                PresetBar(store: \.optical, value: \.optical, tool: .dynamics)
                OpticalRack(); curvePeek
            case .fet:
                PresetBar(store: \.fet, value: \.fet, tool: .dynamics)
                FETRack(); curvePeek
            case .color:
                PresetBar(store: \.color, value: \.color, tool: .dynamics)
                ColorRack(); curvePeek
            }
        }
    }

    private var curvePeek: some View { DisclosureGroup("Ver la curva", isExpanded: $showCurve) { CurveGraph(editable: false).padding(.top, 8) } }
    @ViewBuilder private var curveView: some View {
        PresetBar(store: \.curve, value: \.curve, tool: .dynamics)
        Segments(label: "Pestaña", items: Tab.allCases, title: \.title, value: $tab).controlSize(.small)
            .help(Tab.allCases.map { "\($0.title): \($0.rawValue)" }.joined(separator: " · "))
        switch tab {
        case .graphic:
            CurveGraph(editable: true)
            HStack {
                Button("Plana") { model.tune { $0.curve.points = CurveDynamics().points } }.help("Flat")
                Button("Invertir") { model.tune { $0.curve.points = Self.inverted($0.curve.points) } }.help("Invert")
                Spacer()
                Toggle("Suavizar", isOn: model.bind(\.curve.splines)).toggleStyle(.checkbox).help("Splines")
                Text("Splines").font(.system(size: 10)).foregroundStyle(Color.soft)
            }
            SectionList(editable: false)
        case .traditional:
            SectionList(editable: true)
            NumberRow(label: "Compensación de salida", english: "Output gain", range: -40...40, unit: "dB", value: model.bind(\.curve.outGain))
        case .timing:
            heading("Procesador de ganancia", "Gain processor")
            NumberRow(label: "Ganancia de salida", english: "Output gain", range: -40...40, unit: "dB", value: model.bind(\.curve.outGain))
            NumberRow(label: "Ataque", english: "Attack time", range: 0...500, unit: "ms", value: model.bind(\.curve.attack))
            NumberRow(label: "Relajación", english: "Release time", range: 0...5000, unit: "ms", value: model.bind(\.curve.release))
            Toggle("Canales unidos", isOn: model.bind(\.curve.joint)).toggleStyle(.checkbox).help("Joint channels")
            Divider()
            heading("Detector de nivel", "Level detector")
            NumberRow(label: "Ganancia de entrada", english: "Input gain", range: -40...40, unit: "dB", value: model.bind(\.curve.inGain))
            NumberRow(label: "Ataque", english: "Attack time", range: 0...500, unit: "ms", value: model.bind(\.curve.detAttack))
            NumberRow(label: "Relajación", english: "Release time", range: 0...5000, unit: "ms", value: model.bind(\.curve.detRelease))
            Segments(label: "Detector", items: [false, true], title: { $0 ? "RMS" : "Pico" }, value: model.bind(\.curve.rms)).help("Pico: Peak")
            Divider()
            NumberRow(label: "Anticipación", english: "Lookahead", range: 0...30, unit: "ms", value: model.bind(\.curve.lookahead))
        case .band:
            Text("La dinámica actúa solo dentro de estas frecuencias.").foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            NumberRow(label: "Corte grave", english: "Low cutoff", range: 0...24000, unit: "Hz", value: model.bind(\.curve.low))
            NumberRow(label: "Corte agudo", english: "High cutoff", range: 0...24000, unit: "Hz", value: model.bind(\.curve.high))
        }
    }
    private func heading(_ t: String, _ english: String) -> some View {
        HStack(spacing: 6) { Text(t).foregroundStyle(Color.soft); Text(english).font(.system(size: 10)).foregroundStyle(Color.faint(0.7)) }
    }

    /// Refleja la curva sobre la diagonal; si no queda creciente, la refleja en vertical.
    static func inverted(_ p: [CurvePoint]) -> [CurvePoint] {
        let q = p.map { CurvePoint(x: $0.y, y: $0.x) }
        if q.first?.x == -100, q.last?.x == 0, zip(q, q.dropFirst()).allSatisfy({ $0.x < $1.x }) { return q }
        return p.map { CurvePoint(x: $0.x, y: (2 * $0.x - $0.y).clamped(-100, 0)) }
    }
}

/// Entrada (horizontal) y salida (vertical), de −100 a 0 dB. Arrastrar mueve un punto; doble clic lo agrega o lo quita.
struct CurveGraph: View {
    @Environment(DeskModel.self) var model
    let editable: Bool
    @State private var drag: Int?
    @State private var missed = false

    var body: some View {
        let chain = model.chain, pts = chain.curve.points
        GeometryReader { g in
            let s = CGSize(width: g.size.width - 30, height: g.size.height - 18)
            ZStack(alignment: .topLeading) {
                CurveGrid().equatable()
                Canvas { c, _ in
                    let x = Array(stride(from: -100.0, through: 0, by: 0.5)), y = AudioEngine.dynamicsCurve(chain, x)
                    var line = Path(); line.addLines(zip(x, y).map { at(CurvePoint(x: $0, y: $1.clamped(-100, 0)), s) })
                    c.stroke(line, with: .color(.goldInk), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    if editable { for p in pts { let q = at(p, s); c.fill(Path(ellipseIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)), with: .color(.text)) } }
                }
                if editable {
                    Color.clear.contentShape(Rectangle()).frame(width: s.width, height: s.height)
                        .onTapGesture(count: 2) { tap($0, s) }
                        .simultaneousGesture(DragGesture(minimumDistance: 2).onChanged { move($0, s) }.onEnded { _ in drag = nil; missed = false })
                }
            }
        }
        .frame(height: 236)
        .accessibilityElement(children: .ignore).accessibilityLabel("Rango dinámico, entrada y salida en dB")
        .accessibilityValue(editable ? pts.map { "\($0.x.text(0)) a \($0.y.text(0))" }.joined(separator: ", ") : "")
    }
    private func at(_ p: CurvePoint, _ s: CGSize) -> CGPoint { CGPoint(x: (p.x + 100) / 100 * s.width, y: -p.y / 100 * s.height) }
    private func value(_ p: CGPoint, _ s: CGSize) -> CurvePoint {
        func r(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return CurvePoint(x: r(p.x / s.width * 100 - 100).clamped(-100, 0), y: r(-p.y / s.height * 100).clamped(-100, 0))
    }
    private func near(_ p: CGPoint, _ s: CGSize) -> Int? {
        let d = model.chain.curve.points.map { hypot(at($0, s).x - p.x, at($0, s).y - p.y) }
        return d.indices.min { d[$0] < d[$1] }.flatMap { d[$0] < 20 ? $0 : nil }
    }
    private func move(_ e: DragGesture.Value, _ s: CGSize) {
        if drag == nil, !missed { drag = near(e.startLocation, s); missed = drag == nil }
        guard let i = drag else { return }
        var p = model.chain.curve.points; guard p.indices.contains(i) else { return }
        let v = value(e.location, s)
        p[i].y = v.y
        if i > 0, i < p.count - 1 { p[i].x = v.x.clamped(p[i - 1].x + 0.5, p[i + 1].x - 0.5) }
        model.tune("curva") { $0.curve.points = p }
    }
    private func tap(_ l: CGPoint, _ s: CGSize) {
        var p = model.chain.curve.points
        if let i = near(l, s) { guard i > 0, i < p.count - 1 else { return }; p.remove(at: i) }
        else { let v = value(l, s); guard v.x > -100, v.x < 0, !p.contains(where: { $0.x == v.x }) else { return }; p.append(v); p.sort { $0.x < $1.x } }
        model.tune { $0.curve.points = p }
    }
}

/// Fondo, cuadrícula y números: fijos, se dibujan una sola vez.
private struct CurveGrid: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    nonisolated static func == (a: Self, b: Self) -> Bool { true }
    var body: some View {
        let _ = scheme
        return Canvas { c, size in
            let s = CGSize(width: size.width - 30, height: size.height - 18)
            c.fill(Path(roundedRect: CGRect(origin: .zero, size: s), cornerRadius: 8), with: .color(.well))
            var grid = Path()
            for d in stride(from: -90.0, through: -10, by: 10) {
                let p = CGPoint(x: (d + 100) / 100 * s.width, y: -d / 100 * s.height)
                grid.move(to: CGPoint(x: p.x, y: 0)); grid.addLine(to: CGPoint(x: p.x, y: s.height)); grid.move(to: CGPoint(x: 0, y: p.y)); grid.addLine(to: CGPoint(x: s.width, y: p.y))
            }
            c.stroke(grid, with: .color(.wash(0.1)), lineWidth: 1)
            var diagonal = Path(); diagonal.move(to: CGPoint(x: 0, y: s.height)); diagonal.addLine(to: CGPoint(x: s.width, y: 0))
            c.stroke(diagonal, with: .color(.wash(0.45)), style: StrokeStyle(lineWidth: 1, dash: [1, 4]))
            func label(_ t: String) -> Text { Text(t).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.soft) }
            for d in stride(from: -90.0, through: -10, by: 10) {
                c.draw(label(d.text(0)), at: CGPoint(x: s.width + 5, y: -d / 100 * s.height), anchor: .leading)
                c.draw(label(d.text(0)), at: CGPoint(x: (d + 100) / 100 * s.width, y: s.height + 10))
            }
            c.draw(label("dB"), at: CGPoint(x: s.width + 5, y: 0), anchor: .topLeading); c.draw(label((-100.0).text(0)), at: CGPoint(x: s.width + 5, y: s.height), anchor: .bottomLeading)
            c.draw(label("dB"), at: CGPoint(x: 0, y: s.height + 10), anchor: .leading); c.draw(label("0"), at: CGPoint(x: s.width, y: s.height + 10), anchor: .trailing)
        }
    }
}

/// Los tramos de la curva como ratio y umbral: lectura en Graphic, edición en Traditional.
private struct SectionList: View {
    @Environment(DeskModel.self) var model
    let editable: Bool
    private struct Item: Identifiable { let id: Int, comp: Bool, exp: Bool, ratio: Double, top: Bool, threshold: Double }
    private var items: [Item] {
        let p = model.chain.curve.points, last = p.count - 2
        return (0...last).reversed().map { j in
            let a = p[j], b = p[j + 1], s = (b.y - a.y) / max(0.01, b.x - a.x), comp = s < 0.999
            return Item(id: j, comp: comp, exp: s > 1.001, ratio: min(999, comp ? 1 / max(s, 0.001) : s), top: j == last, threshold: j == last ? a.x : b.x)
        }
    }
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: editable ? 8 : 4) {
            if editable { GridRow { Text("Tramos").help("Sections"); Text("Ratios"); Text(""); Text("Umbrales").help("Thresholds") }.foregroundStyle(Color.soft) }
            ForEach(items) { i in
                GridRow {
                    Text(i.comp ? "Comprime" : i.exp ? "Expande" : "Plano").help(i.comp ? "Compress" : i.exp ? "Expand" : "Flat").frame(maxWidth: .infinity, alignment: .leading)
                    if editable {
                        NumberField(label: "Ratio", range: 1...999, value: Binding { i.ratio } set: { setRatio(i, $0) })
                        Text(":1 \(i.top ? "sobre" : "bajo")").help(i.top ? "Above" : "Below").foregroundStyle(Color.soft)
                        NumberField(label: "Umbral en dB", range: -100...0, value: Binding { i.threshold } set: { setThreshold(i, $0) }).disabled(model.chain.curve.points.count < 3)
                    } else {
                        Text((i.ratio >= 999 ? "∞" : i.ratio.text(2)) + " : 1").monospacedDigit().gridColumnAlignment(.trailing)
                        Text("\(i.top ? "sobre" : "bajo") \(i.threshold.text()) dB").monospacedDigit().foregroundStyle(Color.soft)
                    }
                }
            }
        }
    }
    private func setRatio(_ i: Item, _ r: Double) {
        var p = model.chain.curve.points; let a = p[i.id], b = p[i.id + 1], dx = b.x - a.x
        if i.top { p[i.id + 1].y = (a.y + (i.exp ? dx * r : dx / r)).clamped(-100, 0) } else { p[i.id].y = (b.y - (i.comp ? dx / r : dx * r)).clamped(-100, 0) }
        model.tune { $0.curve.points = p }
    }
    private func setThreshold(_ i: Item, _ x: Double) {
        var p = model.chain.curve.points; let j = i.top ? i.id : i.id + 1
        guard j > 0, j < p.count - 1 else { return }
        let nx = x.clamped(p[j - 1].x + 0.5, p[j + 1].x - 0.5)
        p[j].y = (p[j].y + nx - p[j].x).clamped(-100, 0); p[j].x = nx
        model.tune { $0.curve.points = p }
    }
}

/// Fila de compresores para oír uno por vez.
private struct Comparator: View {
    @Environment(DeskModel.self) var model
    private static let letters: [DynamicsModel: (String, String)] = [.off: ("Sin", "compresor"), .curve: ("A", "Curva"), .optical: ("B", "Óptico"), .color: ("C", "Color"), .fet: ("D", "FET")]
    var body: some View {
        let c = model.chain, now = c.on.contains(.dynamics) ? c.model : .off
        VStack(alignment: .leading, spacing: 7) {
            Text("Comparar compresores").font(.system(size: 13, weight: .semibold))
            Text("Un clic y oís ese. Teclas 0 a 4.").font(.system(size: 11)).foregroundStyle(Color.soft)
            HStack(spacing: 4) {
                ForEach(Array(DynamicsModel.compared.enumerated()), id: \.element) { key, m in
                    let on = now == m, set = c.hasSettings(m), (top, name) = Self.letters[m]!
                    Button { model.compare(m) } label: {
                        VStack(spacing: 2) {
                            Text(top).font(.system(size: m == .off ? 11 : 15, weight: .bold))
                            Text(name).font(.system(size: 11, weight: .medium))
                            if m != .off {
                                if set { Circle().frame(width: 6, height: 6).frame(height: 11) }
                                else { Text("sin ajustes").font(.system(size: 9)).opacity(0.7).frame(height: 11) }
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).frame(height: 56)
                        .foregroundStyle(on ? Color.onGold : .primary)
                        .background(on ? Color.gold : .wash(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Tecla \(key): \(m.title)")
                    .accessibilityLabel(m == .off ? m.title : "\(top) \(m.title)").accessibilityValue(m == .off ? "" : set ? "con ajustes" : "sin ajustes")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                Button { model.matchVolume.toggle() } label: {
                    Label("Mismo volumen", systemImage: model.matchVolume ? "checkmark" : "equal")
                        .foregroundStyle(model.matchVolume ? Color.goldInk : .primary)
                }
                .disabled(!model.hasAudio).accessibilityAddTraits(model.matchVolume ? .isSelected : [])
                .help("Iguala el volumen de la escucha para comparar sin que gane el que suena más fuerte. Al exportar no se aplica.")
                if model.matchVolume {
                    if model.matcher.busy { Spinner().accessibilityLabel("Calculando el volumen") }
                    if let t = model.current, let e = t.engineID {
                        Text("\(now == .off ? "Sin compresor" : c.model.title): \((model.matcher.trim[e] ?? 0).text()) dB para comparar")
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft).lineLimit(2).help("Solo cambia la escucha: al exportar no se aplica.")
                    }
                }
            }
        }
    }
}
