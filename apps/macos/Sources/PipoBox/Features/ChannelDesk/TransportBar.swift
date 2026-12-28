import SwiftUI

/// Flota sobre las ondas: es la única superficie de vidrio propia.
struct TransportBar: View {
    @Environment(DeskModel.self) var model
    @State private var width = 0.0
    var body: some View {
        VStack(spacing: 10) {
            if let t = model.hearing {
                HStack(spacing: 10) {
                    Image(systemName: "headphones").accessibilityHidden(true)
                    Text("Oyendo solo: \(t.title)").fontWeight(.semibold)
                    Spacer()
                    Button("Salir") { model.hearing = nil }.help("Escape")
                }.foregroundStyle(Color.goldInk)
            }
            if model.audition {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.badge.exclamationmark").accessibilityHidden(true)
                    Text("Oyendo la propuesta, sin aplicar").fontWeight(.semibold)
                    Spacer()
                    Button("Salir") { model.audition = false }
                }.foregroundStyle(Color.proposal)
            }
            // Decide por el ancho: ViewThatFits medía las dos versiones completas en cada cambio.
            row(times: !model.classic && width > (model.layout == .all ? 1090 : 990)).onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            if model.classic { ClassicBar(wide: width > 610) }
            Meter(head: model.head)
        }
        .buttonStyle(QuietButtonStyle()).padding(.horizontal, 18).padding(.vertical, 12).glassPanel(24)
    }
    private func row(times: Bool) -> some View {
        HStack(spacing: 12) {
            Button("Al inicio") { model.rewind() }.fixedSize()
            PlayButton(head: model.head)
            Clock(head: model.head)
            if times { RangeTimes() }
            Spacer(minLength: 0)
            Segments(label: "Escuchar", items: DeskModel.Listen.allCases, title: \.rawValue, value: model.two(\.listen)).fixedSize()
            HStack(spacing: 6) {
                Button("Alejar") { model.zoom(by: 0.5) }.disabled(model.zoom <= DeskModel.minZoom).help("R"); Button("Acercar") { model.zoom(by: 2) }.help("T")
                Button { model.zoomTool.toggle() } label: {
                    Image(systemName: "plus.magnifyingglass").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 28)
                        .foregroundStyle(model.zoomTool ? Color.onGold : .primary).background(model.zoomTool ? Color.gold : .wash(0.12), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).help("Lupa (Z): arrastrá sobre la onda para acercar ese tramo").accessibilityLabel("Lupa").accessibilityAddTraits(model.zoomTool ? .isSelected : [])
            }.fixedSize()
            if model.layout == .all {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Alto de canal").font(.system(size: 11)).foregroundStyle(Color.soft)
                    Slider(value: model.two(\.rowHeight), in: DeskModel.heights).controlSize(.small).labelsHidden().accessibilityLabel("Alto de canal")
                }.frame(width: 90)
            }
        }
    }
}

private struct RangeTimes: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let r = model.range?.span
        HStack(spacing: 14) { stat("Inicio", r?.lowerBound); stat("Fin", r?.upperBound); stat("Duración", r.map { $0.upperBound - $0.lowerBound }) }
    }
    private func stat(_ t: String, _ v: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.system(size: 11)).foregroundStyle(Color.soft)
            Text(v?.clock ?? "–").monospacedDigit()
        }.frame(width: 62, alignment: .leading)
    }
}

private struct PlayButton: View {
    @Environment(DeskModel.self) var model
    let head: Playhead
    var body: some View {
        Button { model.togglePlay() } label: { Text(head.playing ? "Pausar" : "Reproducir").frame(width: 76) }
            .buttonStyle(GoldButtonStyle()).help("Barra espaciadora")
    }
}
private struct Clock: View {
    let head: Playhead
    var body: some View {
        // Tamaño fijo: que corra el tiempo no obliga a medir de nuevo toda la ventana.
        let t = head.time.clock
        Text(t).font(.system(size: 32, weight: .medium)).monospacedDigit().lineLimit(1).fixedSize().frame(width: max(146, Double(t.count) * 18.5), height: 38)
    }
}

private struct Meter: View {
    @Environment(DeskModel.self) var model
    let head: Playhead
    var body: some View {
        // Con audios propios manda el motor; el ejemplo estima con la onda.
        let l = model.hasAudio ? model.meter.db : model.level(at: head.time), over = model.hasAudio && model.meter.over
        Canvas { g, size in
            let w = size.width - 86, bar = CGRect(x: 0, y: 0, width: w, height: 8)
            g.fill(Capsule().path(in: bar), with: .color(.inset(0.55)))
            g.fill(Capsule().path(in: CGRect(x: 0, y: 0, width: w * ((l + 60) / 60).clamped(0, 1), height: 8)), with: .color(l > 0 ? .mute : .meter))
            g.draw(Text(l < -60 ? "−∞ dB" : l.text() + " dB").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(over || l > 0 ? Color.alert : .text), at: CGPoint(x: size.width, y: 5), anchor: .trailing)
            if over { g.draw(Text("Pasó de 0 dB").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.alert), at: CGPoint(x: size.width, y: 19), anchor: .trailing) }
        }
        .frame(height: 25).background(MeterScale().equatable())
        .contentShape(Rectangle()).onTapGesture { model.meter.over = false }
        .accessibilityElement(children: .ignore).accessibilityLabel("Nivel").accessibilityValue(l.text() + " dB" + (over ? ", la mezcla pasó de 0 dB" : ""))
        .onChange(of: over) { if over { AccessibilityNotification.Announcement("La mezcla pasó de 0 dB").post() } }
    }
}

/// Números fijos: se dibujan una sola vez.
private struct MeterScale: View, Equatable {
    @Environment(\.colorScheme) private var scheme // al cambiar de tema se redibuja
    static func == (a: Self, b: Self) -> Bool { true }
    var body: some View {
        let _ = scheme
        return Canvas { g, size in
            for i in 0..<11 {
                g.draw(Text((Double(i) * 6 - 60).text(0)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft),
                       at: CGPoint(x: (size.width - 86) * Double(i) / 10, y: 18), anchor: i == 0 ? .leading : i == 10 ? .trailing : .center)
            }
        }
    }
}
