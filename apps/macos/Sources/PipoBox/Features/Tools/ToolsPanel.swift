import SwiftUI

struct ToolsPanel: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        VStack(spacing: 0) {
            if model.count == 0 {
                Text("Primero agregá tus audios.").foregroundStyle(Color.soft).padding(16)
                Spacer()
            } else {
                HStack(spacing: 12) {
                    Text("Procesos").foregroundStyle(Color.soft)
                    Segments(label: "Procesos", items: DeskModel.Workspace.allCases, title: \.title, value: model.two(\.workspace))
                }.padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(model.workspace == .classic ? Tool.classic : Tool.voices) { ToolSection(tool: $0); Divider() }
                        }
                    }
                    // Al elegir una edición, lo justo para que se vea su detalle.
                    .onChange(of: model.chosenEdits) { if !model.chosenEdits.isEmpty { DispatchQueue.main.async { proxy.scrollTo("inspector") } } }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(QuietButtonStyle())
    }
}

private struct ToolSection: View {
    @Environment(DeskModel.self) var model
    let tool: Tool
    var body: some View {
        let open = model.openTool == tool, on = model.chain.on.contains(tool)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Toggle("Activar \(tool.title)", isOn: Binding { on } set: { _ in model.toggle(tool) }).toggleStyle(.checkbox).labelsHidden()
                    .disabled(!on && !model.enough(tool))
                Button { model.openTool = open ? nil : tool } label: {
                    HStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(tool.title).font(.system(size: 15, weight: .semibold))
                            Text(tool.english).font(.system(size: 10)).foregroundStyle(Color.faint(0.75))
                        }.lineLimit(1).fixedSize()
                        Spacer(minLength: 2)
                        Text(on ? summary : "Apagado").foregroundStyle(Color.soft).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.soft).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                    }.frame(height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(open ? "Abierto" : "Cerrado")
                if Tool.removable.contains(tool) { headphones }
            }.padding(.horizontal, 16)
            if open { content.padding(.horizontal, 16).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .background(open ? Color.wash(0.04) : .clear)
    }
    private var headphones: some View {
        let on = model.hearing == tool
        return Button { model.hear(tool) } label: {
            Image(systemName: "headphones").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 26)
                .foregroundStyle(on ? Color.onGold : Color.soft)
                .background(on ? Color.gold : .wash(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!model.hasAudio).help("Oír solo lo que quita").accessibilityLabel("Oír solo lo que quita: \(tool.title)").accessibilityAddTraits(on ? .isSelected : [])
    }
    private var summary: String {
        let c = model.chain
        switch tool {
        case .silence: let n = model.editTrack?.edits.count ?? 0; return n == 0 ? "Sin ediciones" : n == 1 ? "1 edición" : "\(n) ediciones"
        case .amplify: return c.gain.text() + " dB"
        case .dynamics: return c.model == .off ? "Sin compresor" : !c.compressorActive ? "Sin ajustes" : c.model == .curve ? model.library.curve.first { $0.value == c.curve }?.name ?? "Editado" : c.model.rawValue
        case .equalizer: return model.library.eq.first { $0.value == c.eq }?.name ?? "Editado"
        case .levels: return c.voices.level.text() + " dB"
        case .ess: return c.voices.ess.text(0) + " %"
        case .pops: return c.voices.pops.text(0) + " %"
        case .declick: return c.voices.declick.text(0) + " %"
        case .bleed: return c.voices.bleed.text(0) + " %"
        case .align: return model.current?.phrasing != nil ? "Por frases" : c.voices.align.text(0) + " %"
        }
    }
    @ViewBuilder private var content: some View {
        switch tool {
        case .silence: SilenceTool()
        case .amplify: AmplifyTool()
        case .dynamics: DynamicsTool()
        case .equalizer: EqualizerTool()
        case .levels:
            voice("Deja todos los canales elegidos con el mismo volumen medio.") {
                needs(2)
                SliderRow(label: "Volumen medio", range: -30 ... -6, step: 0.5, unit: " dB", value: model.bind(\.voices.level)).disabled(!model.enough(tool))
                SliderRow(label: "Emparejar frases", range: 0...100, step: 1, unit: " %", value: model.bind(\.voices.ride))
                note("Además sube las frases flojas y baja las fuertes dentro de cada canal. En 0 no hace nada.").font(.system(size: 11))
            }
        case .ess:
            voice("Suaviza las S y las CH que lastiman.") {
                SliderRow(label: "Cuánto suaviza", range: 0...100, step: 1, unit: " %", value: model.bind(\.voices.ess))
                SliderRow(label: "Desde qué frecuencia", range: 3000...12000, step: 100, unit: " Hz", value: model.bind(\.voices.essFrom))
                removed("ese", "eses")
            }
        case .pops:
            voice("Baja los golpes de aire de la P y la B.") {
                SliderRow(label: "Cuánto baja", range: 0...100, step: 1, unit: " %", value: model.bind(\.voices.pops))
                removed("golpe", "golpes")
            }
        case .declick:
            voice("Repara chasquidos y clics sueltos. Con más sensibilidad encuentra los más chicos.") {
                SliderRow(label: "Sensibilidad", range: 1...100, step: 1, unit: " %", value: model.bind(\.voices.declick))
                let r = model.results(.declick)
                if on, !r.isEmpty {
                    let n = r.reduce(0) { $0 + $1.clicks }
                    result((n == 0 ? nothing : n == 1 ? "1 clic reparado" : "\(n) clics reparados") + (r.count > 1 && n > 0 ? " en \(r.count) canales" : ""))
                }
                legend
            }
        case .bleed:
            voice("Quita lo que se coló de otro canal, por los auriculares o por el aire. Conviene escuchar el resultado antes de exportar; para comparar, destildá la casilla.") {
                Picker("Canal que se cuela", selection: Binding { model.bleedName == nil ? -1 : model.bleedFrom } set: { model.setBleed($0) }) {
                    if model.bleedName == nil { Text("Elegí un canal").tag(-1) }
                    ForEach(model.tracks) { Text($0.name).tag($0.id) }
                }
                SliderRow(label: "Cuánto quita", range: 0...100, step: 1, unit: " %", value: model.bind(\.voices.bleed))
                let r = model.results(.bleed).map(\.removed)
                if on, let lo = r.min(), let hi = r.max() {
                    result(hi < 0.05 ? nothing
                           : r.count == 1 || hi - lo < 0.1 ? "En las pausas se quitaron \(hi.text()) dB" : "En las pausas se quitaron de \(lo.text()) a \(hi.text()) dB")
                }
                if let n = model.bleedName, model.selected.contains(model.bleedFrom) { note("\(n) es el canal que se cuela: queda como está.") }
                legend
            }
        case .align: AlignTool()
        }
    }
    private var nothing: String { "No encontró nada que quitar con este ajuste" }
    @ViewBuilder private func needs(_ n: Int) -> some View {
        if !model.enough(tool) { Text("Elegí \(n) canales o más").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.goldInk) }
    }
    /// Con dato real del motor: cuántas zonas y cuánto bajan.
    @ViewBuilder private func removed(_ one: String, _ many: String) -> some View {
        if on, model.hasAudio {
            if let s = model.removedSummary(tool) {
                result(s.zones == 0 ? nothing : "Bajó \(s.zones == 1 ? "1 \(one)" : "\(s.zones) \(many)"), hasta −\(s.db.text()) dB" + (model.chosen.count > 1 ? " en \(model.chosen.count) canales" : ""))
            } else { note("Calculando…") }
            legend
        }
    }
    @ViewBuilder private var legend: some View {
        if on, model.hasAudio { note("En rojo sobre la onda, lo que quita. Las marcas de arriba señalan cada vez: clic para ir ahí.").font(.system(size: 11)) }
    }
    private var on: Bool { model.chain.on.contains(tool) }
    private func note(_ t: String) -> some View { Text(t).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
    private func result(_ t: String) -> some View { Text(t).font(.system(size: 15, weight: .semibold)).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
    private func voice<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { Text(t).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true); c() }
    }
}

