import SwiftUI

/// Silencio: dos maneras de proponer (silencios y respiraciones) y, debajo, lo que ya se editó.
struct SilenceTool: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = model.range, !model.dragging { SelectionLine(selection: r) }
            Segments(label: "Qué editar", items: DeskModel.SilenceTab.allCases, title: \.rawValue, value: model.two(\.silenceTab))
            ProposalBox(kind: model.tabKind) // arriba de las perillas: se ve sin desplazar
            if model.silenceTab == .silences { SilenceKnobs() } else { BreathKnobs() }
            Divider()
            EditList()
        }
    }
}

private func note(_ t: String) -> some View { Text(t).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }

/// La selección de la onda, con lo que se puede hacer.
private struct SelectionLine: View {
    @Environment(DeskModel.self) var model
    let selection: TimeSelection
    var body: some View {
        let n = model.selected.count
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.tracks.first { $0.id == selection.track }?.name ?? "").foregroundStyle(Color.soft).lineLimit(1)
                Spacer()
                Text("\(selection.span.lowerBound.clock) a \(selection.span.upperBound.clock)").fontWeight(.semibold).monospacedDigit().fixedSize()
            }
            HStack(spacing: 8) {
                Button("Silenciar") { model.silenceRange(in: [selection.track]) }
                if n > 1 { Button("En los \(n) elegidos") { model.silenceRange(in: model.selected) } }
            }
        }
        .padding(10).background(Color.wash(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct QuickRow<R>: View {
    let items: [(name: String, rule: R)], on: (R) -> Bool, pick: (R) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text("Ajuste rápido").foregroundStyle(Color.soft); Spacer()
            ForEach(items, id: \.name) { q in
                let lit = on(q.rule)
                Button { pick(q.rule) } label: {
                    Text(q.name).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 11).frame(height: 24)
                        .foregroundStyle(lit ? Color.onGold : .primary).background(lit ? Color.gold : .wash(0.12), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
    }
}

/// Una perilla de la regla, con su valor de fábrica para el doble clic.
private struct RuleKnob: View {
    @Environment(DeskModel.self) var model
    let label: String, path: WritableKeyPath<Chain, Double>, range: ClosedRange<Double>, step: Double, unit: String
    var size: CGFloat = 42, log = false
    var body: some View {
        Knob(label: label, range: range, step: step, unit: unit, initial: Chain()[keyPath: path], size: size, log: log, value: model.bind(path)).frame(maxWidth: .infinity)
    }
}

private struct SilenceKnobs: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let now = model.chain.silence
        PresetBar(store: \.silence, value: \.silence, tool: .silence)
        QuickRow(items: SilenceRule.quick, on: { now.matches($0) }) { q in model.tune(\Chain.silence) { $0.silence.apply(q) } }
        HStack(spacing: 0) {
            RuleKnob(label: "Umbral", path: \.silence.below, range: -80...0, step: 1, unit: " dB", size: 56)
            RuleKnob(label: "Duración mínima", path: \.silence.longerThan, range: 10...5000, step: 10, unit: " ms", size: 56, log: true)
            RuleKnob(label: "Profundidad", path: \.silence.depth, range: -80...0, step: 1, unit: " dB", size: 56)
        }
        HStack(spacing: 0) {
            RuleKnob(label: "Fundido de entrada", path: \.silence.fadeIn, range: 0...500, step: 1, unit: " ms")
            RuleKnob(label: "Fundido de salida", path: \.silence.fadeOut, range: 0...500, step: 1, unit: " ms")
        }
        HStack(spacing: 0) {
            RuleKnob(label: "Margen antes", path: \.silence.before, range: 0...500, step: 5, unit: " ms")
            RuleKnob(label: "Margen después", path: \.silence.after, range: 0...500, step: 5, unit: " ms")
        }
        note(now.depth <= -80 ? "Profundidad −80 dB: silencio absoluto." : "Lo callado baja \((-now.depth).text(0)) dB.").font(.system(size: 11))
    }
}

private struct BreathKnobs: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let now = model.chain.breath
        PresetBar(store: \.breath, value: \.breath, tool: .silence)
        QuickRow(items: BreathRule.quick, on: { now.matches($0) }) { q in model.tune(\Chain.breath) { $0.breath.apply(q) } }
        HStack(spacing: 0) {
            RuleKnob(label: "Sensibilidad", path: \.breath.sensitivity, range: 0...100, step: 1, unit: " %", size: 50)
            RuleKnob(label: "Duración mínima", path: \.breath.minLength, range: 60...1500, step: 10, unit: " ms", size: 50, log: true)
            RuleKnob(label: "Duración máxima", path: \.breath.maxLength, range: 60...1500, step: 10, unit: " ms", size: 50, log: true)
        }
        HStack(spacing: 0) {
            RuleKnob(label: "Profundidad", path: \.breath.depth, range: -80...0, step: 1, unit: " dB", size: 50)
            RuleKnob(label: "Nivel mínimo", path: \.breath.minLevel, range: -80...0, step: 1, unit: " dB", size: 50)
            RuleKnob(label: "Nivel máximo", path: \.breath.maxLevel, range: -80...0, step: 1, unit: " dB", size: 50)
        }
        HStack(spacing: 0) {
            RuleKnob(label: "Fundido de entrada", path: \.breath.fadeIn, range: 0...500, step: 1, unit: " ms")
            RuleKnob(label: "Fundido de salida", path: \.breath.fadeOut, range: 0...500, step: 1, unit: " ms")
        }
        HStack(spacing: 0) {
            RuleKnob(label: "Margen antes", path: \.breath.before, range: -200...200, step: 5, unit: " ms")
            RuleKnob(label: "Margen después", path: \.breath.after, range: -200...200, step: 5, unit: " ms")
        }
        note("Margen positivo: respeta la voz. Negativo: agranda la edición.").font(.system(size: 11))
    }
}

