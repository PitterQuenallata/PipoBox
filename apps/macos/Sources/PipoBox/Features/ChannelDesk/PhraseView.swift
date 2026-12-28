import Combine
import SwiftUI

/// Color, ícono, borde y nombre de cada estado: se distinguen sin depender del color.
struct PhraseLook {
    let color: NSColor, icon: String, dash: [CGFloat], name: String
    static func of(_ q: Phrase) -> PhraseLook {
        if q.muted { return .init(color: Palette.soft, icon: "speaker.slash.fill", dash: [], name: "Silenciada") }
        if q.pinned { return .init(color: Palette.soft, icon: "lock.fill", dash: [], name: "No se mueve") }
        if q.fill != nil { return .init(color: Palette.proposal, icon: "waveform.badge.plus", dash: [], name: "Relleno") }
        if q.state == .missing { return .init(color: Palette.alert, icon: "circle.dashed", dash: [2, 3], name: q.approved ? "Queda vacío" : "Falta") }
        if q.touched { return .init(color: Palette.proposal, icon: "hand.point.up.left.fill", dash: [], name: "A mano") }
        if q.approved { return .init(color: Palette.meter, icon: "checkmark.circle.fill", dash: [], name: "Revisada") }
        switch q.state {
        case .doubt: return .init(color: Palette.goldInk, icon: "questionmark.circle.fill", dash: [6, 4], name: "Dudosa")
        case .nomatch: return .init(color: Palette.alert, icon: "xmark.octagon.fill", dash: [6, 4], name: "No coincide")
        case .extra: return .init(color: Palette.soft, icon: "plus.circle", dash: [2, 3], name: "De más")
        default: return .init(color: Palette.meter, icon: "checkmark", dash: [], name: "Acomodada")
        }
    }
}

/// La guía arriba (tenue) y el canal debajo, con sus frases. Comparten zoom y tiempo.
struct PhraseSurface: NSViewRepresentable {
    let model: DeskModel, track: Track, guide: Track?, visible: ClosedRange<Double>, pick: AlignState.Pick?, review: AlignState.Pick?
    let selection: ClosedRange<Double>?, color: UInt32, classic: Bool, original: Bool
    func makeNSView(context: Context) -> PhraseView { PhraseView(model) }
    func updateNSView(_ v: PhraseView, context: Context) { v.show(self) }
    /// Ocupa lo que quede: nunca pide alto propio (la tarjeta de revisar va debajo).
    func sizeThatFits(_ p: ProposedViewSize, nsView: PhraseView, context: Context) -> CGSize? {
        let s = p.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 160))
        return CGSize(width: min(s.width, 100_000), height: min(max(s.height, 90), 2000))
    }
}

final class PhraseView: NSView, TimeSpace {
    private enum Drag { case select(Double), move(Int, Double, Double), edge(Int, Bool), point(Int, Int) }
    private let model: DeskModel
    private(set) var now: PhraseSurface?
    private var drag: Drag?, follow: AnyCancellable?, moved = false
    private let head = CALayer(), selection = CALayer()

    init(_ m: DeskModel) {
        model = m
        super.init(frame: .zero)
        wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay
        for l in [selection, head] { l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]; l.zPosition = 1; layer?.addSublayer(l) }
        layer?.masksToBounds = true
        follow = m.head.moved.sink { [weak self] t in self?.placeHead(t) }
        TimeSpaces.add(self)
        setAccessibilityElement(true); setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    var shown: ClosedRange<Double> { now?.visible ?? 0...1 }
    func show(_ n: PhraseSurface) {
        now = n; needsDisplay = true; place()
        setAccessibilityLabel("Frases de \(n.track.name): " + model.alignSummary(of: [n.track]))
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true; place() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; place() }

    // MARK: Medidas