// MARK: Presets

/// Presets guardables de una herramienta (agregar y borrar).
struct PresetBar<V: Codable & Equatable>: View {
    @Environment(DeskModel.self) var model
    let store: WritableKeyPath<PresetLibrary, [Preset<V>]>, value: WritableKeyPath<Chain, V>, tool: Tool
    @State private var open = false
    @State private var name = ""
    var body: some View {
        let items = model.library[keyPath: store], now = items.first { $0.value == model.chain[keyPath: value] }?.name
        Button { open.toggle() } label: {
            HStack {
                Text("Presets").foregroundStyle(Color.soft); Spacer(); Text(now ?? (model.chain[keyPath: value] == Chain()[keyPath: value] && tool == .dynamics ? "Sin ajustes" : "Editado")).fontWeight(.semibold).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.soft).accessibilityHidden(true)
            }.padding(.horizontal, 12).frame(height: 32).background(Color.inset(), in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(items, id: \.name) { p in
                            PresetRow(name: p.name, on: p.name == now) { model.edit { $0[keyPath: value] = p.value; $0.on.insert(tool) }; open = false }
                        }
                    }
                }.frame(maxHeight: 260)
                HStack {
                    TextField("Nombre", text: $name).textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let n = name.trimmingCharacters(in: .whitespaces), v = model.chain[keyPath: value]
                        model.editLibrary { $0[keyPath: store].removeAll { $0.name == n || $0.value == v }; $0[keyPath: store].insert(Preset(name: n, value: v), at: 0) }
                        name = ""
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Del") { model.editLibrary { $0[keyPath: store].removeAll { $0.name == now } } }.disabled(now == nil)
                }
            }.buttonStyle(QuietButtonStyle()).padding(12).frame(width: 320)
        }
    }
}

private struct PresetRow: View {
    let name: String, on: Bool, pick: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: pick) {
            Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 28)
                .foregroundStyle(on ? Color.onGold : .primary)
                .background(on ? Color.gold : hover ? .wash(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct GeneralPresets: View {
    @Environment(DeskModel.self) var model
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Presets generales").font(.headline)
            Text("Guardan todas las herramientas juntas.").foregroundStyle(Color.soft)
            ForEach(model.library.general, id: \.name) { p in
                HStack(spacing: 4) {
                    PresetRow(name: p.name, on: p.value == model.chain) { model.edit { $0 = p.value; $0.autoSilence = false } } // los presets traen perillas, no ediciones
                    Button("Borrar") { model.editLibrary { $0.general.removeAll { $0.name == p.name } } }.buttonStyle(.borderless).accessibilityLabel("Borrar \(p.name)")
                }
            }
            Divider()
            TextField("Nombre, por ejemplo: Voces de coro", text: $name).textFieldStyle(.roundedBorder)
            Button("Guardar el flujo actual") {
                let n = name.trimmingCharacters(in: .whitespaces), c = model.chain
                model.editLibrary { $0.general.removeAll { $0.name == n }; $0.general.append(Preset(name: n, value: c)) }; name = ""
            }.buttonStyle(GoldButtonStyle(wide: true)).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }.padding(16).frame(width: 320)
    }
}