/// Analizar, ver cuánto cambiaría y aplicar.
private struct ProposalBox: View {
    @Environment(DeskModel.self) var model
    let kind: Edit.Kind
    var body: some View {
        let p = model.plan(kind), chosen = model.chosen
        let looked = chosen.filter { model.analyzed[kind]?.contains($0.id) == true }.count
        VStack(alignment: .leading, spacing: 10) {
            if let a = model.analysis, kind == .breath {
                HStack(spacing: 8) { Spinner(); Text("Analizando, \(a.done) de \(a.total)").monospacedDigit().foregroundStyle(Color.soft) }
            }
            if model.stale { note("El audio cambió al alinear o arreglar: conviene analizar de nuevo.").foregroundStyle(Color.goldInk) }
            HStack(spacing: 8) {
                if p.channels == 0 && looked == 0 {
                    Button("Analizar") { model.analyze(kind) }.buttonStyle(GoldButtonStyle(wide: true)).disabled(model.analysis != nil)
                } else {
                    Button("Analizar") { model.analyze(kind) }.disabled(model.analysis != nil)
                    Button(p.channels == 0 ? "Aplicado" : p.new == 0 && p.replaced > 0 ? "Aplicar: quitar \(p.replaced)" : "Aplicar \(p.new)") { model.apply(kind) }
                        .buttonStyle(GoldButtonStyle(wide: true)).disabled(p.channels == 0 || p.new + p.replaced == 0)
                }
            }
            if p.channels > 0 {
                Text(summary(p)).font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if p.new == 0 && p.replaced == 0 {
                    note(kind == .breath && model.foundNone ? "No encontré respiraciones claras. Puede que ya estén recortadas o que el fondo tenga mucho ruido." : "Nada que cambiar con este ajuste.")
                } else { note("Punteado sobre la onda. Clic en una para descartarla o recuperarla.").font(.system(size: 11)) }
            }
            if looked > 0 && looked < chosen.count { note("Faltan analizar \(chosen.count - looked) canales elegidos.").font(.system(size: 11)) }
            Toggle("Oír propuesta", isOn: model.two(\.audition)).toggleStyle(.switch).controlSize(.mini)
                .help("Hace sonar la propuesta antes de aplicarla. Lo no aplicado nunca se exporta.")
        }
    }
    private func summary(_ p: (channels: Int, new: Int, replaced: Int)) -> String {
        let new = p.new == 1 ? "Se crea 1 edición" : "Se crean \(p.new) ediciones"
        let old = p.replaced == 0 ? "" : p.replaced == 1 ? " y reemplaza 1" : " y se reemplazan \(p.replaced)"
        return new + old + (p.channels > 1 ? " en \(p.channels) canales." : ".")
    }
}

