import SwiftUI
import UniformTypeIdentifiers

struct ChannelDeskView: View {
    @Environment(DeskModel.self) var model
    @State private var showPresets = false

    var body: some View {
        VStack(spacing: 0) {
            if model.count == 0 { EmptyDesk() }
            else {
                TargetBar()
                Divider()
                if model.layout == .all { AllChannels() } else { OneChannel() }
            }
        }
        .background(Color.well)
        .overlay(alignment: .topTrailing) { if let d = model.daw, d.card { DawCard(daw: d).padding(.top, 52).padding(.trailing, 12) } }
        .inspector(isPresented: model.two(\.showTools)) { ToolsPanel().inspectorColumnWidth(min: 340, ideal: 372, max: 440) }
        .navigationTitle(model.title)
        .navigationSubtitle((model.isDemo ? "Ejemplo, " : "") + (model.count == 0 ? "Sin audios" : model.count == 1 ? "1 canal" : "\(model.count) canales"))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.railMini.toggle() } label: { Label("Canales", systemImage: "sidebar.leading") }.help("Minimizar o mostrar la barra de canales (⌘L)").disabled(model.count == 0)
            }
            ToolbarItem(placement: .navigation) { Button("Agregar audios") { model.importing = true }.help("Los primeros que agregues reemplazan al ejemplo") }
            ToolbarItem(placement: .principal) {
                Segments(label: "Vista", items: DeskModel.Layout.allCases, title: \.rawValue, value: Binding { model.layout } set: { model.show($0) }).disabled(model.count == 0)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Presets generales") { showPresets.toggle() }.disabled(model.count == 0).popover(isPresented: $showPresets, arrowEdge: .bottom) { GeneralPresets() }
                Button("Exportar") { model.startExport() }.disabled(!model.canExport).help(model.canExport ? "Exportar los canales (⌘E)" : "Agregá audios para exportar")
                Button("Arrastrar al DAW") { model.startDaw() }.disabled(!model.canExport || model.export != nil).help("Prepara los canales elegidos para arrastrarlos a tu DAW")
                Button { model.showHelp = true } label: { Label("Atajos", systemImage: "questionmark.circle") }.help("Atajos de teclado (?)")
                Button { model.showTools.toggle() } label: { Label("Herramientas", systemImage: "sidebar.trailing") }.help("Mostrar u ocultar las herramientas")
            }
        }
        .fileImporter(isPresented: model.two(\.importing), allowedContentTypes: [.audio], allowsMultipleSelection: true) {
            switch $0 { case .success(let u): model.add(u); case .failure(let e): model.message = e.localizedDescription }
        }
        .overlay { IncomingDrop(model: model) }
        .sheet(isPresented: model.two(\.showHelp)) { HelpSheet().environment(model) }
        .sheet(item: model.two(\.export)) { ExportSheet(export: $0).environment(model) }
        .onChange(of: model.dirty) { NSApp.windows.first { $0.styleMask.contains(.titled) && $0.sheetParent == nil }?.isDocumentEdited = model.dirty }
        .alert("Faltan audios", isPresented: Binding { model.askMissing } set: { model.askMissing = $0 }) {
            Button("Buscar carpeta…") { model.chooseMissingFolder() }
            Button("Seguir sin ellos", role: .cancel) {}
        } message: { Text(model.missingText) }
        .modifier(NewGroupAlert())
        .alert("PipoBox", isPresented: Binding { model.message != nil } set: { if !$0 { model.message = nil } }) { Button("Cerrar") {} } message: { Text(model.message ?? "") }
    }
}

/// La mesa sin audios.
private struct EmptyDesk: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform").font(.system(size: 44, weight: .light)).foregroundStyle(Color.goldInk).accessibilityHidden(true)
            Text("Agregá tus audios para empezar").font(.system(size: 22, weight: .semibold))
            Text("También podés arrastrarlos sobre la ventana.").foregroundStyle(Color.soft)
            HStack(spacing: 10) {
                Button("Agregar audios  ⌘O") { model.importing = true }.buttonStyle(GoldButtonStyle())
                Button("Abrir sesión  ⌘⇧O") { model.chooseSession() }.buttonStyle(QuietButtonStyle())
            }.padding(.top, 6)
        }
        .disabled(!model.free).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A qué canales llegan los cambios, y acceso rápido por grupo.
