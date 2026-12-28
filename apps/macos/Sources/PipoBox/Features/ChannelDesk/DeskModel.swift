import Combine
import SwiftUI

struct ChannelGroup: Codable, Equatable, Identifiable {
    let id: Int // estable: no cambia al renombrar ni ordenar
    var name: String, hex: UInt32
    var color: Color { Color(nsColor: Palette.group(hex)) }
    var guide: Int? = nil // canal que sigue este grupo; sin él, la guía general
    static let none = -1, noneHex: UInt32 = 0x9AA0A6 // "Sin grupo"
    static let initial = [("Principal", 0x3FE3A8), ("Sopranos", 0xBD8CFF), ("Contraltos", 0xFFA143), ("Tenores", 0x5BB8FF), ("Bajos", 0xFF86B0), ("Coro", 0xE2D24C)]
        .enumerated().map { ChannelGroup(id: $0.offset, name: $0.element.0, hex: UInt32($0.element.1)) }
    static let palette: [(name: String, hex: UInt32)] = [("Verde", 0x3FE3A8), ("Violeta", 0xBD8CFF), ("Naranja", 0xFFA143), ("Celeste", 0x5BB8FF), ("Rosa", 0xFF86B0),
                                                         ("Amarillo", 0xE2D24C), ("Rojo", 0xFF7A70), ("Turquesa", 0x4DD8E6), ("Lima", 0xA8DE5A), ("Gris", 0xC7CBD1)]
}
struct Breath: Identifiable, Sendable { let id: Int, span: ClosedRange<Double>, clarity: Double; var level = -30.0 } // segundos y dB
struct Track: Identifiable {
    let id: Int
    var name: String, group: Int, peaks: Peaks, chain: Chain
    var mute = false, solo = false
    var edits: [Edit] = [], breaths: [Breath] = [] // breaths: solo en el ejemplo
    var phrasing: Phrasing? // las frases de Alinear
    var oldAlign = false    // sesión vieja: se alinea como antes hasta que se vuelva a analizar
    var appliedSilence: SilenceRule?, appliedBreath: BreathRule? // con qué perillas se aplicó; van con Deshacer
    var engineID: Int32? // nil: canal de ejemplo, sin audio
    var url: URL?
}
struct TimeSelection: Equatable { var track: Int, span: ClosedRange<Double> }

/// Va aparte del modelo para que mover el cursor no redibuje las ondas.
@MainActor @Observable final class Playhead {
    var time = 4.13 { didSet { moved.send(time) } }
    var playing = false
    /// Para las ondas, que mueven una capa sin pasar por SwiftUI.
    @ObservationIgnored let moved = PassthroughSubject<Double, Never>()
}

/// Nivel de la mezcla mientras suena. Aparte, para que solo se redibuje el medidor.
@MainActor @Observable final class LevelMeter {
    static let floor = -240.0 // silencio
    var db = LevelMeter.floor
    var over = false // la mezcla pasó de 0 dB
    static let fall = 30.0 // dB por segundo
    func feed(_ peak: Float, _ dt: Double) {
        let next = max(20 * log10(Double(peak)), db - Self.fall * dt, Self.floor) // sin el piso de −120 de Preview.dB
        if next != db { db = next }
        if peak > 1, !over { over = true }
    }
}

/// Con @Observable cada vista se actualiza solo si cambia la propiedad que lee.
@MainActor @Observable final class DeskModel {
    enum Layout: String, CaseIterable { case all = "Todos los canales", one = "Un canal" }
    enum Listen: String, CaseIterable { case original = "Original", processed = "Procesado" }
    /// El valor guardado en las sesiones no cambia; el nombre que se ve, sí.
    enum Workspace: String, CaseIterable { case classic = "Clásico", voices = "Voces"; var title: String { self == .classic ? "Básicos" : "Voces" } }
    enum SilenceTab: String, CaseIterable { case silences = "Silencios", breaths = "Respiraciones" }