// MARK: Ediciones

private struct EditList: View {
    @Environment(DeskModel.self) var model
    private static let row = 26.0
    var body: some View {
        let t = model.editTrack, all = t.map { model.listed($0) } ?? [], total = t?.edits.count ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Ediciones").font(.system(size: 14, weight: .semibold))
                Text(t?.name ?? "").foregroundStyle(Color.soft).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Picker("Tipo", selection: model.two(\.editFilter)) {
                    Text("Todas").tag(Edit.Kind?.none)
                    ForEach(Edit.Kind.allCases, id: \.self) { Text($0.plural).tag(Edit.Kind?.some($0)) }
                }.labelsHidden().controlSize(.small).fixedSize()
            }
            if model.chosen.count > 1 { ChannelSummary() }
            if all.isEmpty {
                note(total > 0 ? "Ninguna de ese tipo." : "Todavía no hay. Analizá y aplicá, o seleccioná en la onda y pulsá Silenciar.").font(.system(size: 11))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(all) { e in EditRow(edit: e, on: model.chosenEdits.contains(e.id), track: t!.id).frame(height: Self.row).id(e.id) }
                        }
                    }
                    .frame(height: min(Double(all.count), 9) * Self.row)
                    .background(Color.inset(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onChange(of: model.chosenEdits) { if let id = model.anchor, model.chosenEdits.contains(id) { proxy.scrollTo(id) } }
                }
                Menu("Borrar por tipo") {
                    ForEach(Edit.Kind.allCases, id: \.self) { k in
                        let ids = model.editTargets, n = model.tracks.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.edits.filter { $0.kind == k }.count }
                        Button("Borrar \(k.plural.lowercased()) (\(n))" + (ids.count > 1 ? " en \(ids.count) canales" : "")) { model.deleteKind(k) }.disabled(n == 0)
                    }
                }.controlSize(.small).fixedSize()
            }
            if !model.picked.isEmpty { Inspector(edits: model.picked).id("inspector") }
        }
    }
}