private struct TargetBar: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        HStack(spacing: 8) {
            Text("Se aplica a").foregroundStyle(Color.soft)
            Text(model.target).fontWeight(.semibold).padding(.trailing, 8)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.groups) { g in chip(g.id, g.name, g.hex) }
                    chip(ChannelGroup.none, "Sin grupo", ChannelGroup.noneHex)
                }
            }
            StatusText(activity: model.renderer.activity)
            Button("Grupos") { model.showGroups.toggle() }.buttonStyle(QuietButtonStyle()).help("Crear, nombrar, colorear y ordenar grupos")
                .popover(isPresented: model.two(\.showGroups), arrowEdge: .bottom) { GroupsPanel().environment(model) }
            if model.layout == .all { Segments(label: "Vista de onda", items: [false, true], title: { $0 ? "Clásica" : "Detallada" }, value: model.two(\.classic)).fixedSize().help("Vista de onda (⌘3)") } // en «Un canal» está en su selector
        }
        .lineLimit(1).padding(.horizontal, 14).frame(height: 44).background(Color.surface)
    }
    @ViewBuilder private func chip(_ id: Int, _ name: String, _ hex: UInt32) -> some View {
        let ids = model.members(id), on = !ids.isEmpty && ids == model.selected, color = Color(nsColor: Palette.group(hex))
        if !ids.isEmpty {
            Button { model.selected = ids } label: {
                Text(name).fontWeight(.medium).padding(.horizontal, 11).frame(height: 26)
                    .foregroundStyle(on ? Color.black : .primary)
                    .background(on ? Color(hex: hex) : color.opacity(0.14), in: Capsule()).overlay(Capsule().strokeBorder(color.opacity(0.75)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            .contextMenu {
                if id != ChannelGroup.none {
                    Button("Pasar los elegidos a \(name)") { model.assign(model.selected, to: id) }
                    Button("Editar grupos…") { model.showGroups = true }
                    Button("Borrar grupo") { model.removeGroup(id) }
                }
            }
        }
    }
}

/// Avance de lo que se calcula. Está a la derecha: aparecer no mueve los botones; vacío no ocupa lugar.
private struct StatusText: View {
    let activity: Activity
    var body: some View {
        if let t = activity.text {
            HStack(spacing: 6) {
                if activity.busy { Spinner() }
                Text(t).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.soft)
            }.frame(width: 200, alignment: .trailing)
        }
    }
}

private let scaleWidth = 46.0

private struct AllChannels: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        ScrollView {
            // La regla va dentro del desplazamiento para medir lo mismo que las ondas.
            LazyVStack(spacing: 4, pinnedViews: .sectionHeaders) {
                Section { ForEach(model.tracks) { TrackRow(track: $0) } } header: { header }
            }.padding(.bottom, 4)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                OverviewBar().padding(.leading, model.rail + 4).padding(.trailing, scaleWidth + 4).background(Color.surface)
                TransportBar().padding(12)
            }.background(Color.well)
        }
    }
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Toggle("Elegir todos", isOn: Binding { model.selected.count == model.count } set: { _ in model.pickAll() })
                    .toggleStyle(.checkbox).labelsHidden(model.railMini).padding(.leading, model.railMini ? 9 : 12).frame(width: model.rail, alignment: .leading).clipped()
                    .overlay(alignment: .trailing) { RailHandle() }
                TimeRuler()
                TallButton().frame(width: scaleWidth)
            }.padding(.horizontal, 4).frame(height: 28).background(Color.surface)
            Divider()
        }
    }
}

private struct TrackRow: View {
    @Environment(DeskModel.self) var model
    let track: Track
    var body: some View {
        let on = model.selected.contains(track.id), h = model.rowHeight
        HStack(spacing: 0) {
            model.color(track).frame(width: 4)
            RowHead(model: model, id: track.id, name: track.name, on: on, mute: track.mute, solo: track.solo, compact: h < 46, peak: model.peak(track).text(), mini: model.railMini).equatable()
                .frame(width: model.rail - 4).frame(maxHeight: .infinity).background(on ? Color.raised : .surface)
                .contentShape(Rectangle()).onTapGesture { if model.railMini { model.pick(track.id) } }.help(model.railMini ? track.name : "")
                .overlay(alignment: .trailing) { RailHandle() }
            WaveLane(track: track).background(model.color(track).opacity(on ? 0.1 : 0.03))
            Group { if model.classic { ClassicScale() } else { DBScale(detailed: false, tall: model.tall).equatable() } }.frame(width: scaleWidth).background(Color.surface)
        }
        .frame(height: h).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).padding(.horizontal, 4)
        .contextMenu {
            Button("Ver solo este canal") { model.selected = [track.id]; model.layout = .one }
            GroupMenu(model: model, track: track)
            Divider()
            Button("Quitar canal") { model.remove(track.id) }
        }
        .onAppear { model.seen(track, true) }.onDisappear { model.seen(track, false) }
    }
}