    private(set) var tracks: [Track] = [] { didSet { summarize(); sync(); touched() } } // sync también apaga lo que ya no corresponde
    private(set) var groups = ChannelGroup.initial
    // Resumen de lo anterior: solo avisa cuando de verdad cambia, así la barra y los menús no se rehacen con cada control.
    private(set) var count = 0
    private(set) var duration = 1.0
    private(set) var byGroup: [Int: Set<Int>] = [:]
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isDemo = false
    /// El ejemplo de 12 canales es solo para desarrollo y pruebas.
    nonisolated static let wantsDemo = ["--prueba", "--captura", "--medir", "--ejemplo"].contains(where: CommandLine.arguments.contains) && !CommandLine.arguments.contains("--vacio")
    var selected: Set<Int> = [] { didSet { if selected != oldValue { relisten();  if let f = focusTrack, !selected.contains(f) { focusTrack = nil; chosenEdits = [] }; if matchVolume { match() } } } }
    var layout = Layout.all
    // Alinear por frases.
    let align_ = AlignState()
    @ObservationIgnored let arranger = Arranger()
    var listen = Listen.processed { didSet { engine?.setProcessed(listen == .processed) } }
    var workspace = Workspace.classic { didSet { openTool = workspace == .classic ? .dynamics : .levels } }
    var openTool: Tool? = .dynamics { didSet { retool(); relisten() } }
    /// Herramienta de la que se oye solo lo que quita. No va a la sesión.
    var hearing: Tool? { didSet { if hearing != oldValue { engine?.setRemoved(hearing) } } }
    /// Iguala el volumen de la escucha para comparar compresores. No va a la sesión ni a Deshacer.
    var matchVolume = false { didSet { match() } }
    @ObservationIgnored let matcher = Matcher()
    var silenceTab = SilenceTab.silences
    // Silencio: qué canales se analizaron, qué propuestas se descartaron y qué ediciones están elegidas.
    var analyzed: [Edit.Kind: Set<Int>] = [:] { didSet { auditionChanged() } }
    var skipped: Set<String> = [] { didSet { auditionChanged() } }
    /// «Oír propuesta»: la hace sonar antes de aplicar. Nunca se exporta así.
    var audition = false { didSet { if audition != oldValue { if audition && locked { audition = false } else { sync() } } } }
    var chosenEdits: Set<Int> = []
    var focusTrack: Int?
    var editFilter: Edit.Kind?
    @ObservationIgnored var anchor: Int?
    @ObservationIgnored var nextEdit = 1
    struct Proposed { let silence: SilenceRule, breath: BreathRule, edits: [Edit], skipped: Set<String>, found: Int, list: [Proposal] }
    @ObservationIgnored var proposalCache: [String: Proposed] = [:] // vale mientras no cambien el audio ni estos datos
    @ObservationIgnored var pauseCache: [Int: (below: Double, longer: Double, list: [ClosedRange<Double>])] = [:]
    @ObservationIgnored var stopAt: Double? // «Oír antes y después»
    var range: TimeSelection?
    var zoom = 1.0
    var offset = 0.0 // segundos
    var zoomTool = false // lupa: arrastrar acerca
    var showHelp = false
    enum OneView: String, CaseIterable { case wave = "Onda", spectrum = "Espectro", both = "Ambos" }
    var oneView = OneView.wave
    /// Lo que ofrece el selector de «Un canal»: las tres de siempre y la Clásica.
    enum Shown: String, CaseIterable { case wave = "Onda", spectrum = "Espectro", both = "Ambos", classic = "Clásica" }
    var shown: Shown {
        get { classic ? .classic : Shown(rawValue: oneView.rawValue)! }
        set { if let v = OneView(rawValue: newValue.rawValue) { oneView = v }; classic = newValue == .classic }
    }
    // Apariencia: se recuerda entre aperturas.
    var theme = DeskModel.savedTheme { didSet { Self.keep("tema", theme.rawValue); applyTheme() } }
    var classic = DeskModel.saved("vista") == "clasica" { didSet { Self.keep("vista", classic ? "clasica" : "detallada"); renderer.eager = classic; if !classic { holdBefore(false) } } }
    var rulerUnit = RulerUnit(rawValue: DeskModel.saved("reglaClasica")) ?? .db { didSet { Self.keep("reglaClasica", rulerUnit.rawValue) } }
    static var savedTheme: ThemeChoice { ThemeChoice(rawValue: saved("tema")) ?? .dark }
    private static func saved(_ k: String) -> String { prefs?.object(forKey: k) as? String ?? "" }
    private static func keep(_ k: String, _ v: String) { prefs?.set(v as Any, forKey: k) }
    func applyTheme() { NSApp?.appearance = theme.appearance }
    /// «Antes»: mientras se mantiene, suena y se ve el original.
    private(set) var holding = false
    @ObservationIgnored private var heldFrom = Listen.processed
    func holdBefore(_ on: Bool) {
        guard on != holding, !on || count > 0 else { return }
        holding = on
        if on { heldFrom = listen; listen = .original } else { listen = heldFrom }
    }
    /// Shift+clic: el extremo de la selección que queda quieto (sin selección, el cursor).
    static func anchor(for t: Double, range: ClosedRange<Double>?, cursor: Double) -> Double {
        guard let r = range else { return cursor }
        return abs(t - r.lowerBound) < abs(t - r.upperBound) ? r.upperBound : r.lowerBound
    }
    var railWidth = DeskModel.prefs?.object(forKey: "railWidth") as? Double ?? 212 { didSet { Self.prefs?.set(railWidth, forKey: "railWidth") } }
    /// Zoom vertical de la onda: solo en pantalla.
    var tall = 1.0
    static let maxTall = 16.0
    var railMini = DeskModel.prefs?.bool(forKey: "railMini") ?? false { didSet { Self.prefs?.set(railMini, forKey: "railMini") } }
    /// Donde se recuerda la barra. En pruebas y capturas no se escribe nada.
    nonisolated(unsafe) static var prefs: UserDefaults? = ["--prueba", "--sesion", "--captura", "--medir"].contains(where: CommandLine.arguments.contains) ? nil : .standard
    @ObservationIgnored let views = ViewStore()
    @ObservationIgnored var zoomBack: (zoom: Double, offset: Double, span: ClosedRange<Double>)?
    var daw: Daw?
    var rowHeight = 70.0
    var showTools = true { didSet { if !showTools { hearing = nil } } }
    var importing = false
    private(set) var guide = 0 // canal que siguen los alineados; entra en Deshacer y en la sesión
    private(set) var bleedFrom = -1 // canal que se cuela en los que quitan filtración; como la guía
    /// Qué se arregló en cada canal del motor.
    private(set) var repaired: [Int32: Repaired] = [:]
    var message: String?
    // Exportar
    var export: Export?
    /// Mientras se exporta o se abre una sesión no se puede tocar nada.
    @ObservationIgnored var locked = false
    // Respiraciones de audios propios. Fuera de Deshacer: valen para el audio que suena ahora.
    private(set) var found: [Int32: [Breath]] = [:] { didSet { auditionChanged() } }
    private(set) var analysis: (done: Int, total: Int)?
    private(set) var stale = false // cambió el audio: conviene analizar de nuevo
    @ObservationIgnored let aligner = Aligner()
    // Sesión
    private(set) var file: URL?
    private(set) var dirty = false
    private(set) var missing: [Missing] = []
    var askMissing = false
    @ObservationIgnored private var saved = SessionContent()
    /// Pregunta antes de perder cambios; las pruebas la reemplazan.
    @ObservationIgnored var ask: () -> SaveChoice = DeskModel.askUser
    private(set) var library = PresetLibrary()
    var dragging = false
    var naming: Set<Int>? // canales que irán al grupo nuevo que se está nombrando
    var showGroups = false
    let meter = LevelMeter()
    @ObservationIgnored let renderer = Renderer()
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var nextGroup = ChannelGroup.initial.count
    let head = Playhead()

    /// Lo que entra en Deshacer.
    private(set) var alignGuides = false // las guías de grupo se acomodan contra la general
    private struct Desk { var tracks: [Track], groups: [ChannelGroup], guide: Int, bleed: Int, alignGuides: Bool }
    @ObservationIgnored private var past: [Desk] = [] { didSet { if canUndo == past.isEmpty { canUndo.toggle() } } }
    @ObservationIgnored private var future: [Desk] = [] { didSet { if canRedo == future.isEmpty { canRedo.toggle() } } }
    @ObservationIgnored private var lastKey: AnyHashable?
    @ObservationIgnored private var lastEdit = Date.distantPast
    @ObservationIgnored private var cache: [Int: (chain: Chain, edits: [Edit], out: Rendered)] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var libraryReadable = true
    // Motor de audio: se crea al agregar el primer audio.
    struct Sent { var chain: Chain?, edits: [Edit]?, audible: Bool? }
    @ObservationIgnored private(set) var engine: AudioEngine?
    @ObservationIgnored private(set) var sent: [Int32: Sent] = [:] // lo último enviado de cada canal
    @ObservationIgnored private var deviceReady = false
    @ObservationIgnored private(set) var loading = 0
    @ObservationIgnored var monitorTrim = 0.0 // dB; las pruebas lo bajan para no sonar
    /// Con audios propios el transporte lo lleva el motor.
    private var live: AudioEngine? { tracks.contains { $0.engineID != nil } ? engine : nil }