    private var span: Double { shown.upperBound - shown.lowerBound }
    private func x(_ t: Double) -> Double { TimeMap.x(t, width: bounds.width, offset: shown.lowerBound, span: span) }
    private func time(_ x: Double) -> Double { TimeMap.time(x: x, width: bounds.width, offset: shown.lowerBound, span: span) }
    private var guideArea: CGRect { CGRect(x: 0, y: 0, width: bounds.width, height: (bounds.height * 0.28).rounded()) }
    private var lane: CGRect { let y = guideArea.maxY + min(34, bounds.height * 0.09); return CGRect(x: 0, y: y, width: bounds.width, height: max(1, bounds.height - y)) }
    private func block(_ q: Phrase) -> CGRect { CGRect(x: x(q.at.start), y: lane.minY, width: max(2, x(q.at.end) - x(q.at.start)), height: lane.height) }
    private func pointY() -> Double { lane.maxY - 14 }
    private var phrasing: Phrasing? { now.flatMap { n in n.track.chain.on.contains(.align) ? n.track.phrasing : nil } }

    private func placeHead(_ t: Double) { head.frame = CGRect(x: x(t), y: 0, width: 1, height: bounds.height) }
    private func place() {
        effectiveAppearance.performAsCurrentDrawingAppearance { head.backgroundColor = Palette.text.cgColor; selection.backgroundColor = Palette.wash(0.16).cgColor }
        placeHead(model.head.time)
        selection.isHidden = now?.selection == nil
        if let s = now?.selection { selection.frame = CGRect(x: x(s.lowerBound), y: 0, width: max(1, x(s.upperBound) - x(s.lowerBound)), height: bounds.height) }
    }

    // MARK: Dibujo