/// Recibe valores sueltos para no rehacer sus controles cuando cambia otra cosa del canal.
private struct RowHead: View, @MainActor Equatable {
    let model: DeskModel, id: Int, name: String, on: Bool, mute: Bool, solo: Bool, compact: Bool, peak: String, mini: Bool
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.name == b.name && a.on == b.on && a.mute == b.mute && a.solo == b.solo && a.compact == b.compact && a.peak == b.peak && a.mini == b.mini
    }
    var body: some View {
        HStack(spacing: mini ? 4 : 6) {
            if !mini {
            Controls(model: model, id: id, name: name, on: on).equatable()
                .padding(.bottom, compact ? 0 : 15)
                .overlay(alignment: .bottomLeading) {
                    if !compact {
                        let hot = !peak.hasPrefix("−") && peak != "0.0"
                        Text("Pico \(peak) dB").font(.system(size: 11)).monospacedDigit().foregroundStyle(hot ? Color.alert : .soft).padding(.leading, 22)
                    }
                }
            }
            toggle("M", mute, .mute, "Silenciar \(name)") { $0.mute.toggle() }
            toggle("S", solo, .solo, "Escuchar solo \(name)") { $0.solo.toggle() }
        }.padding(.horizontal, mini ? 3 : 9)
    }
    private struct Controls: View, @MainActor Equatable {
        let model: DeskModel, id: Int, name: String, on: Bool
        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.name == b.name && a.on == b.on }
        var body: some View {
            HStack(spacing: 6) {
                Toggle("Elegir \(name)", isOn: Binding { on } set: { _ in model.pick(id) }).toggleStyle(.checkbox).labelsHidden()
                TextField("Nombre", text: Binding { name } set: { v in if v != name { model.update(id, "nombre\(id)") { $0.name = v } } })
                    .textFieldStyle(.plain).fontWeight(.semibold).help(name + ". ⌥ y arrastrar: llevarlo al DAW")
                    .overlay { NameDrag(model: model, id: id) }
            }
        }
    }
    private func toggle(_ t: String, _ on: Bool, _ c: Color, _ label: String, _ f: @escaping (inout Track) -> Void) -> some View {
        Button { model.update(id, nil, f) } label: {
            Text(t).fontWeight(.semibold).frame(width: mini ? 24 : 26, height: compact ? 22 : 26).foregroundStyle(on ? Color.black : .primary)
                .background(on ? c : .wash(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : []).help(label)
    }
}

/// Regla de dB: 0 arriba y abajo, −∞ en el centro. Las mismas líneas que la rejilla de la onda.
private struct DBScale: View, Equatable {
    let detailed: Bool, tall: Double
    @Environment(\.colorScheme) private var scheme
    static func == (a: Self, b: Self) -> Bool { a.detailed == b.detailed && a.tall == b.tall }
    var body: some View {
        let _ = scheme
        return Canvas { g, size in
            let mid = size.height / 2, amp = mid * WavePaint.fill(detailed) * tall
            func mark(_ t: String, _ y: Double) {
                g.fill(Path(CGRect(x: 0, y: y, width: 5, height: 1)), with: .color(.wash(0.4)))
                g.draw(Text(t).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft), at: CGPoint(x: 10, y: y.clamped(8, size.height - 8)), anchor: .leading)
            }
            mark("−∞", mid)
            for d in WavePaint.dbMarks(half: amp, limit: mid) {
                mark(d.text(0), mid - Preview.lin(d) * amp)
                if detailed { mark(d.text(0), mid + Preview.lin(d) * amp) }
            }
        }.accessibilityHidden(true)
    }
}