    init(demo: Bool = DeskModel.wantsDemo) {
        do { library = try PresetLibrary.load() }
        catch { libraryReadable = false; message = "No se pudieron leer tus presets. Se usan los de fábrica y tu archivo queda intacto: \(PresetLibrary.url.path)" }
        if demo { isDemo = true; tracks = Self.demo() } else { groups = []; head.time = 0 }
        selected = Set(tracks.map(\.id))
        summarize() // en init no se dispara didSet
        renderer.eager = classic
        aligner.changed = { [weak self] in self?.renderer.aligning = $0 }
        aligner.done = { [weak self] e, out in
            guard let self else { return }
            repaired[e] = out
            // Solo alinear corre las cosas de lugar; con los otros arreglos la onda original sigue valiendo.
            markAligned(e); arranger.refill(from: e)
            forgetBreaths(e); renderer.refresh(e)
        }
        aligner.report = { [weak self] in self?.message = $0 }
        arranger.report = { [weak self] in self?.message = "No se pudo acomodar: " + $0 }
        arranger.done = { [weak self] e in self?.arranged(e) }
    }
    private static func demo() -> [Track] {
        let names = ["Voz principal", "Doble izq.", "Doble der.", "Soprano 1", "Soprano 2", "Contralto 1", "Contralto 2", "Tenor 1", "Tenor 2", "Bajo 1", "Bajo 2", "Coro general"]
        let groups = [0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5], chain = startChain
        return names.indices.map { i in
            let p = Peaks.demo(i)
            var t = Track(id: i, name: names[i], group: groups[i], peaks: p, chain: chain)
            t.breaths = DemoData.breaths[i].enumerated().map { Breath(id: $0.offset, span: $0.element[0] / p.rate...$0.element[1] / p.rate, clarity: $0.element[2]) }
            return t
        }
    }
    private static let startChain = Chain()

    // MARK: Consultas