    private func onsets(_ t: Track) -> [Double] {
        let key = "\(t.engineID ?? -1) \(t.id)"
        if let v = model.align_.lines[key] { return v }
        let v = Events.onsets(up: t.peaks.up, down: t.peaks.down, rate: t.peaks.rate)
        model.align_.lines[key] = v; return v
    }
    /// Columnas de `peaks` entre `a` y `b` segundos de su audio.
    private func peak(_ p: Peaks, _ a: Double, _ b: Double) -> (lo: Float, hi: Float) {
        if let fine = p.fine, let v = fine.level(secondsPerPixel: b - a).get(a, b) { return (v.lo, v.hi) }
        let from = a * p.rate, to = max(b * p.rate, from + 0.02)
        return (-Float(Peaks.sample(p.down, from, to)), Float(Peaks.sample(p.up, from, to)))
    }
    private func wave(_ g: CGContext, _ area: CGRect, from: Double, to: Double, color: NSColor, scale: Double, _ source: (Double) -> (Peaks, Double)?) {
        let per = span / Double(max(1, bounds.width)), mid = area.midY, amp = area.height / 2 * 0.92
        var x0 = max(0, x(from).rounded(.down))
        let end = min(bounds.width, x(to))
        g.setFillColor(color.cgColor)
        while x0 < end {
            let t = time(x0)
            if let (p, a) = source(t), let (_, b) = source(t + per) {
                let v = peak(p, a, max(a + 1e-4, b))
                let top = mid - min(1, Double(v.hi) * scale) * amp, bottom = mid - max(-1, Double(v.lo) * scale) * amp
                g.fill(CGRect(x: x0, y: top, width: 1, height: max(0.6, bottom - top)))
            }
            x0 += 1
        }
    }
    private func symbol(_ name: String, _ color: NSColor, size: Double, at p: CGPoint) {
        // Los rellenos necesitan dos tonos: con uno solo se ven como un punto.
        let two = name.hasSuffix("circle.fill") || name.hasSuffix("octagon.fill")
        let c = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: two ? [Palette.well, color] : [color]))
        guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c) else { return }
        i.draw(in: CGRect(x: p.x, y: p.y, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    private func text(_ s: String, _ color: NSColor, _ size: Double, _ weight: NSFont.Weight, at p: CGPoint) {
        (s as NSString).draw(at: p, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    override func draw(_ dirty: NSRect) {
        guard let n = now, let g = NSGraphicsContext.current?.cgContext, bounds.width > 2 else { return }
        let dark = effectiveAppearance.isDark, classic = n.classic ? ClassicPalette.theme(dark: dark) : nil
        let back = classic.map { ClassicPalette.color($0.back) } ?? Palette.well
        let ink = classic.map { ClassicPalette.color($0.wave) } ?? Palette.group(dark ? n.color : Palette.readable(n.color))
        g.setFillColor(back.cgColor); g.fill(bounds)
        let tall = model.tall
        // Guía.
        if let guide = n.guide {
            wave(g, guideArea, from: 0, to: guide.peaks.duration, color: (classic == nil ? Palette.text : ink).withAlphaComponent(classic == nil ? 0.34 : 0.55), scale: tall) { (guide.peaks, $0) }
        }
        let same = n.guide?.id == n.track.id
        let p = phrasing, w = Warp(p, duration: n.track.peaks.duration)
        // Bloques, detrás de la onda. En revisión se resaltan todas las que se deciden juntas.
        let together = n.review?.track == n.track.id ? Set(model.run(n.review!).map(\.id)) : []
        for q in p?.sorted ?? [] {
            let r = block(q), look = PhraseLook.of(q)
            guard r.maxX > 0, r.minX < bounds.width else { continue }
            let chosen = n.pick?.track == n.track.id && n.pick?.phrase == q.id, reviewing = together.contains(q.id)
            let box = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 1), xRadius: 5, yRadius: 5)
            look.color.withAlphaComponent(chosen || reviewing ? 0.24 : q.state == .moved && !q.touched ? 0.07 : 0.13).setFill(); box.fill()
            if q.own == false, q.fill == nil { // lo que falta: rayado
                g.saveGState(); box.addClip(); g.setStrokeColor(look.color.withAlphaComponent(0.35).cgColor); g.setLineWidth(1)
                for k in stride(from: max(r.minX, -r.height), to: min(r.maxX, bounds.width) + r.height, by: 11) { g.move(to: CGPoint(x: k, y: r.minY)); g.addLine(to: CGPoint(x: k - r.height, y: r.maxY)) }
                g.strokePath(); g.restoreGState()
            }
            box.lineWidth = chosen || reviewing ? 2.5 : 1
            if !look.dash.isEmpty { box.setLineDash(look.dash, count: look.dash.count, phase: 0) }
            (chosen || reviewing ? Palette.goldInk : look.color.withAlphaComponent(0.8)).setStroke(); box.stroke()
        }
        // Onda del canal: el original corrido según las frases (inmediato, sin esperar al motor).
        let muted = (p?.phrases ?? []).filter { $0.muted && $0.own }.map(\.at.span)
        wave(g, lane.insetBy(dx: 0, dy: 16), from: 0, to: w.out(n.track.peaks.duration), color: ink, scale: tall) { t in
            if muted.contains(where: { $0.contains(t) }) { return nil }
            return (n.track.peaks, n.original ? t : w.source(t))
        }
        for q in p?.phrases ?? [] {
            guard let f = q.fill, !q.muted, !n.original, let from = model.tracks.first(where: { $0.id == f.track }) else { continue }
            let len = q.at.end - q.at.start
            wave(g, lane.insetBy(dx: 0, dy: 16), from: q.at.start, to: q.at.end, color: Palette.proposal, scale: tall * pow(10, f.gain / 20)) { t in
                (from.peaks, q.src.lowerBound + (t - q.at.start) / max(1e-6, len) * (q.src.upperBound - q.src.lowerBound))
            }
        }
        // Líneas de cada ataque propio al de la guía: derecha si cae junto, inclinada si no.
        if let guide = n.guide, !same, p != nil {
            let lead = onsets(guide)
            for o in onsets(n.track) {
                let at = w.out(o)
                guard at > shown.lowerBound - 0.3, at < shown.upperBound + 0.3 else { continue }
                var lo = 0, hi = lead.count
                while lo < hi { let m = (lo + hi) / 2; if lead[m] < at { lo = m + 1 } else { hi = m } }
                let near = [lo - 1, lo].filter { lead.indices.contains($0) }.map { lead[$0] }.min { abs($0 - at) < abs($1 - at) }
                guard let t = near, abs(t - at) < 0.35 else { continue }
                g.setStrokeColor((abs(t - at) < 0.035 ? Palette.soft.withAlphaComponent(0.55) : Palette.goldInk).cgColor)
                g.setLineWidth(1)
                g.move(to: CGPoint(x: x(t), y: guideArea.maxY - 8)); g.addLine(to: CGPoint(x: x(t), y: guideArea.maxY))
                g.addLine(to: CGPoint(x: x(at), y: lane.minY)); g.addLine(to: CGPoint(x: x(at), y: lane.minY + 14)); g.strokePath()
            }
        }
        // Rótulos y puntos de ajuste, encima.
        for q in p?.sorted ?? [] {
            let r = block(q), look = PhraseLook.of(q)
            guard r.maxX > 0, r.minX < bounds.width else { continue }
            let left = max(r.minX, 0) + 5, room = min(r.maxX, bounds.width) - left
            if room > 14 { symbol(look.icon, look.color, size: 10, at: CGPoint(x: left, y: r.minY + 4)) }
            let width = (look.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width
            if room > width + 24 { text(look.name, Palette.text, 11, .semibold, at: CGPoint(x: left + 16, y: r.minY + 3)) }
            for (k, pt) in q.at.points.enumerated() where r.width > 40 {
                let c = CGPoint(x: x(pt.dst), y: pointY()), chosen = n.pick?.phrase == q.id && n.pick?.point == k
                let s = chosen ? 6.0 : 4.0
                let d = NSBezierPath(); d.move(to: CGPoint(x: c.x, y: c.y - s)); d.line(to: CGPoint(x: c.x + s, y: c.y)); d.line(to: CGPoint(x: c.x, y: c.y + s)); d.line(to: CGPoint(x: c.x - s, y: c.y)); d.close()
                (chosen ? Palette.goldInk : look.color).setFill(); d.fill()
                if chosen || r.width > 220 { g.setStrokeColor(look.color.withAlphaComponent(0.35).cgColor); g.setLineWidth(1); g.move(to: CGPoint(x: c.x, y: lane.minY + 18)); g.addLine(to: CGPoint(x: c.x, y: c.y - s)); g.strokePath() }
            }
        }
        // Nombres de las dos filas.
        func tag(_ s: String, _ y: Double) {
            let size = (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
            back.withAlphaComponent(0.85).setFill(); NSBezierPath(roundedRect: CGRect(x: bounds.width - size.width - 20, y: y, width: size.width + 14, height: 18), xRadius: 9, yRadius: 9).fill()
            text(s, Palette.soft, 11, .semibold, at: CGPoint(x: bounds.width - size.width - 13, y: y + 2))
        }
        tag(n.guide.map { "Guía: " + $0.name } ?? "Sin guía", 4)
        tag(same ? "Es la guía: queda como está" : n.track.name, lane.maxY - 24 - 18)
        if p == nil, !same {
            let s = n.guide == nil ? "Elegí un canal guía en el panel" : "Pulsá «Analizar y acomodar» en el panel"
            let width = (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]).width
            back.withAlphaComponent(0.9).setFill(); NSBezierPath(roundedRect: CGRect(x: bounds.midX - width / 2 - 14, y: lane.minY + 8, width: width + 28, height: 30), xRadius: 15, yRadius: 15).fill()
            text(s, Palette.text, 14, .semibold, at: CGPoint(x: bounds.midX - width / 2, y: lane.minY + 14))
        }
    }

    // MARK: Ratón

    private func clock(_ e: NSEvent) -> Double { time(convert(e.locationInWindow, from: nil).x).clamped(0, model.duration) }
    private func phrase(at p: CGPoint) -> Phrase? {
        guard p.y >= lane.minY else { return nil }
        let all = phrasing?.sorted ?? []
        // Los rellenos van encima.
        return all.last { !$0.own && $0.fill != nil && block($0).contains(p) } ?? all.last { block($0).insetBy(dx: -4, dy: 0).contains(p) && block($0).contains(CGPoint(x: min(max(p.x, block($0).minX), block($0).maxX - 0.1), y: p.y)) }
    }
    private func grab(_ p: CGPoint) -> Drag? {
        guard p.y >= lane.minY, let all = phrasing?.sorted else { return nil }
        for q in all.reversed() {
            if let k = q.at.points.firstIndex(where: { abs(x($0.dst) - p.x) < 7 && abs(pointY() - p.y) < 9 }) { return .point(q.id, k) }
        }
        guard let q = phrase(at: p), q.own || q.fill != nil else { return nil }
        let r = block(q)
        if r.width > 14, abs(p.x - r.minX) < 6 { return .edge(q.id, false) }
        if r.width > 14, abs(p.x - r.maxX) < 6 { return .edge(q.id, true) }
        return .move(q.id, time(p.x), q.at.start)
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(nil)
        guard let n = now else { return }
        let p = convert(e.locationInWindow, from: nil), t = clock(e)
        moved = false; drag = nil
        if model.zoomTool { model.zoom(by: e.modifierFlags.contains(.option) ? 0.5 : 2, at: t); return }
        let option = e.modifierFlags.contains(.option)
        if e.clickCount == 2, !option, let q = phrase(at: p), q.own { // punto de ajuste
            var made: Int?
            model.editPhrases(n.track.id) { made = PhrasePlan.addPoint(&$0, q.id, at: t, duration: $1) }
            model.align_.pick = .init(track: n.track.id, phrase: q.id, point: made); return
        }
        let hit = option ? nil : grab(p) // ⌥: seleccionar aunque haya una frase
        switch hit {
        case .point(let id, let k): model.align_.pick = .init(track: n.track.id, phrase: id, point: k); model.range = nil; drag = hit
        case .edge(let id, _), .move(let id, _, _): model.align_.pick = .init(track: n.track.id, phrase: id); model.range = nil; drag = hit; if case .move = hit { model.seek(t) }
        default:
            if let q = phrase(at: p), !option { model.align_.pick = .init(track: n.track.id, phrase: q.id) } else { model.align_.pick = nil }
            drag = .select(t); model.range = nil; model.seek(t)
        }
    }
    /// Imán a los ataques de la guía: el que deje algún ataque de la frase sobre uno de ella.
    private func snap(_ delta: Double, _ q: Phrase) -> Double {
        guard let n = now, let guide = n.guide, let p = phrasing else { return delta }
        let w = Warp(p, duration: n.track.peaks.duration), reach = 8 * span / max(1, bounds.width)
        let mine = [q.at.start] + q.at.points.map(\.dst) + onsets(n.track).filter { q.src.contains($0) }.map { w.out($0) }
        var best = delta, gap = reach
        for t in onsets(guide) { for m in mine where abs(m + delta - t) < gap { gap = abs(m + delta - t); best = t - m } }
        return best
    }
    override func mouseDragged(with e: NSEvent) {
        guard let n = now, let drag else { return }
        let t = clock(e), id = n.track.id
        switch drag {
        case .select(let a):
            guard model.dragging || abs(x(t) - x(a)) > 3 else { return }
            model.dragging = true; model.range = TimeSelection(track: id, span: min(a, t)...max(a, t))
        case .move(let q, let from, let start):
            guard moved || abs(x(t) - x(from)) > 3, let now = phrasing?.phrases.first(where: { $0.id == q }) else { return }
            moved = true
            var d = start + (t - from) - now.at.start
            if !e.modifierFlags.contains(.command) { d = snap(d, now) }
            if abs(d) > 1e-6 { model.movePhrase(.init(track: id, phrase: q), by: d, push: e.modifierFlags.contains(.shift), key: "mover\(q)") }
        case .edge(let q, let end): model.editPhrases(id, "borde\(q)\(end)") { PhrasePlan.stretch(&$0, q, end: end, to: t, duration: $1) }
        case .point(let q, let k):
            var to = t
            if !e.modifierFlags.contains(.command), let guide = n.guide, let near = onsets(guide).min(by: { abs($0 - t) < abs($1 - t) }), abs(x(near) - x(t)) < 8 { to = near }
            model.editPhrases(id, "punto\(q)") { p, _ in PhrasePlan.movePoint(&p, q, k, to: to) }
        }
    }
    override func mouseUp(with e: NSEvent) { drag = nil; model.dragging = false }
    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let n = now, let q = phrase(at: p) else { super.rightMouseDown(with: e); return }
        var point: Int?
        if case .point(_, let k) = grab(p) { point = k }
        let pick = AlignState.Pick(track: n.track.id, phrase: q.id, point: point)
        model.align_.pick = pick
        NSMenu.popUpContextMenu(menu(q, pick), with: e, for: self)
    }
    private var actions: [() -> Void] = []
    func menu(_ q: Phrase, _ s: AlignState.Pick) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false; actions = []
        func add(_ title: String, _ on: Bool = true, check: Bool = false, _ f: @escaping () -> Void) {
            let i = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: ""); i.target = self; i.tag = actions.count; i.isEnabled = on; i.state = check ? .on : .off
            actions.append(f); menu.addItem(i)
        }
        let m = model
        add("Dejar como estaba") { m.keepOriginal(s) }
        add("Restaurar lo propuesto", q.proposed != nil) { m.restoreProposed(s) }
        add("Volver a intentar", now.map { m.target($0.track) != nil } ?? false) { m.retry(s) }
        add(q.muted ? "Volver a sonar" : "Silenciar", q.own || q.fill != nil) { m.toggleMute(s) }
        add("Rellenar…", q.state == .missing) { m.visit(s); m.findFill(s) }
        add("No mover nunca", q.own, check: q.pinned) { m.togglePin(s) }
        if q.own {
            menu.addItem(.separator())
            add("Dividir en el cursor  (B)", model.head.time > q.at.start && model.head.time < q.at.end) { m.splitAtCursor() }
            add("Unir con la siguiente", phrasing?.own.last?.id != q.id) { m.joinNext(s) }
            if s.point != nil { add("Quitar el punto  (Suprimir)") { _ = m.removePickedPoint() } }
        }
        return menu
    }
    @objc private func run(_ i: NSMenuItem) { if actions.indices.contains(i.tag) { actions[i.tag]() } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        switch grab(convert(e.locationInWindow, from: nil)) {
        case .edge: NSCursor.resizeLeftRight.set()
        case .point: NSCursor.pointingHand.set()
        case .move: NSCursor.openHand.set()
        default: (model.zoomTool ? NSCursor.crosshair : .arrow).set()
        }
    }
    override func mouseExited(with e: NSEvent) { NSCursor.arrow.set() }
    override func magnify(with e: NSEvent) { model.zoom(by: 1 + e.magnification, at: time(convert(e.locationInWindow, from: nil).x)) }
}

