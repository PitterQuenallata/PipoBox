import Combine
import CPipoBox
import SwiftUI

/// Las vistas con eje de tiempo: la rueda y el pellizco acercan en el instante que está bajo el puntero.
@MainActor protocol TimeSpace: NSView {
    var shown: ClosedRange<Double> { get }
}
@MainActor enum TimeSpaces {
    private static let all = NSHashTable<NSView>.weakObjects()
    static func add(_ v: NSView) { all.add(v) }
    /// El instante bajo el puntero de ese evento, si está sobre alguna.
    static func time(_ e: NSEvent) -> Double? {
        for case let v as any TimeSpace in all.allObjects where v.window === e.window && !v.isHiddenOrHasHiddenAncestor {
            let p = v.convert(e.locationInWindow, from: nil)
            if v.visibleRect.contains(p), p.x >= 0, p.x <= v.bounds.width {
                return TimeMap.time(x: p.x, width: v.bounds.width, offset: v.shown.lowerBound, span: v.shown.upperBound - v.shown.lowerBound)
            }
        }
        return nil
    }
}

/// Onda nativa. Se redibuja solo si cambia el resultado o el tramo visible; el cursor y la selección son capas que se mueven.
struct WaveSurface: NSViewRepresentable {
    let model: DeskModel, track: Track, data: Rendered, visible: ClosedRange<Double>, selection: ClosedRange<Double>?
    let color: UInt32, processed: Bool, detailed: Bool, style: WaveStyle, aligned: Bool, tall: Double, classic: ClassicLook?
    var sent = 0, live = false // Clásica: cambio que ya suena; `live`: la onda entera todavía no llegó
    func makeNSView(context: Context) -> WaveView { WaveView(model) }
    func updateNSView(_ v: WaveView, context: Context) { v.show(self) }
}

final class WaveView: NSView, TimeSpace {
    private enum Drag { case select(Double), edge(WaveMark, Bool), fade(WaveMark, Bool), depth(WaveMark, CGFloat), body(WaveMark, Double), threshold(Double, CGFloat), zoom(Double) }
    private let model: DeskModel
    private(set) var now: WaveSurface?
    private var follow: AnyCancellable?, drag: Drag?
    private let head = CALayer(), selection = CALayer(), chip = CATextLayer()
    private var painting = false, stale = false
    private var moved = false // se arrastró: ya no es un clic
    private var inverted: (image: IOSurface, visible: ClosedRange<Double>)?
    private(set) var painted: ObjectIdentifier? // los datos de lo que hay en pantalla
    private(set) var paints = 0
    var busy: Bool { painting || needsDisplay || layer?.needsDisplay() == true }
    private var eventCache: (data: ObjectIdentifier, events: [ClosedRange<Double>])?