    private func summarize() {
        let d = max(1, tracks.map(\.peaks.duration).max() ?? 1), g = Dictionary(grouping: tracks, by: \.group).mapValues { Set($0.map(\.id)) }
        if count != tracks.count { count = tracks.count }
        let any = tracks.contains { $0.engineID != nil }; if loaded != any { loaded = any }
        if duration != d { duration = d }
        if byGroup != g { byGroup = g }
    }
    var span: Double { duration / zoom }
    var visible: ClosedRange<Double> { offset...(offset + span) }
    var chosen: [Track] { tracks.filter { selected.contains($0.id) } }
    var current: Track? { chosen.first ?? tracks.first }
    var chain: Chain { current?.chain ?? Self.startChain }
    var target: String {
        let n = chosen.count
        return tracks.isEmpty ? "ningún canal" : n == tracks.count ? "Todos los canales (\(n))" : n == 1 ? chosen[0].name : "\(n) canales elegidos"
    }
    func audible(_ t: Track) -> Bool { tracks.contains(where: \.solo) ? t.solo : !t.mute }
    /// Con audio propio, la última onda que llegó del motor; en el ejemplo, la vista previa.
    func rendered(_ t: Track) -> Rendered {
        if let e = t.engineID { return renderer.wave(e, t.peaks).data }
        let v = heard(t)
        if let c = cache[t.id], c.chain == t.chain, c.edits == v { return c.out }
        let r = Preview.render(t.peaks, t.chain, edits: v)
        cache[t.id] = (t.chain, v, r); return r
    }
    func wave(_ t: Track) -> Wave? { t.engineID.map { renderer.wave($0, t.peaks) } }
    func seen(_ t: Track, _ on: Bool) { guard let e = t.engineID else { return }; if on { renderer.onScreen.insert(e) } else { renderer.onScreen.remove(e) } }
    /// Calcula en paralelo los canales de ejemplo que cambiaron.
    private func prepare(_ all: [Track]) {
        let edits = all.map { heard($0) }
        let old = all.indices.filter { i in all[i].engineID == nil && (cache[all[i].id].map { $0.chain != all[i].chain || $0.edits != edits[i] } ?? true) }
        guard old.count > 1 else { return }
        var out = [Rendered?](repeating: nil, count: old.count)
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: old.count) { i in
                let t = all[old[i]]; b[i] = Preview.render(t.peaks, t.chain, edits: edits[old[i]])
            }
        }
        for (i, r) in zip(old, out) { cache[all[i].id] = (all[i].chain, edits[i], r!) }
    }
    func peak(_ t: Track) -> Double { let r = rendered(t); return Preview.dB(Double(listen == .processed ? r.peak : r.sourcePeak)) }
    /// Nivel más alto de lo que suena en un instante, en dB.
    func level(at time: Double) -> Double {
        var m: Float = 0
        for t in tracks where audible(t) {
            let i = Int(time * t.peaks.rate); guard t.peaks.up.indices.contains(i) else { continue }
            let r = rendered(t); m = max(m, listen == .processed ? max(r.up[i], r.down[i]) : max(t.peaks.up[i], t.peaks.down[i]))
        }
        return Preview.dB(Double(m))
    }

    // MARK: Motor

    /// Único punto que le cuenta los cambios al motor, y solo lo que cambió.
    private func sync() {
        guard let engine else { return }
        warmPauses()
        var present: Set<Int32> = [], heard = 0
        for t in tracks {
            guard let e = t.engineID else { continue }
            present.insert(e)
            var s = sent[e] ?? Sent()
            let v = self.heard(t)
            var c = t.chain.heard
            if audition, v.contains(where: { $0.id == 0 }) { c.on.insert(.silence) }
            let chain = s.chain != c, edits = s.edits != v
            let on = audible(t); if on { heard += 1 }
            if chain || edits {
                renderer.request(e, t.peaks, c, chain: chain, edits: edits ? v : nil)
                s.chain = c; s.edits = v
            }
            if s.audible != on { engine.setAudible(e, on); s.audible = on }
            sent[e] = s
        }
        renderer.present = present
        align()
        arrange()
        relisten()
        // Un canal borrado se puede deshacer: queda mudo, y solo se libera cuando ya no está en ningún lado.
        let gone = sent.keys.filter { !present.contains($0) }
        if !gone.isEmpty {
            let kept = Set((past + future).flatMap { $0.tracks.compactMap(\.engineID) })
            for e in gone {
                if !kept.contains(e) { engine.remove(e); sent[e] = nil; renderer.forget(e); aligner.forget(e); arranger.forget(e); renderer.aligned.remove(e); found[e] = nil; repaired[e] = nil }
                else if sent[e]?.audible != false { engine.setAudible(e, false); sent[e]?.audible = false }
            }
        }
        engine.setMonitorGain(monitorTrim - 10 * log10(Double(max(1, heard))))
        if let h = hearing, !chosen.contains(where: { $0.chain.on.contains(h) }) { hearing = nil }
        match()
    }
    private func auditionChanged() { if audition { sync() } }
    private func match() {
        let items = tracks.compactMap { t in t.engineID.flatMap { e in t.url.map { Matcher.Item(id: e, url: $0, peaks: t.peaks, chain: t.chain, edits: heard(t), chosen: selected.contains(t.id)) } } }
        matcher.update(items, on: matchVolume, engine: engine)
    }
    private func retool() {
        if hearing != openTool { hearing = nil }
        renderer.removedTool = openTool.flatMap { Tool.removable.contains($0) ? $0 : nil }
    }
    func hear(_ t: Tool) {
        if hearing == t { hearing = nil; return }
        guard hasAudio else { return }
        openTool = t
        if !chain.on.contains(t) { edit { $0.on.insert(t) } }
        hearing = t
    }
    /// Cuántas zonas bajó y cuánto como máximo, en los elegidos. nil: todavía se calcula.
    func removedSummary(_ tool: Tool) -> (zones: Int, db: Double)? {
        var zones = 0, top: Float = 0
        for t in chosen where t.chain.on.contains(tool) {
            guard let e = t.engineID else { continue }
            guard let r = renderer.wave(e, t.peaks).data.removed, r.tool == tool, r.chain.heard == t.chain.heard else { return nil }
            let found = Self.zones(r.db); zones += found.0; top = max(top, found.1)
        }
        return (zones, Double(top))
    }
    /// Tramos donde baja 1 dB o más; los separados por 50 ms o menos cuentan como uno.
    nonisolated static func zones(_ db: [Float]) -> (Int, Float) {
        var n = 0, last = -100, top: Float = 0
        for (k, v) in db.enumerated() where v >= 1 { if k - last > 5 { n += 1 }; last = k; top = max(top, v) }
        return (n, top)
    }
    /// Crea el motor y abre la salida una sola vez.
    private func openEngine() -> AudioEngine? {
        if let engine { return engine }
        guard let e = AudioEngine() else { message = "No se pudo iniciar el motor de audio."; return nil }
        e.setMonitorGain(monitorTrim); e.setProcessed(listen == .processed)
        do { try e.openDevice(); deviceReady = true }
        catch { message = "No se pudo abrir la salida de audio: \((error as? EngineError)?.text ?? "")" }
        engine = e; renderer.engine = e; aligner.engine = e; arranger.engine = e
        return e
    }
    /// Los arreglos que cada canal pide. Ni la guía ni el canal que se cuela se usan contra sí mismos.
    private func align() {
        let guides = guideSet, source = tracks.first { $0.id == bleedFrom }?.engineID
        var want: [Int32: Repair] = [:]
        for t in tracks {
            guard let e = t.engineID else { continue }
            var r = Repair()
            if t.chain.on.contains(.declick) { r.declick = max(0, t.chain.voices.declick) }
            if let s = source, s != e, t.chain.on.contains(.bleed), t.chain.voices.bleed > 0 { r.bleed = s; r.bleedAmount = t.chain.voices.bleed }
            if t.oldAlign, let g = target(t, among: guides)?.engineID, g != e, t.chain.on.contains(.align), t.chain.voices.align > 0 { r.guide = g; r.amount = t.chain.voices.align }
            if r != Repair() { want[e] = r }
        }
        for e in aligner.want(want, present: renderer.present, known: Set(sent.keys)) { forgetBreaths(e); if repaired[e]?.to != want[e] { repaired[e] = nil } }
    }
    /// Se movieron frases: las pausas se vuelven a buscar y las respiraciones halladas se corren con su sonido.
    func forgetPauses(_ t: Track, _ at: (Double) -> Double) {
        pauseCache[t.id] = nil; proposalCache = [:]
        guard let e = t.engineID, let list = found[e] else { return }
        found[e] = list.map { b in let a = at(b.span.lowerBound); return Breath(id: b.id, span: a...max(a, at(b.span.upperBound)), clarity: b.clarity, level: b.level) }
    }
    /// Cambió el audio de un canal: lo aplicado queda, pero el análisis ya no vale.
    private func forgetBreaths(_ e: Int32) {
        let had = found.removeValue(forKey: e) != nil
        guard let t = tracks.first(where: { $0.engineID == e }) else { return }
        pauseCache[t.id] = nil; proposalCache = [:]
        let looked = analyzed.values.contains { $0.contains(t.id) }
        if had || looked || t.edits.contains(where: { $0.kind != .manual }) { stale = true }
        for k in analyzed.keys where analyzed[k]!.contains(t.id) { analyzed[k]!.remove(t.id) }
    }
    /// Al salir: para el audio y suelta el motor.
    func shutdown() {
        timer?.invalidate(); meterTask?.cancel(); renderer.stop(); matcher.stop(); head.playing = false; engine?.pause()
        export?.cancel(); aligner.stop(); cancelAnalysis()
        if loading == 0, renderer.running.isEmpty, aligner.running.isEmpty, arranger.idle, align_.job == nil, analysis == nil, export?.phase != .running {
            engine?.destroy(); engine = nil; renderer.engine = nil; aligner.engine = nil; arranger.engine = nil; sent = [:]
        }
    }

    /// Reducción del canal elegido en el cursor, promedio de los últimos 80 ms para que la aguja no tiemble.
    var reductionNow: Double {
        guard listen == .processed, let t = current, t.chain.on.contains(.dynamics), t.chain.compressorActive else { return 0 }
        let r = rendered(t).reduction, end = Int(head.time * t.peaks.rate), from = max(0, end - Int(0.08 * t.peaks.rate))
        guard r.indices.contains(end) else { return 0 }
        return Double(r[from...end].reduce(0, +)) / Double(end - from + 1)
    }

    // MARK: Cambios con Deshacer

    /// Los cambios seguidos con la misma clave (arrastrar un control) cuentan como uno.
    private var desk: Desk { Desk(tracks: tracks, groups: groups, guide: guide, bleed: bleedFrom, alignGuides: alignGuides) }
    /// Lo que siga es un paso de Deshacer aparte.
    func newStep() { lastKey = nil }
    func change(_ key: AnyHashable? = nil, _ f: (inout [Track]) -> Void) { changeDesk(key) { f(&$0.tracks) } }
    private func changeDesk(_ key: AnyHashable? = nil, _ f: (inout Desk) -> Void) {
        guard !locked else { return }
        // Comparar compresores seguido es un solo paso, tarde lo que tarde escuchando.
        let join = key != nil && key == lastKey && (key == AnyHashable(Self.comparing) || key == AnyHashable(Self.aligning) || Date().timeIntervalSince(lastEdit) < 0.9)
        lastKey = key; lastEdit = Date()
        if !join { past.append(desk); if past.count > 50 { past.removeFirst() } }
        future = []; let old = desk; var d = old; f(&d); stick(old.tracks, &d.tracks); prepare(d.tracks)
        if groups != d.groups { groups = d.groups }
        if guide != d.guide { guide = d.guide }
        if alignGuides != d.alignGuides { alignGuides = d.alignGuides }
        if bleedFrom != d.bleed { bleedFrom = d.bleed }
        tracks = d.tracks
    }
    func edit(_ key: AnyHashable? = nil, _ f: (inout Chain) -> Void) {
        guard count > 0 else { return }
        change(key) { for i in $0.indices where selected.contains($0[i].id) { f(&$0[i].chain) } }
    }
    func two<V>(_ p: ReferenceWritableKeyPath<DeskModel, V>) -> Binding<V> { Binding { self[keyPath: p] } set: { self[keyPath: p] = $0 } }
    func bind<V>(_ p: WritableKeyPath<Chain, V>) -> Binding<V> { Binding { self.chain[keyPath: p] } set: { v in self.tune(p) { $0[keyPath: p] = v } } }
    /// Mover un control: cambia el valor y enciende su herramienta en los elegidos, en el mismo paso de Deshacer.
    func tune(_ key: AnyHashable? = nil, _ f: (inout Chain) -> Void) {
        guard count > 0 else { return }
        change(key) { list in
            let ids = list.indices.filter { selected.contains(list[$0].id) }
            var moved: Set<Tool> = []
            for i in ids { let old = list[i].chain; f(&list[i].chain); moved.formUnion(list[i].chain.tools(changedFrom: old)) }
            for i in ids { list[i].chain.on.formUnion(moved) }
        }
    }
    static let comparing = "comparar"
    /// Abre ese compresor y lo deja sonando. No borra los ajustes de ninguno.
    func compare(_ m: DynamicsModel) {
        guard count > 0 else { return }
        listen = .processed
        if chosen.allSatisfy({ $0.chain.model == m && (m == .off || $0.chain.on.contains(.dynamics)) }) { return }
        edit(Self.comparing) { $0.model = m; if m != .off { $0.on.insert(.dynamics) } }
    }
    /// Igualar niveles y Alinear necesitan 2 canales o más (Alinear cuenta la guía).
    func enough(_ t: Tool) -> Bool {
        switch t {
        case .levels: chosen.count >= 2
        case .align: chosen.count >= 2 || chosen.contains { target($0) != nil }
        default: true
        }
    }
    func toggle(_ t: Tool) { let on = !chain.on.contains(t); edit { if on { $0.on.insert(t) } else { $0.on.remove(t) } } }
    func undo() { guard !locked, let d = past.popLast() else { return }; future.append(desk); restore(d) }
    func redo() { guard !locked, let d = future.popLast() else { return }; past.append(desk); restore(d) }
    private func restore(_ d: Desk) { if d.tracks.isEmpty { quiet() }; var moved = d.tracks; stick(tracks, &moved, edits: false); groups = d.groups; guide = d.guide; alignGuides = d.alignGuides; bleedFrom = d.bleed; tracks = d.tracks; lastKey = nil; range = nil; fixSelection(); setOffset(offset) }
    private func fixSelection() {
        selected.formIntersection(tracks.map(\.id))
        if selected.isEmpty, let f = tracks.first { selected = [f.id] }
    }
    /// Antes de quedarse sin canales: nada sonando.
    private func quiet() { if head.playing { togglePlay() }; hearing = nil; seek(0); offset = 0; zoom = 1 }
    func update(_ id: Int, _ key: AnyHashable? = nil, _ f: (inout Track) -> Void) {
        change(key) { if let i = $0.firstIndex(where: { $0.id == id }) { f(&$0[i]) } }
    }
    func remove(_ id: Int) {
        guard !locked, tracks.contains(where: { $0.id == id }) else { return }
        if tracks.count == 1 { quiet() }
        changeDesk { d in
            d.tracks.removeAll { $0.id == id }
            for i in d.groups.indices where d.groups[i].guide == id { d.groups[i].guide = nil }
        }
        range = nil; fixSelection()
        var lost: [String] = []
        if id == guide, tracks.contains(where: { $0.oldAlign && $0.chain.on.contains(.align) }) { lost.append("Quitaste la guía: los canales quedan sin alinear. Elegí otra en Alinear tiempos.") }
        if id == bleedFrom, tracks.contains(where: { $0.chain.on.contains(.bleed) }) { lost.append("Quitaste el canal que se colaba: la filtración queda sin quitar. Elegí otro en Quitar filtración.") }
        if !lost.isEmpty { message = lost.joined(separator: "\n") }
    }
    var hasGuide: Bool { tracks.contains { $0.id == guide } }
    var guideName: String? { tracks.first { $0.id == guide && $0.chain.on.contains(.align) }?.name }
    func setGuide(_ id: Int) {
        guard id != guide, tracks.contains(where: { $0.id == id }) else { return }
        changeDesk { d in d.guide = id; turnOn(.align, &d.tracks, needs: selected.union([id]).count >= 2) }
    }
    /// La guía propia de un grupo; nil: vuelve a la general.
    func setGroupGuide(_ g: Int, _ id: Int?) { setGroupGuides([g: id]) }
    func setGroupGuides(_ list: [Int: Int?]) {
        guard list.contains(where: { group($0.key) != nil && group($0.key)?.guide != $0.value }) else { return }
        changeDesk { d in
            for i in d.groups.indices { if let v = list[d.groups[i].id] { d.groups[i].guide = v } }
            turnOn(.align, &d.tracks, needs: selected.count >= 2)
        }
    }
    func setAlignGuides(_ on: Bool) { if on != alignGuides { changeDesk { $0.alignGuides = on } } }
    /// Elegir el canal de referencia también enciende la herramienta.
    private func turnOn(_ t: Tool, _ list: inout [Track], needs: Bool) {
        guard needs else { return }
        for i in list.indices where selected.contains(list[i].id) { list[i].chain.on.insert(t) }
    }
    var bleedName: String? { tracks.first { $0.id == bleedFrom }?.name }
    func setBleed(_ id: Int) {
        guard id != bleedFrom, tracks.contains(where: { $0.id == id }) else { return }
        changeDesk { d in d.bleed = id; turnOn(.bleed, &d.tracks, needs: selected != [id]) }
    }
    /// Los resultados de los canales elegidos que tienen puesto ese arreglo.
    func results(_ tool: Tool) -> [Repaired] {
        chosen.compactMap { t in t.engineID.flatMap { repaired[$0] }.flatMap { r in (tool == .declick ? r.to.declick > 0 : r.to.bleed != nil) ? r : nil } }
    }

    // MARK: Elegir canales

    func pick(_ id: Int) { if selected.contains(id) { if selected.count > 1 { selected.remove(id) } } else { selected.insert(id) } }
    func pickAll() { selected = selected.count == tracks.count ? Set(tracks.prefix(1).map(\.id)) : Set(tracks.map(\.id)) }
    func members(_ g: Int) -> Set<Int> { byGroup[g] ?? [] }
    func show(_ l: Layout) { if l == .one, let c = current { selected = [c.id] }; layout = l }

    // MARK: Grupos

    func group(_ id: Int) -> ChannelGroup? { groups.first { $0.id == id } }
    func hex(_ t: Track) -> UInt32 { group(t.group)?.hex ?? ChannelGroup.noneHex }
    func color(_ t: Track) -> Color { Color(nsColor: Palette.group(hex(t))) }
    private static func clean(_ name: String) -> String? { let n = name.trimmingCharacters(in: .whitespacesAndNewlines); return n.isEmpty ? nil : n }
    /// Crea un grupo y, si se piden, le pasa canales. nil si el nombre está vacío.
    @discardableResult func addGroup(_ name: String, moving ids: Set<Int> = []) -> Int? {
        guard let n = Self.clean(name) else { return nil }
        let id = nextGroup; nextGroup += 1
        let used = Set(groups.map(\.hex)), hex = ChannelGroup.palette.first { !used.contains($0.hex) }?.hex ?? ChannelGroup.palette[id % ChannelGroup.palette.count].hex
        changeDesk { d in
            d.groups.append(ChannelGroup(id: id, name: n, hex: hex))
            for i in d.tracks.indices where ids.contains(d.tracks[i].id) { d.tracks[i].group = id }
        }
        return id
    }
    private func editGroup(_ id: Int, _ key: AnyHashable? = nil, _ f: (inout ChannelGroup) -> Void) {
        guard var g = group(id) else { return }
        let old = g; f(&g)
        if g != old { changeDesk(key) { d in if let i = d.groups.firstIndex(where: { $0.id == id }) { d.groups[i] = g } } }
    }
    func renameGroup(_ id: Int, _ name: String) { if let n = Self.clean(name) { editGroup(id) { $0.name = n } } }
    func colorGroup(_ id: Int, _ hex: UInt32) { editGroup(id) { $0.hex = hex } }
    /// Sube (-1) o baja (1) un grupo en la lista.
    func moveGroup(_ id: Int, by step: Int) {
        guard let i = groups.firstIndex(where: { $0.id == id }), groups.indices.contains(i + step) else { return }
        changeDesk { $0.groups.swapAt(i, i + step) }
    }
    func removeGroup(_ id: Int) {
        guard group(id) != nil else { return }
        changeDesk { d in
            d.groups.removeAll { $0.id == id }
            for i in d.tracks.indices where d.tracks[i].group == id { d.tracks[i].group = ChannelGroup.none }
        }
    }
    func assign(_ ids: Set<Int>, to group: Int) {
        guard tracks.contains(where: { ids.contains($0.id) && $0.group != group }) else { return }
        change { for i in $0.indices where ids.contains($0[i].id) { $0[i].group = group } }
    }

    // MARK: Amplify y análisis

    func normalize(toPercent p: Double) {
        change { for i in $0.indices where selected.contains($0[i].id) {
            let top = max($0[i].peaks.up.max() ?? 0, $0[i].peaks.down.max() ?? 0)
            if top > 0 { $0[i].chain.gain = Preview.dB(p / 100 / Double(top)); $0[i].chain.on.insert(.amplify) }
        } }
    }
    /// Analiza los elegidos: desde ahí las perillas mueven la propuesta sin volver a analizar.
    @discardableResult func analyze(_ k: Edit.Kind) -> Task<Void, Never>? {
        guard count > 0, !locked else { return nil }
        if k == .breath { return analyzeBreaths() }
        stale = false; propose(k, Set(chosen.map(\.id)))
        return nil
    }
    /// Deja a la vista la propuesta de esos canales, como recién analizados.
    func propose(_ k: Edit.Kind, _ ids: Set<Int>) {
        var list = tracks
        for i in list.indices where ids.contains(list[i].id) { if k == .auto { list[i].appliedSilence = nil } else { list[i].appliedBreath = nil } }
        let prefixes = ids.map { "\($0) \(k.rawValue) " }
        skipped = skipped.filter { key in !prefixes.contains { key.hasPrefix($0) } }
        analyzed[k, default: []].formUnion(ids)
        tracks = list
    }
    var foundNone: Bool { !isDemo && chosen.allSatisfy { t in t.engineID.map { found[$0]?.isEmpty ?? true } ?? true } }
    /// Busca respiraciones en los elegidos, en segundo plano. En el ejemplo ya vienen marcadas.
    private func analyzeBreaths() -> Task<Void, Never>? {
        stale = false
        let chosenNow = chosen
        propose(.breath, Set(chosenNow.filter { $0.engineID == nil }.map(\.id)))
        let ids = chosenNow.compactMap(\.engineID)
        guard let engine, !ids.isEmpty, analysis == nil else { return nil }
        analysis = (0, ids.count)
        return Task {
            while !aligner.pending.isEmpty { try? await Task.sleep(for: .milliseconds(50)) } // sobre el audio ya alineado
            var failed: [String] = [], good: Set<Int32> = []
            await withTaskGroup(of: (Int32, Repair?, Result<[Breath], EngineError>).self) { group in
                var next = 0
                let before = ids.map { aligner.applied[$0] }
                func start() {
                    let e = ids[next], audio = before[next]; next += 1
                    group.addTask {
                        await withCheckedContinuation { c in
                            DispatchQueue.global(qos: .userInitiated).async {
                                do { c.resume(returning: (e, audio, .success(try engine.breaths(e)))) }
                                catch { c.resume(returning: (e, audio, .failure(error as? EngineError ?? EngineError(text: "")))) }
                            }
                        }
                    }
                }
                while next < min(aligner.limit, ids.count) { start() }
                for await (e, audio, r) in group {
                    switch r {
                    case .success(let b): if aligner.applied[e] == audio, !aligner.pending.contains(e) { found[e] = b; good.insert(e) } else { stale = true }
                    case .failure(let error): if renderer.present.contains(e) { failed.append(error.text) } // no si ya se quitó
                    }
                    analysis = (analysis!.done + 1, ids.count)
                    if next < ids.count { start() }
                }
            }
            analysis = nil
            propose(.breath, Set(tracks.filter { t in t.engineID.map(good.contains) ?? false }.map(\.id)))
            if !failed.isEmpty { message = "No se pudieron analizar \(failed.count) canales: \(failed[0])" }
        }
    }

    // MARK: Exportar

    /// Guardado aparte: si la ventana leyera `tracks`, cada paso de una perilla la rehacía entera.
    var canExport: Bool { !isDemo && loaded }
    private(set) var loaded = false
    func startExport() { if canExport, !locked, export == nil { export = Export(self) } }
    /// Todo lo pedido ya está en el motor.
    func settled(unless stop: () -> Bool = { false }) async {
        while loading > 0 || !aligner.pending.isEmpty || !arranger.idle { if stop() { return }; try? await Task.sleep(for: .milliseconds(30)) }
        await renderer.delivered()
    }

    // MARK: Sesión

    var title: String { file.map { $0.deletingPathExtension().lastPathComponent + (dirty ? " •" : "") } ?? (dirty ? "Sin guardar •" : "PipoBox") }
    /// No se está exportando ni abriendo nada.
    var free: Bool { !locked && export == nil && loading == 0 }
    var missingText: String {
        let names = missing.map { URL(filePath: $0.track.path).lastPathComponent }
        return "No encontré:\n" + names.prefix(10).joined(separator: "\n") + (names.count > 10 ? "\ny \(names.count - 10) más" : "") + "\nSi guardás sin ellos, se conservan en la sesión."
    }
    /// Lo que va al archivo: los canales presentes y, en su lugar, los que faltan.
    private func content() -> SessionContent {
        var list: [(id: Int, track: SessionTrack)] = tracks.compactMap { t in
            t.url.map { (t.id, SessionTrack(path: $0.path, relative: nil, name: t.name, group: t.group, chain: t.chain, mute: t.mute, solo: t.solo, edits: t.edits, phrasing: t.phrasing, oldAlign: t.oldAlign ? true : nil)) }
        }
        for m in missing {
            var t = m.track; if group(t.group) == nil { t.group = ChannelGroup.none } // su grupo pudo borrarse
            list.insert((m.id, t), at: min(m.position, list.count))
        }
        // Los rellenos apuntan a un canal por su lugar en el archivo (al abrir, ese es su número).
        let place = Dictionary(list.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let out = list.map { item in
            var t = item.track
            if tracks.contains(where: { $0.id == item.id }) { for k in (t.phrasing?.phrases ?? []).indices { if let f = t.phrasing!.phrases[k].fill { t.phrasing!.phrases[k].fill!.track = place[f.track] ?? -1 } } }
            return t
        }
        var saved = groups
        for i in saved.indices { saved[i].guide = saved[i].guide.flatMap { place[$0] } }
        return SessionContent(tracks: out, groups: saved, guide: list.firstIndex { $0.id == guide }, bleed: list.firstIndex { $0.id == bleedFrom }, alignGuides: alignGuides ? true : nil)
    }
    /// Hay algo que guardar. Una mesa vacía no.
    var canSave: Bool { !isDemo && (count > 0 || !missing.isEmpty) }
    private func touched() { let d = !isDemo && !(tracks.isEmpty && missing.isEmpty) && content() != saved; if d != dirty { dirty = d } }
    /// Se descartan los cambios: ya no preguntar.
    func discard() { saved = content(); dirty = false }

    /// false si no se pudo o no hay nada que guardar.
    @discardableResult func save(to url: URL) -> Bool {
        guard canSave else { return false }
        let c = content()
        do { try SessionFile(c, at: url, zoom: zoom, offset: offset, rowHeight: rowHeight, layout: layout.rawValue, workspace: workspace.rawValue).write(to: url) }
        catch { message = "No se pudo guardar la sesión: \(error.localizedDescription)"; return false }
        file = url; saved = c; dirty = false
        return true
    }
    /// Vuelve al punto de partida: la mesa vacía.
    func reset() {
        guard free else { return }
        replace([], groups: [], guide: 0, demo: false)
    }
    private func replace(_ new: [Track], groups g: [ChannelGroup], guide lead: Int, bleed: Int = -1, demo: Bool, missing lost: [Missing] = [], file url: URL? = nil, alignGuides together: Bool = false) {
        if head.playing { togglePlay() }
        hearing = nil; resetAlign(); past = []; future = []; cache = [:]; audition = false; analyzed = [:]; skipped = []; found = [:]; stale = false; range = nil
        chosenEdits = []; focusTrack = nil; pauseCache = [:]; proposalCache = [:]; stopAt = nil
        nextEdit = (new.flatMap { $0.edits.map(\.id) } + lost.flatMap { ($0.track.edits ?? []).map(\.id) }).max().map { $0 + 1 } ?? 1
        isDemo = demo; missing = lost; file = url; groups = g; guide = lead; alignGuides = together; bleedFrom = bleed; repaired = [:]
        nextGroup = max(ChannelGroup.initial.count, (g.map(\.id).max() ?? 0) + 1)
        selected = Set(new.map(\.id)); tracks = new
        zoom = 1; views.clear(); zoomBack = nil; daw = nil; rewind(); discard()
    }
    /// Abre los audios en segundo plano. Cada resultado queda en su lugar.
    private func load(_ urls: [URL]) async -> [Result<(Int32, Peaks), EngineError>] {
        guard !urls.isEmpty, let engine = openEngine() else { return urls.map { _ in .failure(EngineError(text: "Sin motor de audio")) } }
        loading += 1; renderer.opening(add: urls.count)
        defer { loading -= 1; renderer.openingDone(urls.count) }
        var out: [Result<(Int32, Peaks), EngineError>] = []
        for u in urls { out.append(await Self.load(u, engine)); renderer.openedOne() }
        return out
    }
    private static func load(_ u: URL, _ engine: AudioEngine) async -> Result<(Int32, Peaks), EngineError> {
        await Task.detached { () -> Result<(Int32, Peaks), EngineError> in
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            do {
                let id = try engine.add(u)
                do { return .success((id, try Peaks.read(u))) }
                catch { engine.remove(id); return .failure(EngineError(text: "No se pudo dibujar: \(u.lastPathComponent)")) }
            } catch { return .failure(error as? EngineError ?? EngineError(text: u.lastPathComponent)) }
        }.value
    }
    private func track(_ id: Int, _ s: SessionTrack, _ e: Int32, _ p: Peaks, _ url: URL, old: Bool) -> Track {
        let edits = s.edits ?? EditPlan.legacy(cuts: s.cuts ?? [], soft: s.soft ?? [], auto: [], rule: s.chain.silence).map { Edit(id: newEdit(), kind: $0.0, shape: $0.1, origin: $0.1) }
        var t = Track(id: id, name: s.name, group: s.group, peaks: p, chain: s.chain, mute: s.mute, solo: s.solo, edits: edits, engineID: e, url: url)
        t.phrasing = s.phrasing; t.oldAlign = s.oldAlign ?? (old && s.chain.on.contains(.align))
        return t
    }
    /// Abre una sesión. Si el archivo no sirve, no toca nada.
    @discardableResult func open(_ url: URL) async -> Bool {
        guard free else { return false }
        let doc: SessionFile
        do { doc = try SessionFile.read(url) }
        catch { message = (error as? SessionError)?.text ?? "No se pudo abrir \(url.lastPathComponent): \(error.localizedDescription)"; return false }
        locked = true; defer { locked = false }
        let urls = doc.tracks.map { $0.url(from: url) }, present = urls.indices.filter { urls[$0] != nil }
        let loaded = await load(present.map { urls[$0]! })
        var made: [Track] = [], lost: [Missing] = [], errors: [String] = [], results = Dictionary(uniqueKeysWithValues: zip(present, loaded))
        for (i, s) in doc.tracks.enumerated() {
            switch results.removeValue(forKey: i) {
            case .success(let (e, p)): made.append(track(i, s, e, p, urls[i]!, old: doc.version < 4))
            case .failure(let e): errors.append(e.text); lost.append(Missing(id: i, position: i, track: s, old: doc.version < 4))
            case nil: lost.append(Missing(id: i, position: i, track: s, old: doc.version < 4))
            }
        }
        replace(made, groups: doc.groups, guide: doc.guide ?? -1, bleed: doc.bleed ?? -1, demo: false, missing: lost, file: url, alignGuides: doc.alignGuides ?? false)
        await migrateAuto(); discard(); stale = false
        zoom = doc.zoom.clamped(Self.minZoom, TimeMap.maxZoom(duration)); setOffset(doc.offset)
        rowHeight = doc.rowHeight.clamped(Self.heights.lowerBound, Self.heights.upperBound)
        layout = Layout(rawValue: doc.layout) ?? .all; workspace = Workspace(rawValue: doc.workspace) ?? .classic
        if !errors.isEmpty { message = (errors + (lost.count > errors.count ? [missingText] : [])).joined(separator: "\n") } else if !lost.isEmpty { askMissing = true }
        return true
    }
    /// El silencio automático de las sesiones viejas pasa a ediciones, calculadas con su regla sobre el audio ya arreglado.
    private func migrateAuto() async {
        guard let engine, tracks.contains(where: \.chain.autoSilence) else { return }
        await settled()
        var list = tracks
        for i in list.indices where list[i].chain.autoSilence {
            let t = list[i], rule = t.chain.silence
            guard let e = t.engineID else { continue }
            let d = engine.info(e).map { $0.duration } ?? t.peaks.duration
            let auto = EditPlan.silences(engine.silences(e, below: rule.below, longer: rule.longerThan), duration: d, rule: rule)
            let all = EditPlan.legacy(cuts: t.edits.filter { $0.kind == .manual }.map(\.span), soft: t.edits.filter { $0.kind == .breath }.map(\.span), auto: auto, rule: rule)
            list[i].edits = all.map { Edit(id: newEdit(), kind: $0.0, shape: $0.1, origin: $0.1) }
            list[i].chain.autoSilence = false; list[i].appliedSilence = rule
        }
        tracks = list
    }
    /// Busca en una carpeta (y sus subcarpetas) los audios que faltan, por nombre.
    func locate(in folder: URL) async {
        guard free, !missing.isEmpty else { return }
        locked = true; defer { locked = false }
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)?.allObjects.compactMap { $0 as? URL } ?? []
        let byName = Dictionary(grouping: files) { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
        let hits: [(Missing, URL)] = missing.compactMap { m in
            let wanted = URL(filePath: m.track.path), all = byName[wanted.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()] ?? []
            return (all.first { $0.deletingLastPathComponent().lastPathComponent == wanted.deletingLastPathComponent().lastPathComponent } ?? all.first).map { (m, $0) }
        }
        let loaded = await load(hits.map(\.1))
        var new = tracks, left = missing
        for ((m, u), r) in zip(hits, loaded) { // en orden de posición
            guard case .success(let (e, p)) = r else { continue }
            new.insert(track(m.id, m.track, e, p, u, old: m.old), at: min(m.position, new.count)); left.removeAll { $0.id == m.id }
        }
        past = []; future = []; missing = left; selected = Set(new.map(\.id)); tracks = new
        await migrateAuto()
        if !left.isEmpty { message = "Siguen faltando \(left.count) audios. Quedan guardados en la sesión." }
    }

    // MARK: Presets

    func editLibrary(_ f: (inout PresetLibrary) -> Void) {
        f(&library)
        guard libraryReadable else { message = "El preset sirve hasta cerrar la app: no se guarda para no pisar tu archivo, que no se pudo leer."; return }
        do { try library.save() } catch { message = "No se pudo guardar el preset: \(error.localizedDescription)" }
    }

    // MARK: Tiempo y zoom

    static let minZoom = TimeMap.minZoom, heights = 30.0...150.0
    func setOffset(_ s: Double) { offset = s.clamped(0, max(0, duration - span)) }
    func seek(_ t: Double) { head.time = t.clamped(0, count > 0 ? duration : 0); live?.seek(head.time) }
    func rewind() { head.time = 0; live?.seek(0); setOffset(0) }
    func togglePlay() {
        guard count > 0 || head.playing else { return }
        timer?.invalidate()
        if head.playing { head.playing = false; stopAt = nil; align_.loop = nil; live?.pause(); return }
        stopAt = nil
        if live != nil, !deviceReady { message = "No hay salida de audio abierta."; return }
        if head.time >= duration { rewind() }
        head.playing = true; live?.play()
        if live != nil { startMeter() }
        var last = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self else { return }
                let now = Date(), step = now.timeIntervalSince(last); last = now
                if let live { // el motor solo se detiene solo al llegar al final
                    head.time = live.isPlaying ? min(live.position, duration) : duration
                } else { head.time = min(head.time + step, duration) }
                if let l = align_.loop, head.time >= l.upperBound || head.time >= duration { seek(l.lowerBound) }
                else if head.time >= duration || head.time >= stopAt ?? .infinity { togglePlay() } else if !visible.contains(head.time) { setOffset(head.time) }
            }
        }
    }

    var hasAudio: Bool { live != nil }
    /// Lee el motor mientras suena y deja caer el nivel al parar.
    private func startMeter() {
        meterTask?.cancel(); meter.over = false; _ = engine?.masterPeak()
        meterTask = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled, let engine else { return }
                let now = Date(); meter.feed(head.playing ? engine.masterPeak() : 0, now.timeIntervalSince(last)); last = now
                if !head.playing, meter.db <= -60 { return }
            }
        }
    }

    // MARK: Archivos

    /// Suma audios. En desarrollo, los primeros reemplazan al ejemplo.
    @discardableResult func add(_ urls: [URL]) -> Task<Void, Never> {
        let urls = locked || export != nil ? [] : urls
        if !urls.isEmpty { _ = openEngine() }
        loading += urls.isEmpty ? 0 : 1
        return Task {
            guard !urls.isEmpty else { return }
            defer { loading -= 1 }
            var new: [(String, Peaks)] = [], ids: [Int32] = [], files: [URL] = [], failed: [String] = []
            for (u, r) in zip(urls, await load(urls)) {
                switch r {
                case .success(let (id, p)): new.append((u.deletingPathExtension().lastPathComponent, p)); ids.append(id); files.append(u.standardizedFileURL)
                case .failure(let e): failed.append(e.text)
                }
            }
            if !failed.isEmpty { message = failed.joined(separator: "\n") }
            guard !new.isEmpty else { return }
            insert(new, engineIDs: ids, urls: files)
        }
    }
    /// Grupo según el nombre del archivo.
    static func group(of name: String) -> Int {
        let n = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).uppercased()
        let words = [("SOPRANO", 1), ("CONTRA", 2), ("TENOR", 3), ("BAJO", 4), ("SOLISTA", 0), ("SOLIOSTA", 0)]
        return words.first { n.contains($0.0) }?.1 ?? 5
    }
    func insert(_ new: [(String, Peaks)], engineIDs: [Int32] = [], urls: [URL] = []) {
        let c = Self.startChain, first = isDemo ? 0 : max(tracks.map(\.id).max() ?? -1, missing.map(\.id).max() ?? -1) + 1
        // En proyectos propios solo existen los grupos que hacen falta.
        var list = isDemo ? [] : groups
        let made = new.enumerated().map { i, n in
            let wanted = ChannelGroup.initial[Self.group(of: n.0)]
            let g = list.first { $0.id == wanted.id } ?? list.first { $0.name == wanted.name } ?? wanted
            if !list.contains(g) { list.append(g) }
            return Track(id: first + i, name: n.0, group: g.id, peaks: n.1, chain: c, engineID: engineIDs.indices.contains(i) ? engineIDs[i] : nil, url: urls.indices.contains(i) ? urls[i] : nil)
        }
        if isDemo { list.sort { $0.id < $1.id } }
        if head.playing { togglePlay() }
        if isDemo { past = []; future = []; cache = [:]; groups = list; guide = first; bleedFrom = -1; isDemo = false; tracks = made; zoom = 1; rewind() }
        else {
            changeDesk { d in if !d.tracks.contains(where: { $0.id == d.guide }) { d.guide = first }; d.tracks += made; d.groups = list }
            live?.seek(head.time)
        }
        // Un id pudo ser de un canal quitado: nada de su análisis vale para el nuevo.
        proposalCache = [:]
        for t in made { pauseCache[t.id] = nil; for k in analyzed.keys { analyzed[k]?.remove(t.id) } }
        range = nil; selected = Set(made.map(\.id))
    }
}
