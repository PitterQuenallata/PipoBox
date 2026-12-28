import AppKit
import SwiftUI

/// Desarrollo: `PipoBox --captura salida.png [--vacio] [--encender ess,pops] [--ajustados] [--mismo-volumen] [--oir ess] [--uno] [--voces] [--herramienta silence] [--modelo Óptico] [--silencio −36] [--respiraciones] [--aplicar] [--corte a,b] [--elegir 0,1] [--cerrar] [--bajar 300] [--seleccion] [--ancho 1440] [--audio a.wav] [--carpeta wavs [--arreglar]] [--indicador ms] [--grupos [--panel]] [--sesion-archivo a.pipobox] [--alinear [--sugerencia | --guias] [--entre-si] [--revisar dudosa|falta] [--rellenar] [--canal-frases n] [--frase n]] [--exportar carpeta [--ejecutar]] [--tema Claro] [--clasica] [--regla %] [--preset 9.1] [--ganancia 3] [--sel a,b] [--ajustes]`
@MainActor enum Snapshot {
    /// Baja el panel de herramientas (la vista con desplazamiento más a la derecha).
    private static func scroll(_ w: NSWindow, _ y: Double) {
        func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(all) }
        guard let root = w.contentView?.superview else { return }
        let panel = all(root).filter { ($0.documentView?.frame.height ?? 0) > $0.frame.height }.max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        panel?.contentView.scroll(to: NSPoint(x: 0, y: y)); panel.map { $0.reflectScrolledClipView($0.contentView) }
    }
    static func runIfAsked(_ m: DeskModel) {
        let a = CommandLine.arguments
        func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
        guard let out = value("--captura") else { return }
        if a.contains("--voces") { m.workspace = .voices }
        if let t = value("--herramienta").flatMap(Tool.init(rawValue:)) { m.openTool = t }
        if let t = value("--modelo").flatMap(DynamicsModel.init(rawValue:)) { m.edit { $0.model = t } }
        if a.contains("--mismo-volumen") { m.matchVolume = true }
        if a.contains("--uno") { m.show(.one) }
        if a.contains("--seleccion") { m.range = TimeSelection(track: 0, span: 5.2...6.6) }
        if let z = value("--zoom").flatMap(Double.init) { m.zoom(by: z) }
        if let h = value("--alto").flatMap(Double.init) { m.rowHeight = h }
        if let f = value("--audio") { m.monitorTrim = -120; m.add([URL(fileURLWithPath: f)]) }
        let folder = value("--carpeta")
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else { print("sin ventana"); exit(1) }
            w.setContentSize(NSSize(width: Double(value("--ancho") ?? "") ?? 1440, height: 850)); w.ignoresMouseEvents = true; w.orderBack(nil) // atrás y sin foco
            if let folder {
                m.monitorTrim = -120
                await m.add(SelfTest.wavs(folder)).value
                while !m.renderer.idle { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if a.contains("--arreglar"), m.tracks.count > 1 { // el primer canal de la carpeta es el que se cuela
                m.selected = [m.tracks[1].id]; m.setBleed(m.tracks[0].id); m.edit { $0.on.formUnion([.declick, .bleed]) }
                await m.settled()
            }
            if value("--audio") != nil { try? await Task.sleep(for: .seconds(1)); await m.settled() }
            // --encender a,b: mueve cada herramienta, como el usuario. --ajustados: los cuatro compresores con ajustes.
            if let list = value("--encender") {
                for t in list.split(separator: ",").compactMap({ Tool(rawValue: String($0)) }) { m.tune { c in c.on.insert(t); if t == .ess { c.voices.ess = 70 }; if t == .pops { c.voices.pops = 100 }; if t == .equalizer { c.eq.bands = [2.5, 1, 0, -1.5, -3, 0, 2, -6] } } }
            }
            if value("--audio") != nil, let t = value("--modelo").flatMap(DynamicsModel.init(rawValue:)) { m.edit { $0.model = t; $0.on.insert(.dynamics) } }
            if a.contains("--ajustados") { m.tune { $0.optical = .factory; $0.fet = .factory; $0.model = .fet; $0.on.insert(.dynamics) } }
            if let t = value("--oir").flatMap(Tool.init(rawValue:)) { m.hear(t) }
            if let g = value("--ganancia").flatMap(Double.init) { m.tune { $0.gain = g; $0.on.insert(.amplify) } }
            if let n = value("--preset"), let p = m.library.curve.first(where: { $0.name == n }) ?? PresetLibrary().curve.first(where: { $0.name == n }) {
                m.tune { $0.model = .curve; $0.curve = p.value; $0.on.insert(.dynamics) }
            }
            if value("--encender") != nil || value("--preset") != nil || value("--ganancia") != nil || a.contains("--mismo-volumen") {
                await m.settled()
                while !m.renderer.idle || m.matcher.busy { try? await Task.sleep(for: .milliseconds(100)) }
            }
            // --alinear: la primera es la guía y se analizan las demás. --canal-frases n, --revisar dudosa|falta, --rellenar.
            if a.contains("--alinear"), m.tracks.count > 1 {
                m.workspace = .voices; m.openTool = .align
                m.setGuide(m.tracks[0].id); m.selected = Set(m.tracks.map(\.id))
                // --sugerencia: la muestra sin aceptar. --guias: la acepta. --entre-si: además alinea las guías.
                if a.contains("--sugerencia") || a.contains("--guias") {
                    await m.suggestGuides().value
                    if a.contains("--guias") { m.setGroupGuides((m.align_.suggestion ?? [:]).mapValues { $0 }); m.align_.suggestion = nil }
                }
                if a.contains("--entre-si") { m.setAlignGuides(true) }
                await m.analyzeAlign()?.value; await m.settled()
                if let c = value("--canal-frases").flatMap(Int.init), m.tracks.indices.contains(c) { m.selected = [m.tracks[c].id]; m.layout = .one }
                if let what = value("--revisar") {
                    m.startReview()
                    let want: Phrase.State = what == "falta" ? .missing : what == "otra" ? .nomatch : .doubt
                    for _ in 0..<40 where m.phrase(m.align_.review)?.state != want { m.reviewStep(1) }
                    if a.contains("--rellenar"), let r = m.align_.review { await m.findFill(r)?.value }
                    if m.head.playing { m.togglePlay() }
                }
                if let n = value("--frase").flatMap(Int.init), let t = m.current, let q = t.phrasing?.sorted.dropFirst(n).first { m.align_.pick = .init(track: t.id, phrase: q.id) }
                while !m.renderer.idle { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if let z = value("--acercar").flatMap(Double.init) { m.zoom(by: z); m.setOffset(value("--desde").flatMap(Double.init) ?? 0) }
            if let l = value("--solo-canales").map({ $0.split(separator: ",").compactMap { Int($0) } }) { for t in m.tracks where !l.contains(t.id) { m.remove(t.id) } }
            if let c = value("--canal").flatMap(Int.init), m.tracks.indices.contains(c) { m.selected = [m.tracks[c].id] }
            if let v = value("--vista").flatMap(DeskModel.OneView.init(rawValue:)) { m.oneView = v }
            if let t = value("--grande").flatMap(Double.init) { m.tall = t }
            if a.contains("--mini") { m.railMini = true }
            if let t = value("--silencio") { // umbral en dB: analiza y deja la propuesta a la vista
                m.openTool = .silence
                m.tune { $0.silence.below = Double(t) ?? -36; $0.silence.longerThan = 200; $0.silence.fadeIn = 80; $0.silence.fadeOut = 120; $0.on.insert(.silence) }
                m.analyze(.auto)
                if a.contains("--aplicar") { m.apply(.auto) }
            }
            if a.contains("--respiraciones") { m.openTool = .silence; m.silenceTab = .breaths; await m.analyze(.breath)?.value; if a.contains("--aplicar") { m.apply(.breath) } }
            if let c = value("--corte").map({ $0.split(separator: ",").compactMap { Double($0) } }), c.count == 2, let t = m.current { m.range = TimeSelection(track: t.id, span: c[0]...c[1]); m.silenceRange(in: [t.id]) }
            if let l = value("--elegir").map({ $0.split(separator: ",").compactMap { Int($0) } }), let t = m.editTrack { // ediciones de la lista
                let all = m.listed(t)
                for (k, i) in l.enumerated() where all.indices.contains(i) { m.choose(all[i].id, in: t.id, command: k > 0) }
            }
            if a.contains("--cerrar") { m.openTool = .dynamics }
            if m.openTool == .silence { await m.settled(); while !m.renderer.idle { try? await Task.sleep(for: .milliseconds(100)) } }
            if let r = value("--tramo").map({ $0.split(separator: ",").compactMap { Double($0) } }), r.count == 2 { m.go(to: r[0]...r[1], pad: 0); m.seek(r[0] + (r[1] - r[0]) * 0.3) }
            if let r = value("--sel").map({ $0.split(separator: ",").compactMap { Double($0) } }), r.count == 2, let t = m.current { m.range = TimeSelection(track: t.id, span: r[0]...r[1]) }
            if a.contains("--daw") { m.startDaw(); while m.daw?.progress != nil { try? await Task.sleep(for: .milliseconds(100)) } }
            if a.contains("--ayuda") { m.showHelp = true }
            if a.contains("--grupos") { m.addGroup("Solistas invitados", moving: Set(m.tracks.prefix(2).map(\.id))) }
            try? await Task.sleep(for: .seconds(1.5))
            if let y = value("--bajar").flatMap(Double.init) { Self.scroll(w, y) }
            while !m.views.idle { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(0.8))
            var target = w
            if a.contains("--ajustes") { // ventana propia con la misma vista: la de ⌘, tomaría el foco
                let s = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environment(m)))
                s.title = "Ajustes"; s.ignoresMouseEvents = true; s.orderBack(nil); target = s
                try? await Task.sleep(for: .seconds(1))
            }
            if a.contains("--ayuda"), let s = w.attachedSheet { target = s }
            if let out = value("--exportar") {
                m.startExport()
                m.export?.setFolder(URL(filePath: out, directoryHint: .isDirectory))
                if a.contains("--ejecutar") { await m.export?.start(keepBoth: true)?.value }
                try? await Task.sleep(for: .seconds(1.5))
                if let s = w.attachedSheet { target = s } else { print("sin hoja") }
            }
            if a.contains("--grupos") {
                m.showGroups = true; try? await Task.sleep(for: .seconds(1))
                if a.contains("--panel") {
                    if let p = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("Popover") }) { target = p }
                    else { print("sin panel: la ventana tiene que estar activa") }
                }
            }
            if a.contains("--indicador") { m.selected = Set(m.tracks.map(\.id)); m.edit { $0.gain -= 1 }; try? await Task.sleep(for: .milliseconds(Int(value("--indicador") ?? "") ?? 420)) }
            // El vidrio lo compone el sistema: se captura la ventana propia, que no pide permiso de grabación.
            typealias F = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let i = unsafeBitCast(p, to: F.self)(.null, 8, UInt32(target.windowNumber), 1)?.takeRetainedValue(),
                  let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { print("sin imagen"); exit(1) }
            do { try d.write(to: URL(fileURLWithPath: out)); exit(0) } catch { print(error); exit(1) }
        }
    }
}