/// El editor en «Un canal»: las ondas y, si el tramo elegido nadie lo corrigió, el botón para acomodarlo.
struct AlignLane: View {
    @Environment(DeskModel.self) var model
    let track: Track
    var body: some View {
        let vis = model.visible, range = model.range?.track == track.id ? model.range?.span : nil
        PhraseSurface(model: model, track: track, guide: model.shownGuide(track), visible: vis, pick: model.align_.pick, review: model.align_.review,
                      selection: range, color: model.hex(track), classic: model.classic, original: model.listen == .original)
            .overlay {
                if let r = range, !model.dragging, model.target(track) != nil {
                    GeometryReader { g in
                        let w = g.size.width, x = ((r.lowerBound + r.upperBound) / 2 - vis.lowerBound) / (vis.upperBound - vis.lowerBound) * w
                        Button("Acomodar este tramo") { model.analyzeAlign(range: TimeSelection(track: track.id, span: r)) }.buttonStyle(GoldButtonStyle()).fixedSize()
                            .shadow(color: .shade(), radius: 8, y: 3).position(x: x.clamped(90, max(90, w - 90)), y: g.size.height * 0.62)
                    }
                }
            }
            .clipped()
    }
}

/// La tarjeta de «Revisar»: una cosa por vez, con botones grandes.
struct ReviewBar: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        if let s = model.align_.review, let q = model.phrase(s) {
            let look = PhraseLook.of(q), left = model.reviewCount
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: look.icon).foregroundStyle(Color(nsColor: look.color)).accessibilityHidden(true)
                    Text(look.name).font(.system(size: 17, weight: .semibold))
                    if model.run(s).count > 1 { Text("· \(model.run(s).count) seguidas").font(.system(size: 17)) }
                    Text(q.at.start.clock).monospacedDigit().foregroundStyle(Color.soft)
                    Spacer()
                    Text(left == 1 ? "Queda 1 por revisar" : "Quedan \(left) por revisar").monospacedDigit().foregroundStyle(Color.soft)
                    Button("Anterior  ⇧N") { model.reviewStep(-1) }
                    Button("Siguiente  N") { model.reviewStep(1) }
                    Button("Terminar") { model.endReview() }
                }
                Text(why(q)).foregroundStyle(Color.soft).lineLimit(2, reservesSpace: true).frame(maxWidth: .infinity, alignment: .leading)
                if model.align_.searching { HStack(spacing: 6) { Spinner(); Text("Buscando con qué rellenar…").foregroundStyle(Color.soft) } }
                else if let c = model.align_.candidates { candidates(c) }
                else { buttons(q) }
            }
            .lineLimit(1).padding(14).background(Color.surface).layoutPriority(1)
            .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: look.color)).frame(height: 2) }
        }
    }
    private func why(_ q: Phrase) -> String {
        switch q.state {
        case .missing where q.fill == nil: "La guía canta acá y este canal no. Podés dejarlo así o rellenarlo con otra toma."
        case .doubt: "No estoy seguro de dónde va, así que la dejé como estaba. Escuchala con la guía y elegí."
        case .nomatch: "Lo que canta no se parece a la guía. La dejé como estaba."
        default: "Escuchala con la guía (izquierda) y este canal (derecha)."
        }
    }
    private func differs(_ q: Phrase) -> Bool { q.proposed.map { $0 != q.at } ?? false }
    private func buttons(_ q: Phrase) -> some View {
        HStack(spacing: 10) {
            if q.state == .missing && q.fill == nil {
                Button("Rellenar…") { if let s = model.align_.review { model.findFill(s) } }.buttonStyle(GoldButtonStyle())
                Button("Dejar así") { model.decide(.good) }
            } else {
                Button("Está bien") { model.decide(.good) }.buttonStyle(GoldButtonStyle())
                if differs(q) { Button("Usar lo propuesto") { model.decide(.proposal) }.help("Aplica el movimiento que encontró el análisis") }
                Button("Dejar original") { model.decide(.original) }
                Button("Mover") { model.decide(.move) }.help("Arrastrá la frase sobre la onda, o ⌥ y flechas")
                Button("Silenciar") { model.decide(.mute) }
                if q.state == .missing { Button("Rellenar…") { if let s = model.align_.review { model.findFill(s) } } }
            }
            Spacer()
        }.controlSize(.large)
    }
    private func candidates(_ list: [AlignState.Candidate]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if list.isEmpty { Text("No encontré nada parecido para rellenar.").fontWeight(.semibold) }
            ForEach(list.prefix(4)) { c in
                let on = model.align_.listening == c.id, name = model.tracks.first { $0.id == c.track }?.name ?? ""
                HStack(spacing: 10) {
                    Image(systemName: c.same ? "person.fill" : "person.2.fill").frame(width: 20).foregroundStyle(Color.soft).accessibilityHidden(true)
                    Text(c.same ? "La misma voz, en \(c.span.lowerBound.clock)" : "\(name), en ese momento").fontWeight(on ? .semibold : .regular).lineLimit(1)
                    Text("parecido \((c.score * 100).text(0)) %").monospacedDigit().foregroundStyle(Color.soft)
                    Spacer()
                    Button(on ? "Escuchando" : "Escuchar") { model.tryFill(c) }
                    Button("Usar esta") { model.chooseFill(c) }
                }.controlSize(.small)
            }
            HStack {
                if list.contains(where: { !$0.same }) { Text("Otra voz copiada igual puede sonar doblada: entra 18 ms después y 3 dB más baja (se ajusta en el panel).").font(.system(size: 11)).foregroundStyle(Color.soft).lineLimit(2) }
                Spacer()
                Button("Cancelar") { model.closeFill() }
            }
        }
    }
}