private struct ChannelSummary: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let focus = model.editTrack?.id
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.chosen) { t in
                    Button { model.focusTrack = t.id; model.chosenEdits = [] } label: {
                        HStack(spacing: 6) {
                            Circle().fill(model.color(t)).frame(width: 7, height: 7)
                            Text(t.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(counts(t)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft).fixedSize()
                        }.padding(.horizontal, 8).frame(height: 22).background(t.id == focus ? Color.wash(0.12) : .clear).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .frame(height: min(Double(model.chosen.count), 4) * 22)
        .background(Color.inset(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    private func counts(_ t: Track) -> String {
        var n: [Edit.Kind: Int] = [:]
        for e in t.edits { n[e.kind, default: 0] += 1 }
        let parts = [(Edit.Kind.auto, "sil."), (.breath, "resp."), (.manual, "man.")].compactMap { k, s in n[k].map { "\($0) \(s)" } }
        return parts.isEmpty ? "sin ediciones" : parts.joined(separator: " · ")
    }
}

private struct EditRow: View {
    @Environment(DeskModel.self) var model
    let edit: Edit, on: Bool, track: Int
    var body: some View {
        let s = edit.shape
        HStack(spacing: 6) {
            Toggle("Activa", isOn: Binding { edit.on } set: { _ in model.toggleEdits([edit.id]) }).toggleStyle(.checkbox).labelsHidden().controlSize(.small)
            Button {
                let f = NSEvent.modifierFlags
                model.choose(edit.id, in: track, command: f.contains(.command), shift: f.contains(.shift))
                if f.isDisjoint(with: [.command, .shift]) { model.show(edit) }
            } label: {
                HStack(spacing: 6) {
                    Text(edit.kind.title).lineLimit(1).frame(width: 78, alignment: .leading)
                    Text(s.start.clock).monospacedDigit().fixedSize()
                    Spacer(minLength: 2)
                    Text(duration(s.end - s.start)).monospacedDigit().foregroundStyle(on ? Color.onGold : Color.soft).fixedSize()
                    Text(s.depth <= -80 ? "−∞ dB" : s.depth.text(0) + " dB").monospacedDigit().frame(width: 46, alignment: .trailing)
                    Image(systemName: "hand.point.up.left.fill").font(.system(size: 9)).opacity(edit.touched ? 1 : 0).help("Tocada a mano")
                        .accessibilityLabel(edit.touched ? "Tocada a mano" : "")
                }.frame(maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .font(.system(size: 12)).padding(.horizontal, 8).opacity(edit.on ? 1 : 0.5)
        .foregroundStyle(on ? Color.onGold : .primary).background(on ? Color.gold : .clear)
    }
    private func duration(_ s: Double) -> String { s < 1 ? "\(Int((s * 1000).rounded())) ms" : s.text(2) + " s" }
}

/// Las elegidas: sus perillas cambian todas juntas.
private struct Inspector: View {
    @Environment(DeskModel.self) var model
    let edits: [Edit]
    var body: some View {
        let first = edits[0], ids = Set(edits.map(\.id)), s = first.shape
        VStack(alignment: .leading, spacing: 10) {
            Text(edits.count == 1 ? "\(first.kind.title) en \(s.start.clock)" : "\(edits.count) ediciones elegidas").fontWeight(.semibold).monospacedDigit()
            HStack(spacing: 0) {
                knob("Fundido entrada", \.fadeIn, 0...500, " ms", ids)
                knob("Fundido salida", \.fadeOut, 0...500, " ms", ids)
                knob("Profundidad", \.depth, -80...0, " dB", ids)
            }
            if edits.count == 1 {
                HStack(spacing: 8) {
                    time("Inicio", s.start) { v in model.reshape(ids) { $0.start = min(v, $0.end - TimeMap.minSpan) } }
                    time("Fin", s.end) { v in model.reshape(ids) { $0.end = v } }
                }
            }
            HStack(spacing: 8) {
                Button("Oír antes y después") { model.audit(first) }
                Button("Borrar") { model.deleteEdits(ids) }
            }
            Button("Copiar a todas las de este tipo") { model.copyToKind(first) }.help("Fundidos y profundidad a todas las de tipo \(first.kind.title.lowercased())")
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.wash(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    private func knob(_ label: String, _ p: WritableKeyPath<Edit.Shape, Double>, _ range: ClosedRange<Double>, _ unit: String, _ ids: Set<Int>) -> some View {
        let now = edits[0].shape[keyPath: p]
        return Knob(label: label, range: range, step: 1, unit: unit, initial: edits[0].origin?[keyPath: p] ?? now, size: 40,
                    value: Binding { now } set: { v in model.reshape(ids, "perilla \(label) \(ids.hashValue)") { $0[keyPath: p] = v } }).frame(maxWidth: .infinity)
    }
    private func time(_ label: String, _ value: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Color.soft)
            TextField(label, value: Binding { value } set: { if abs($0 - value) >= 0.0005 { set($0) } }, format: .number.precision(.fractionLength(3)).grouping(.never))
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(maxWidth: 84)
            Text("s").foregroundStyle(Color.soft)
        }
    }
}