    init(_ m: DeskModel) {
        model = m
        super.init(frame: .zero)
        wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay
        chip.fontSize = 10; chip.foregroundColor = Palette.onGold.cgColor; chip.backgroundColor = Palette.gold.cgColor
        chip.cornerRadius = 4; chip.alignmentMode = .center; chip.font = NSFont.systemFont(ofSize: 10, weight: .semibold); chip.isHidden = true
        // Sin animaciones implícitas y sin transacciones propias: todas las ondas viajan juntas a la pantalla.
        for l in [selection, head, chip] { l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull()]; layer?.addSublayer(l) }
        layer?.masksToBounds = true
        tint()
        follow = m.head.moved.sink { [weak self] t in self?.placeHead(t) }
        setAccessibilityElement(true); setAccessibilityRole(.image)
        TimeSpaces.add(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    var shown: ClosedRange<Double> { now?.visible ?? 0...1 }
    private var look: ClassicPalette? { now?.classic.map { _ in .theme(dark: effectiveAppearance.isDark) } }
    private var fill: Double { now?.classic != nil ? WavePaint.classicFill : WavePaint.fill(now?.detailed ?? false) }
    /// Los colores de las capas no cambian solos con la apariencia.
    private func tint() {
        let p = look
        effectiveAppearance.performAsCurrentDrawingAppearance {
            head.backgroundColor = p.map { ClassicPalette.color($0.cursor).cgColor } ?? Palette.text.cgColor
            selection.backgroundColor = Palette.wash(0.2).cgColor
            layer?.backgroundColor = p.map { ClassicPalette.color($0.back).cgColor }
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint(); needsDisplay = true; place() }
    /// Mover una capa también pide acomodar la vista: solo hay que repintar si cambió el tamaño.
    override func setFrameSize(_ s: NSSize) {
        let changed = s != frame.size
        super.setFrameSize(s)
        if changed { needsDisplay = true; place() }
    }

    func show(_ n: WaveSurface) {
        let o = now; now = n
        if o == nil || o!.track.id != n.track.id || (o!.data !== n.data && (n.processed || o!.data.removed != nil || n.data.removed != nil)) || o!.visible != n.visible
            || o!.processed != n.processed || o!.color != n.color || o!.detailed != n.detailed || o!.style != n.style || o!.aligned != n.aligned
            || o!.classic != n.classic || o!.tall != n.tall || o!.sent != n.sent || o!.live != n.live || n.classic != nil && n.selection != nil && inverted == nil { needsDisplay = true }
        if o?.classic != n.classic { inverted = nil; tint() }
        model.renderer.front = model.layout == .one ? n.track.engineID : nil
        if o?.visible != n.visible || o?.selection != n.selection || o?.style != n.style || o?.classic != n.classic { place() }
    }
    private var span: Double { shown.upperBound - shown.lowerBound }
    private func x(_ t: Double) -> Double { TimeMap.x(t, width: bounds.width, offset: shown.lowerBound, span: span) }
    private func placeHead(_ t: Double) { head.frame = CGRect(x: x(t), y: 0, width: 1, height: bounds.height) }
    private var thresholdY: Double {
        let mid = bounds.height / 2, amp = mid * fill * (now?.tall ?? 1)
        return mid - min(mid, Preview.lin(now?.style.threshold ?? 0) * amp)
    }
    private func place() {
        placeHead(model.head.time)
        selection.isHidden = now?.selection == nil
        if let s = now?.selection {
            selection.frame = CGRect(x: x(s.lowerBound), y: 0, width: max(1, x(s.upperBound) - x(s.lowerBound)), height: bounds.height)
            // Clásica: la capa recorta la imagen invertida, así arrastrar no repinta.
            if let i = inverted, now?.classic != nil {
                let all = i.visible.upperBound - i.visible.lowerBound
                selection.contents = i.image; selection.backgroundColor = nil
                selection.contentsRect = CGRect(x: (s.lowerBound - i.visible.lowerBound) / all, y: 0, width: (s.upperBound - s.lowerBound) / all, height: 1)
            } else if selection.contents != nil { selection.contents = nil; tint() }
        }
        if let th = now?.style.threshold, bounds.height > 40 {
            chip.isHidden = false; chip.contentsScale = window?.backingScaleFactor ?? 2; chip.string = "Umbral \(th.text(0)) dB  ↕"
            chip.frame = CGRect(x: 6, y: (thresholdY - 18).clamped(11, max(11, bounds.height - 16)), width: 110, height: 14)
        } else { chip.isHidden = true }
    }

    // MARK: Dibujo

    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }

    /// Tramos a pedido (hasta muestra por muestra). Devuelve lo que haya y pide lo que falta.
    private func detail(_ n: WaveSurface, what: UInt32, width: Int, version: AnyHashableSendable) -> Series? {
        guard let p = n.track.peaks.fine else { return nil }
        let key = ViewStore.Key(id: n.track.id, what: what)
        var request: ViewStore.Request?
        if let need = ViewPlan.need(visible: n.visible, width: width, sampleRate: p.sampleRate, duration: p.duration, version: version, have: model.views.tiles[key]) {
            request = .init(start: need.start, end: need.end, columns: need.columns, version: version,
                            make: ViewSource.make(model.engine, n.track.engineID, n.track.url, what))
        }
        let t = model.views.tile(key, request, for: self) { [weak self] in self?.needsDisplay = true }
        // Lo viejo del mismo audio sirve estirado mientras llega lo nuevo.
        return t.flatMap { $0.version.b == version.b ? $0.series : nil }
    }

    /// Todo lo que se pinta, armado en el hilo principal (es poco).
    func job(width w: Int, height h: Int, scale: Double) -> WaveJob? {
        guard let n = now, w > 1, h > 1 else { return nil }
        let dark = effectiveAppearance.isDark, hex = dark ? n.color : Palette.readable(n.color), style = n.style
        var job = WaveJob(data: n.data, visible: n.visible, w: w, h: h, scale: scale)
        job.color = SIMD3(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255))
        job.light = !dark; job.classic = look; job.unit = n.classic?.unit ?? .db; job.invert = n.classic != nil && n.selection != nil
        job.processed = n.processed; job.detailed = n.detailed; job.aligned = n.aligned; job.tall = n.tall
        let per = (n.visible.upperBound - n.visible.lowerBound) / Double(w), audio = n.track.url?.absoluteString ?? ""
        if let p = n.track.peaks.fine, per < 1 / p.levels[0].rate {
            // Con arreglos o alineado, el motor tiene otro audio: se pide de nuevo.
            let repair = n.track.engineID.flatMap { model.repaired[$0] }.map { String(describing: $0.to).hashValue } ?? 0
            job.original = detail(n, what: UInt32(PB_VIEW_ORIGINAL), width: w, version: .init(repair, audio))
        }
        // Clásica: mientras llega la onda entera (se cancela con cada cambio), lo visible se calcula aparte: el corte se ve ya.
        if per * n.data.source.rate < 1 || n.live, n.track.engineID != nil {
            let version = AnyHashableSendable(ObjectIdentifier(n.data).hashValue &+ n.sent, audio)
            if n.processed { job.proc = detail(n, what: UInt32(PB_VIEW_PROCESSED), width: w, version: version) }
            if n.classic == nil, let r = n.data.removed, let flag = AudioEngine.flag(r.tool) { job.removed = detail(n, what: flag, width: w, version: version) }
        }
        job.marks = style.marks; job.dim = style.dim; job.handles = style.editable
        job.threshold = style.threshold; job.reduction = style.reduction && n.processed
        job.events = n.classic == nil ? events : []
        return job
    }
    /// Cada cosa que la herramienta abierta quitó.
    var events: [ClosedRange<Double>] {
        guard let n = now, n.classic == nil, let r = n.data.removed else { return [] }
        if eventCache?.data != ObjectIdentifier(n.data) {
            let rate = n.data.source.rate
            var v = r.db, floor: Float = 1
            if v.isEmpty { v = zip(r.up, r.down).map { max($0, $1) }; floor = Self.removedFloor }
            eventCache = (ObjectIdentifier(n.data), Events.find(v, rate: rate, floor: floor))
        }
        return eventCache!.events
    }
    /// −60 dB: menos que esto no se oye y no se marca.
    nonisolated static let removedFloor: Float = 0.001

