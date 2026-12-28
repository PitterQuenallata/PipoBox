import SwiftUI

/// Alinear tiempos: analizar y acomodar, y revisar lo que quedó en duda.
struct AlignTool: View {
    @Environment(DeskModel.self) var model
    @State private var more = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            note("Acomoda las entradas y los tiempos siguiendo a un canal guía. No cambia el tono, y ante la duda no mueve.")
            GuidePickers()
            SliderRow(label: "Cuánto corrige", range: 0...100, step: 1, unit: " %", value: model.bind(\.voices.align))
            DisclosureGroup("Ajustes finos", isExpanded: $more) {
                VStack(spacing: 10) {
                    SliderRow(label: "Estirar como máximo", range: 1...2, step: 0.05, unit: " veces", value: model.bind(\.voices.alignStretch))
                    note("Solo lo sostenido: ataques, consonantes y respiraciones no se estiran.").font(.system(size: 11))
                    SliderRow(label: "Buscar hasta", range: 200...2000, step: 50, unit: " ms", value: model.bind(\.voices.alignSearch))
                    SliderRow(label: "Exigencia", range: 0...100, step: 5, unit: " %", value: model.bind(\.voices.alignStrict))
                    note("Cuánta seguridad pide para mover. Más alta: mueve menos y pregunta más.").font(.system(size: 11))
                }.padding(.top, 8)
            }
            if model.tracks.contains(where: { $0.oldAlign && $0.chain.on.contains(.align) }) {
                note("Esta sesión suena alineada como antes. Al analizar pasa a frases que se pueden corregir.")
            }
            if model.guideChanged { warning("La guía cambió desde el análisis. Volvé a analizar: lo corregido a mano se respeta.") }
            if model.alignable.isEmpty { Text(model.hasGuide && model.count > 1 ? "Elegí un canal que no sea la guía" : "Elegí 2 canales o más").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.goldInk) }
            if let j = model.align_.job {
                HStack(spacing: 8) {
                    Spinner(); Text("Analizando \(min(j.done + 1, j.total)) de \(j.total)").monospacedDigit()
                    Spacer()
                    Button("Cancelar") { model.cancelAnalysis() }
                }
                ProgressView(value: Double(j.done), total: Double(max(1, j.total))).accessibilityLabel("Avance del análisis")
            } else {
                Button("Analizar y acomodar") { model.analyzeAlign() }.buttonStyle(GoldButtonStyle(wide: true)).disabled(model.alignable.isEmpty)
            }
            results
            if let q = model.pickedPhrase, model.alignTrack != nil { PhraseInspector(phrase: q) }
        }
    }
    @ViewBuilder private var results: some View {
        let done = model.chosen.filter { $0.phrasing != nil }
        if !done.isEmpty {
            Divider()
            Text(model.alignSummary(of: done)).font(.system(size: 15, weight: .semibold)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            if let s = model.align_.summary, s.hasPrefix("Listo") { note(s) }
            let left = model.pendingList(Set(done.map(\.id))).count
            Button { model.startReview() } label: {
                Label(left == 0 ? "Nada por revisar" : "Revisar \(left)", systemImage: left == 0 ? "checkmark.circle" : "play.circle.fill").font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 34)
            }.buttonStyle(GoldButtonStyle(wide: true)).disabled(left == 0 || model.align_.job != nil).help("Recorre una por una lo dudoso, lo que no coincide y lo que falta (N y ⇧N)")
            let minor = model.alignCounts(done).minor
            if minor > 0 {
                note("«Revisar» junta las dudosas seguidas y no pide \(minor == 1 ? "1 menor" : "\(minor) menores") (respiraciones, ruidos o donde el grupo calla).").font(.system(size: 11))
                Toggle("Revisar también las menores", isOn: Binding { model.align_.allItems } set: { model.align_.allItems = $0 }).font(.system(size: 11))
            }
            if done.count > 1 {
                LazyVStack(spacing: 2) {
                    ForEach(done) { t in
                        let pending = model.pendingList([t.id]).count
                        Button { model.selected = [t.id]; model.layout = .one } label: {
                            HStack {
                                Text(t.name).lineLimit(1)
                                Spacer()
                                Image(systemName: pending == 0 ? "checkmark" : "questionmark.circle").foregroundStyle(pending == 0 ? Color.meter : .goldInk).accessibilityHidden(true)
                                Text(pending == 0 ? "lista" : "quedan \(pending)").monospacedDigit().foregroundStyle(Color.soft).frame(width: 66, alignment: .trailing)
                            }.frame(height: 24).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Ver sus frases")
                    }
                }
            }
            if model.layout == .all { Button("Ver las frases sobre la onda") { model.show(.one) } }
        }
    }
    private func note(_ t: String) -> some View { Text(t).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
    private func warning(_ t: String) -> some View {
        Label(t, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.alert).fixedSize(horizontal: false, vertical: true)
    }
}

/// Una guía si los elegidos son de un grupo; una por grupo si son de varios.
private struct GuidePickers: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let present = Set(model.chosen.map(\.group)), groups = model.groups.filter { present.contains($0.id) }
        if present.count < 2 {
            let own = groups.first.flatMap { model.groupGuide($0.id) }
            Picker("Canal guía", selection: Binding { own?.id ?? (model.hasGuide ? model.guide : -1) } set: { v in if let g = groups.first, own != nil { model.setGroupGuide(g.id, v) } else { model.setGuide(v) } }) {
                if own == nil, !model.hasGuide { Text("Elegí una guía").tag(-1) }
                ForEach(model.tracks) { Text($0.name).tag($0.id) }
            }.disabled(model.count < 2)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Guía de cada grupo").fontWeight(.semibold)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(groups) { g in
                        GridRow {
                            name(g.name, g.color)
                            Picker("Guía de \(g.name)", selection: Binding { model.groupGuide(g.id)?.id ?? -1 } set: { model.setGroupGuide(g.id, $0 < 0 ? nil : $0) }) {
                                Text("La general").tag(-1)
                                Divider()
                                ForEach(model.tracks.filter { $0.group == g.id }) { Text($0.name).tag($0.id) }
                                Divider()
                                ForEach(model.tracks.filter { $0.group != g.id }) { Text($0.name).tag($0.id) }
                            }.labelsHidden()
                        }
                    }
                    GridRow {
                        name("General", nil)
                        Picker("Guía general", selection: Binding { model.hasGuide ? model.guide : -1 } set: { model.setGuide($0) }) {
                            if !model.hasGuide { Text("Elegí una guía").tag(-1) }
                            ForEach(model.tracks) { Text($0.name).tag($0.id) }
                        }.labelsHidden()
                    }
                }
                if let s = model.align_.suggestion { suggestion(s) }
                else {
                    HStack(spacing: 8) {
                        Button("Sugerir guías") { model.suggestGuides() }.help("De cada grupo, la voz que más coincide con la mayoría. Solo propone")
                        if model.align_.suggesting { Spinner() }
                    }
                }
                Toggle("Alinear las guías entre sí", isOn: Binding { model.alignGuides } set: { model.setAlignGuides($0) })
                    .help("Las guías de grupo se acomodan primero, siguiendo a la general")
            }
        }
    }
    private func name(_ t: String, _ c: Color?) -> some View {
        HStack(spacing: 6) { RoundedRectangle(cornerRadius: 2).fill(c ?? .clear).frame(width: 4, height: 14); Text(t).lineLimit(1) }.frame(width: 92, alignment: .leading)
    }
    private func suggestion(_ s: [Int: Int]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sugerencia").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.goldInk)
            ForEach(model.groups.filter { s[$0.id] != nil }) { g in
                Text("\(g.name): \(model.tracks.first { $0.id == s[g.id] }?.name ?? "")").font(.system(size: 12)).lineLimit(1)
            }
            HStack {
                Button("Usar estas") { model.setGroupGuides(s.mapValues { $0 }); model.align_.suggestion = nil }.buttonStyle(GoldButtonStyle())
                Button("No") { model.align_.suggestion = nil }
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.wash(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// La frase elegida sobre la onda.
private struct PhraseInspector: View {
    @Environment(DeskModel.self) var model
    let phrase: Phrase
    var body: some View {
        if let s = model.align_.pick {
            let look = PhraseLook.of(phrase), shift = (phrase.at.start - (phrase.own ? phrase.src.lowerBound : phrase.proposed?.start ?? phrase.at.start)) * 1000
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: look.icon).foregroundStyle(Color(nsColor: look.color)).accessibilityHidden(true)
                    Text(look.name).fontWeight(.semibold)
                    Spacer()
                    if phrase.own { Text(abs(shift) < 0.5 ? "sin mover" : (shift > 0 ? "+" : "") + shift.text(0) + " ms").monospacedDigit().foregroundStyle(Color.soft) }
                }
                if let f = phrase.fill {
                    SliderRow(label: "Volumen del relleno", range: -18...6, step: 0.5, unit: " dB", value: value(f.gain, "vol") { $0.gain = $1 })
                    SliderRow(label: "Corrimiento", range: -60...60, step: 1, unit: " ms", value: value(f.shift, "corr") { $0.shift = $1 })
                    SliderRow(label: "Fundido de entrada", range: 0...300, step: 5, unit: " ms", value: value(f.fadeIn, "fin") { $0.fadeIn = $1 })
                    SliderRow(label: "Fundido de salida", range: 0...300, step: 5, unit: " ms", value: value(f.fadeOut, "fout") { $0.fadeOut = $1 })
                }
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    if phrase.own || phrase.fill != nil {
                        GridRow {
                            button("Dejar como estaba") { model.keepOriginal(s) }
                            button("Lo propuesto") { model.restoreProposed(s) }.disabled(phrase.proposed == nil)
                        }
                    }
                    GridRow {
                        if phrase.state == .missing { button("Rellenar…") { model.visit(s); model.findFill(s) } } else { button(phrase.muted ? "Volver a sonar" : "Silenciar") { model.toggleMute(s) } }
                        button("Volver a intentar") { model.retry(s) }.disabled(model.current.flatMap { model.target($0) } == nil)
                    }
                    if phrase.own {
                        GridRow {
                            button("Dividir  B") { model.splitAtCursor() }
                            button("Unir con la siguiente") { model.joinNext(s) }
                        }
                    }
                }
                if phrase.own { Toggle("No mover nunca", isOn: Binding { phrase.pinned } set: { _ in model.togglePin(s) }) }
                Text("Arrastrar mueve (⌘ sin imán, Shift empuja); doble clic agrega un punto; ⌥ ← → corre 5 ms.").font(.system(size: 11)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func button(_ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Text(t).font(.system(size: 12)).frame(maxWidth: .infinity) } }
    private func value(_ now: Double, _ key: String, _ set: @escaping (inout Phrase.Fill, Double) -> Void) -> Binding<Double> {
        Binding { now } set: { v in if let s = model.align_.pick { model.editFill(s, "\(key)\(s.phrase)") { set(&$0, v) } } }
    }
}