/// Zoom vertical: agranda las voces bajitas en pantalla, sin tocar el volumen.
private struct TallButton: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        Button { model.tall = model.tall >= DeskModel.maxTall ? 1 : model.tall * 2 } label: {
            Text(model.tall > 1 ? "×\(Int(model.tall))" : model.classic ? model.rulerUnit.rawValue : "dB").font(.system(size: 11, weight: model.tall > 1 ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(model.tall > 1 ? Color.goldInk : .soft).frame(width: 34, height: 20).background(Color.wash(0.08), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).help("Agrandar la onda sin cambiar el volumen (⌘⌥] y ⌘⌥[)").accessibilityLabel("Zoom vertical").accessibilityValue("por \(Int(model.tall))")
    }
}

/// Borde de la barra izquierda: arrastrar cambia su ancho.
private struct RailHandle: View {
    @Environment(DeskModel.self) var model
    @State private var from: Double?
    var body: some View {
        Color.clear.frame(width: 6).contentShape(Rectangle())
            .onHover { if $0 && !model.railMini { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                if model.railMini { if g.translation.width > 40 { model.railMini = false }; return }
                if from == nil { from = model.railWidth }
                model.railWidth = (from! + g.translation.width).clamped(DeskModel.rails.lowerBound, DeskModel.rails.upperBound)
            }.onEnded { _ in from = nil })
            .accessibilityHidden(true)
    }
}

private struct OneChannel: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 1) { ForEach(model.tracks) { t in row(t) } }
            }.frame(width: model.rail).background(Color.surface).overlay(alignment: .trailing) { RailHandle() }
            if let t = model.current {
                let r = model.rendered(t), view = model.shown, aligning = model.alignOpen
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text(t.name).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        if aligning {
                            Text("Escuchar").foregroundStyle(Color.soft)
                            Segments(label: "Comparar", items: AlignState.Monitor.allCases, title: \.rawValue, value: Binding { model.align_.monitor } set: { model.listen($0) }).fixedSize()
                                .help("Solo para escuchar: no cambia lo que se exporta. «Con la guía»: ella a la izquierda y este canal a la derecha")
                        } else { Segments(label: "Ver", items: DeskModel.Shown.allCases, title: \.rawValue, value: model.two(\.shown)).fixedSize().disabled(!model.hasAudio) }
                    }.padding(.horizontal, 12).frame(height: 34).background(Color.surface)
                    HStack(spacing: 0) { TimeRuler(); Group { if view == .spectrum { Text("Hz").font(.system(size: 11)).foregroundStyle(Color.soft) } else { TallButton() } }.frame(width: scaleWidth) }.frame(height: 28).background(Color.surface)
                    Divider()
                    if aligning {
                        HStack(spacing: 0) { AlignLane(track: t); Color.surface.frame(width: scaleWidth) }
                        ReviewBar()
                    }
                    if view != .spectrum, !aligning {
                        HStack(spacing: 0) { WaveLane(track: t, detailed: true); Group { if view == .classic { ClassicScale() } else { DBScale(detailed: true, tall: model.tall) } }.frame(width: scaleWidth).background(Color.surface) }
                        Divider()
                    }
                    if view == .spectrum || view == .both, !aligning {
                        HStack(spacing: 0) { SpectrumLane(track: t); HzScale().equatable().frame(width: scaleWidth).background(Color.surface) }
                        Divider()
                    }
                    if view == .wave, !aligning {
                        HStack(spacing: 0) {
                            ReductionLane(data: r, visible: model.visible).equatable().accessibilityLabel("Cuánto baja el compresor")
                                .overlay(alignment: .bottomLeading) {
                                    Text("Lo que recorta: hasta \(Double(r.deepest).text()) dB").monospacedDigit()
                                        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.well.opacity(0.85), in: Capsule()).padding(8)
                                }
                            Color.surface.frame(width: scaleWidth)
                        }.frame(height: 60)
                    }
                    OverviewBar().padding(.trailing, scaleWidth).background(Color.surface)
                    TransportBar().padding(12)
                }
            }
        }
    }
    private func row(_ t: Track) -> some View {
        let on = model.current?.id == t.id, mini = model.railMini
        return HStack(spacing: mini ? 4 : 10) {
            model.color(t).frame(width: 4)
            if mini {
                flag("M", t.mute, .mute, "Silenciar \(t.name)") { model.update(t.id) { $0.mute.toggle() } }
                flag("S", t.solo, .solo, "Escuchar solo \(t.name)") { model.update(t.id) { $0.solo.toggle() } }
                Spacer(minLength: 0)
            } else {
                Text(t.name).fontWeight(on ? .semibold : .regular).lineLimit(1).overlay { NameDrag(model: model, id: t.id) }
                Spacer()
                Text(model.peak(t).text() + " dB").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft)
            }
        }
        .padding(.trailing, mini ? 3 : 12).frame(height: 38).background(on ? Color.raised : .surface).contentShape(Rectangle())
        .onTapGesture { model.selected = [t.id] }.help(t.name).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .contextMenu { GroupMenu(model: model, track: t) }
    }
    private func flag(_ t: String, _ on: Bool, _ c: Color, _ label: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Text(t).fontWeight(.semibold).frame(width: 24, height: 24).foregroundStyle(on ? Color.black : .primary)
                .background(on ? c : .wash(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension View {
    /// Minimizada, la casilla queda sola.
    @ViewBuilder func labelsHidden(_ on: Bool) -> some View { if on { labelsHidden() } else { self } }
}