    /// Cada onda se pinta en otro núcleo. Si cambia mientras tanto, al terminar se pinta solo lo último.
    override func updateLayer() {
        let scale = window?.backingScaleFactor ?? 2
        if painting { stale = true; return }
        guard let job = job(width: Int(bounds.width * scale), height: Int(bounds.height * scale), scale: scale) else { return }
        painting = true
        DispatchQueue.global(qos: .userInteractive).async {
            let from = CACurrentMediaTime(), (image, other) = job.classic == nil ? (WavePaint.paint(job), nil) : WavePaint.paintClassic(job)
            PaintClock.shared.add(CACurrentMediaTime() - from)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                layer?.contentsScale = scale; layer?.contents = image
                painted = ObjectIdentifier(job.data); paints += 1
                if job.classic != nil { inverted = other.map { ($0, job.visible) }; place() }
                painting = false
                if stale { stale = false; needsDisplay = true }
            }
        }
    }

    // MARK: Ratón: clic mueve el cursor, arrastrar selecciona, bordes y fundidos se arrastran, pellizcar hace zoom

    private func time(_ e: NSEvent) -> Double {
        TimeMap.time(x: convert(e.locationInWindow, from: nil).x, width: bounds.width, offset: shown.lowerBound, span: span).clamped(0, model.duration)
    }
    /// Qué se agarra en ese punto: el umbral, o algo de una edición.
    private func grab(_ p: CGPoint) -> Drag? {
        guard let n = now else { return nil }
        if n.style.threshold != nil, !chip.isHidden, chip.frame.insetBy(dx: -4, dy: -4).contains(p) || abs(p.y - thresholdY) < 3 && abs(p.y - bounds.height / 2) > 6 {
            return .threshold(n.style.threshold!, p.y)
        }
        guard n.style.editable else { return nil }
        var body: Drag?
        // La elegida manda sobre las demás.
        let order = n.style.marks.filter { $0.state == .chosen } + n.style.marks.filter { $0.isEdit && $0.state != .chosen }.reversed()
        for m in order {
            let s = m.shape, a = x(s.start), b = x(s.end)
            if p.x < a - 5 || p.x > b + 5 { continue }
            let k = min(1, (s.end - s.start) / max(1e-9, (s.fadeIn + s.fadeOut) / 1000)), out = x(s.start + s.fadeOut / 1000 * k), back = x(s.end - s.fadeIn / 1000 * k)
            if b - a > 14, p.y < WavePaint.lane + 12, p.y >= WavePaint.lane - 3, m.state != .off {
                if abs(p.x - out) < 5 { return .fade(m, false) }
                if abs(p.x - back) < 5 { return .fade(m, true) }
            }
            if abs(p.x - a) < 5 { return .edge(m, false) }
            if abs(p.x - b) < 5 { return .edge(m, true) }
            // La parte quieta de la curva: arrastrarla cambia la profundidad.
            if b - a > 14, p.x > out, p.x < back, abs(p.y - WavePaint.gainY(s.depth <= -80 ? 0 : Preview.lin(s.depth), height: bounds.height)) < 5 { return .depth(m, p.y) }
            if body == nil, p.x >= a, p.x <= b { body = .body(m, 0) }
        }
        return body
    }
    /// La propuesta bajo ese instante, si la hay.
    private func proposal(at t: Double) -> WaveMark? { now?.style.marks.last { !$0.isEdit && $0.shape.span.contains(t) } }
    private func pick(_ m: WaveMark, _ e: NSEvent) {
        guard let id = now?.track.id else { return }
        let command = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        if !command, !shift, model.chosenEdits.contains(m.id) { return } // arrastrar no suelta las otras
        model.choose(m.id, in: id, command: command, shift: shift)
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(nil) // termina de editar un nombre
        guard let n = now else { return }
        let p = convert(e.locationInWindow, from: nil), t = time(e)
        moved = false
        if model.zoomTool { drag = .zoom(t); model.range = nil; return }
        if p.y <= WavePaint.lane + 1, !events.isEmpty {
            let near = events.min { abs(x(($0.lowerBound + $0.upperBound) / 2) - p.x) < abs(x(($1.lowerBound + $1.upperBound) / 2) - p.x) }!
            if p.x > x(near.lowerBound) - 6, p.x < max(x(near.upperBound), x(near.lowerBound) + 3) + 6 { model.go(to: near); return }
        }
        let hit = e.modifierFlags.contains(.option) ? nil : grab(p) // ⌥: seleccionar aunque haya una edición
        switch hit {
        case .edge(let m, _), .fade(let m, _), .depth(let m, _): drag = hit; model.range = nil; pick(m, e)
        case .threshold: drag = hit
        default:
            // Clásica: doble clic elige lo visible y Shift extiende.
            if n.classic != nil, e.clickCount == 2 { model.range = TimeSelection(track: n.track.id, span: max(0, shown.lowerBound)...min(model.duration, shown.upperBound)); drag = nil; return }
            if n.classic != nil, e.modifierFlags.contains(.shift) {
                let a = DeskModel.anchor(for: t, range: model.range?.track == n.track.id ? model.range?.span : nil, cursor: model.head.time)
                drag = .select(a); model.range = TimeSelection(track: n.track.id, span: min(a, t)...max(a, t)); return
            }
            // Una propuesta se descarta o recupera con un clic.
            if let m = proposal(at: t) { drag = nil; model.skip(m.key); return }
            if case .body(let m, _) = hit {
                model.range = nil; pick(m, e); model.seek(t)
                if e.clickCount == 2 { model.go(to: m.shape.span); drag = nil; return }
                drag = .body(m, t)
            } else {
                if n.style.editable { model.chosenEdits = [] }
                drag = .select(t); model.range = nil; model.seek(t)
            }
        }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let id = now?.track.id, let drag else { return }
        let t = time(e), p = convert(e.locationInWindow, from: nil), least = TimeMap.minSpan
        switch drag {
        case .select(let a), .zoom(let a):
            guard model.dragging || abs(x(t) - x(a)) > 3 else { return }
            model.dragging = true; model.range = TimeSelection(track: id, span: min(a, t)...max(a, t))
        case .edge(let m, let end):
            model.reshape([m.id], "borde \(m.id) \(end)") { if end { $0.end = max($0.start + least, t) } else { $0.start = min($0.end - least, t) } }
        case .fade(let m, let fadeIn):
            let s = m.shape, ms = ((fadeIn ? s.end - t : t - s.start) * 1000).clamped(0, (s.end - s.start) * 1000)
            model.reshape([m.id], "fundido \(m.id) \(fadeIn)") { if fadeIn { $0.fadeIn = ms.rounded() } else { $0.fadeOut = ms.rounded() } }
        case .depth(let m, let y):
            guard moved || abs(p.y - y) > 2 else { return }
            moved = true
            model.reshape([m.id], "profundidad \(m.id)") { $0.depth = (m.shape.depth + Double(y - p.y) * 0.5).rounded() }
        case .body(let m, let from):
            guard moved || abs(x(t) - x(from)) > 3 else { return }
            moved = true
            let len = m.shape.end - m.shape.start, a = (m.shape.start + t - from).clamped(0, max(0, model.duration - len))
            model.reshape([m.id], "mover \(m.id)") { $0.start = a; $0.end = a + len }
        case .threshold(let from, let y):
            model.setThreshold((from + Double(y - p.y) * 0.25).rounded().clamped(-80, 0))
        }
    }
    override func mouseUp(with e: NSEvent) {
        if case .zoom = drag {
            if let r = model.range?.span, model.dragging { model.go(to: r, pad: 0); model.range = nil } else { model.zoom(by: e.modifierFlags.contains(.option) ? 0.5 : 2, at: time(e)) }
        }
        drag = nil; model.dragging = false
    }
    override func rightMouseDown(with e: NSEvent) {
        let t = time(e)
        let m = now?.style.editable == true ? now?.style.marks.last(where: { $0.isEdit && $0.shape.span.contains(t) }) : nil
        if now?.classic != nil {
            if let m, let n = now, !model.chosenEdits.contains(m.id) { model.choose(m.id, in: n.track.id) }
            NSMenu.popUpContextMenu(classicMenu(m), with: e, for: self); return
        }
        guard let n = now, let m else { super.rightMouseDown(with: e); return }
        if !model.chosenEdits.contains(m.id) { model.choose(m.id, in: n.track.id) }
        NSMenu.popUpContextMenu(menu(for: m), with: e, for: self)
    }
    /// Lo habitual y, sobre una edición, lo de siempre.
    func classicMenu(_ m: WaveMark?) -> NSMenu {
        let menu = NSMenu(), has = model.range != nil
        menu.autoenablesItems = false
        for (title, action, on) in [("Silenciar", #selector(silenceSelection), has), ("Acercar a la selección", #selector(zoomSelection), has), ("Ver todo", #selector(seeAll), true)] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self; i.isEnabled = on; menu.addItem(i)
        }
        if let m {
            menu.addItem(.separator())
            let more = self.menu(for: m)
            for i in more.items { more.removeItem(i); menu.addItem(i) }
        }
        return menu
    }
    @objc private func silenceSelection() { if let r = model.range { model.silenceRange(in: [r.track]) } }
    @objc private func zoomSelection() { if let r = model.range?.span { model.go(to: r, pad: 0) } }
    @objc private func seeAll() { model.showAll() }
    private func menu(for m: WaveMark) -> NSMenu {
        let menu = NSMenu(), edit = now?.track.edits.first { $0.id == m.id }
        func add(_ title: String, _ action: Selector) { let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self; menu.addItem(i) }
        add(edit?.on == false ? "Activar" : "Desactivar", #selector(toggleChosen))
        if edit?.touched == true && edit?.origin != nil { add("Restaurar lo propuesto", #selector(restoreChosen)) }
        if edit?.kind != .manual { add("Convertir en manual", #selector(manualChosen)) }
        add("Borrar", #selector(deleteChosen))
        return menu
    }
    @objc private func toggleChosen() { model.toggleEdits(model.chosenEdits) }
    @objc private func restoreChosen() { model.restoreEdits(model.chosenEdits) }
    @objc private func manualChosen() { model.makeManual(model.chosenEdits) }
    @objc private func deleteChosen() { model.deleteEdits(model.chosenEdits) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if model.zoomTool { NSCursor.crosshair.set(); return }
        switch grab(p) {
        case .threshold: NSCursor.resizeUpDown.set()
        case .edge, .fade: NSCursor.resizeLeftRight.set()
        case .depth: NSCursor.resizeUpDown.set()
        case .body where proposal(at: TimeMap.time(x: p.x, width: bounds.width, offset: shown.lowerBound, span: span)) == nil: NSCursor.openHand.set()
        default: NSCursor.arrow.set()
        }
    }
    override func mouseExited(with e: NSEvent) { NSCursor.arrow.set() }
    override func magnify(with e: NSEvent) {
        model.zoom(by: 1 + e.magnification, at: TimeMap.time(x: convert(e.locationInWindow, from: nil).x, width: bounds.width, offset: shown.lowerBound, span: span))
    }
}

/// De dónde salen los tramos: el motor y, si no puede, el archivo original. Las pruebas ponen uno falso.
enum ViewSource {
    typealias Make = @Sendable (Double, Double, Int) -> Series?
    @MainActor static var make: (_ engine: AudioEngine?, _ id: Int32?, _ url: URL?, _ what: UInt32) -> Make = standard
    static func standard(_ engine: AudioEngine?, _ id: Int32?, _ url: URL?, _ what: UInt32) -> Make {
        { start, end, columns in
            if let engine, let id, let s = engine.view(id, what: what, start: start, end: end, columns: columns) { return s }
            guard what == UInt32(PB_VIEW_ORIGINAL), let url, let r = AudioFileRange.read(url, start: start, end: end) else { return nil }
            return ViewPlan.columns(r.samples, start: r.start, rate: r.rate, count: columns)
        }
    }
}

/// Cuánto tardan los dibujos (para `--medir`).
final class PaintClock: @unchecked Sendable {
    static let shared = PaintClock()
    private let lock = NSLock()
    private var t: [Double] = []
    func add(_ s: Double) { lock.withLock { if t.count < 20000 { t.append(s * 1000) } } }
    func take() -> [Double] { lock.withLock { defer { t = [] }; return t.sorted() } }
}

/// Cuánto baja el compresor a lo largo del tiempo.
struct ReductionLane: View, @MainActor Equatable {
    let data: Rendered, visible: ClosedRange<Double>
    static func == (a: Self, b: Self) -> Bool { a.data === b.data && a.visible == b.visible }
    var body: some View {
        Canvas { g, size in
            let n = max(2, Int(size.width)), rate = data.source.rate, per = (visible.upperBound - visible.lowerBound) * rate / Double(n)
            var p = Path(); p.move(to: .zero)
            for i in 0...n {
                let a = visible.lowerBound * rate + Double(i) * per
                p.addLine(to: CGPoint(x: Double(i), y: Peaks.sample(data.reduction, a, a + per).clamped(0, 14) / 14 * size.height))
            }
            p.addLine(to: CGPoint(x: size.width, y: 0)); p.closeSubpath()
            g.fill(p, with: .color(.goldInk))
        }
    }
}

/// Onda con el botón Silenciar sobre lo elegido.
struct WaveLane: View {
    @Environment(DeskModel.self) var model
    let track: Track
    var detailed = false

    var body: some View {
        let vis = model.visible, span = vis.upperBound - vis.lowerBound, range = model.range?.track == track.id ? model.range?.span : nil
        let classic = model.classic ? ClassicLook(unit: model.rulerUnit) : nil
        let data = model.rendered(track), wave = classic == nil ? nil : model.wave(track), sent = wave?.sent ?? 0
        WaveSurface(model: model, track: track, data: data, visible: vis, selection: range, color: model.hex(track),
                    processed: model.listen == .processed, detailed: detailed, style: model.style(track), aligned: model.aligned(track), tall: model.tall, classic: classic, sent: sent, live: sent > (wave?.drawn ?? 0) && (model.layout == .one || span <= 30)) // en «Todos», con la canción entera serían 7 cálculos de más
            .accessibilityLabel("Onda de \(track.name)")
            .overlay {
                if range != nil && !model.dragging && classic == nil {
                    GeometryReader { g in
                        let w = g.size.width, x = { (t: Double) in (t - vis.lowerBound) / span * w }
                        ZStack(alignment: .topLeading) {
                            Color.clear.allowsHitTesting(false)
                            if let r = range, !model.dragging {
                                Button("Silenciar") { model.silenceRange(in: [track.id]) }.buttonStyle(GoldButtonStyle()).fixedSize().shadow(color: .shade(), radius: 8, y: 3)
                                    .position(x: x((r.lowerBound + r.upperBound) / 2).clamped(50, max(50, w - 50)), y: g.size.height / 2)
                            }
                        }
                    }
                }
            }
            .clipped().opacity(model.audible(track) ? 1 : 0.3)
            .overlay(alignment: .topTrailing) { if let w = model.wave(track) { BusyBadge(wave: w, name: track.name) } }
    }
}

/// Señal de que la onda de un canal todavía se calcula. Lee solo `slow`: girar no redibuja la onda.
private struct BusyBadge: View {
    let wave: Wave, name: String
    var body: some View {
        if wave.slow {
            Spinner(size: 13).frame(width: 19, height: 19).background(Color.well, in: Circle())
                .padding(4).allowsHitTesting(false).accessibilityElement().accessibilityLabel("Aplicando cambios en \(name)")
        }
    }
}
