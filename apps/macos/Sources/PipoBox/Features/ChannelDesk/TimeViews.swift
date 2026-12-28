import Combine
import CPipoBox
import SwiftUI

/// Regla de tiempo: arrastrar acerca a ese tramo, doble clic muestra todo.
struct TimeRuler: View {
    @Environment(DeskModel.self) var model
    var body: some View { Ruler(model: model, visible: model.visible).accessibilityHidden(true) }
    private struct Ruler: NSViewRepresentable {
        let model: DeskModel, visible: ClosedRange<Double>
        func makeNSView(context: Context) -> RulerView { RulerView(model) }
        func updateNSView(_ v: RulerView, context: Context) { if v.shown != visible { v.shown = visible; v.needsDisplay = true } }
    }
}
final class RulerView: NSView, TimeSpace {
    private let model: DeskModel
    var shown: ClosedRange<Double> = 0...1
    private var from: Double?, to: Double?
    init(_ m: DeskModel) { model = m; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true; TimeSpaces.add(self) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
    private var span: Double { shown.upperBound - shown.lowerBound }
    override func draw(_ dirty: NSRect) {
        let w = bounds.width, h = bounds.height, step = TimeMap.step(span: span, width: w)
        if let a = from, let b = to {
            Palette.goldInk.withAlphaComponent(0.3).setFill()
            NSRect(x: TimeMap.x(min(a, b), width: w, offset: shown.lowerBound, span: span), y: 0, width: abs(b - a) / span * w, height: h).fill()
        }
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: Palette.soft]
        var t = (shown.lowerBound / step).rounded(.down) * step
        while t < shown.upperBound {
            let x = TimeMap.x(t, width: w, offset: shown.lowerBound, span: span)
            Palette.wash(0.4).setFill(); NSRect(x: x, y: h - 9, width: 1, height: 9).fill()
            Palette.wash(0.2).setFill()
            for k in 1..<5 { NSRect(x: x + Double(k) * step / 5 / span * w, y: h - 4, width: 1, height: 4).fill() }
            if t >= 0 { (TimeMap.label(t, step: step) as NSString).draw(at: NSPoint(x: x + 5, y: (h - 14) / 2 - 1), withAttributes: style) }
            t += step
        }
    }
    private func time(_ e: NSEvent) -> Double { TimeMap.time(x: convert(e.locationInWindow, from: nil).x, width: bounds.width, offset: shown.lowerBound, span: span).clamped(0, model.duration) }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { model.showAll(); from = nil } else { from = time(e) }; to = from }
    override func mouseDragged(with e: NSEvent) { to = time(e); needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        if let a = from, let b = to, abs(b - a) / span * bounds.width > 4 { model.go(to: min(a, b)...max(a, b), pad: 0) }
        else if let a = from { model.seek(a) }
        from = nil; to = nil; needsDisplay = true
    }
    override func magnify(with e: NSEvent) { model.zoom(by: 1 + e.magnification, at: time(e)) }
}

/// Barra horizontal: la canción entera en miniatura y una ventana que se arrastra.
struct OverviewBar: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        let v = model.visible, all = model.layout == .one ? model.current.map { [$0] } ?? [] : model.tracks
        Bar(model: model, visible: v, duration: model.duration, tracks: all.map(\.peaks), key: all.map(\.id))
            .frame(height: 26).accessibilityElement().accessibilityLabel("Vista general").accessibilityValue("\(v.lowerBound.clock) a \(v.upperBound.clock)")
    }
    private struct Bar: NSViewRepresentable {
        let model: DeskModel, visible: ClosedRange<Double>, duration: Double, tracks: [Peaks], key: [Int]
        func makeNSView(context: Context) -> OverviewView { OverviewView(model) }
        func updateNSView(_ v: OverviewView, context: Context) { v.show(visible, duration, tracks, key) }
    }
}
final class OverviewView: NSView {
    private let model: DeskModel
    private var visible: ClosedRange<Double> = 0...1, duration = 1.0, tracks: [Peaks] = [], key: [Int] = []
    private let mini = CAShapeLayer(), pane = CALayer()
    private var grab = 0.0
    init(_ m: DeskModel) {
        model = m; super.init(frame: .zero); wantsLayer = true
        pane.borderWidth = 1; pane.cornerRadius = 4
        tint()
        for l in [mini, pane] { l.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull()]; layer?.addSublayer(l) }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Los colores de las capas no cambian solos con la apariencia.
    private func tint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.surface.cgColor
            mini.fillColor = Palette.soft.withAlphaComponent(0.55).cgColor
            pane.backgroundColor = Palette.wash(0.14).cgColor; pane.borderColor = Palette.wash(0.65).cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { let changed = s != frame.size; super.setFrameSize(s); if changed { draw(); place() } }
    func show(_ v: ClosedRange<Double>, _ d: Double, _ t: [Peaks], _ k: [Int]) {
        let redraw = k != key || d != duration
        visible = v; duration = d; tracks = t; key = k
        if redraw { draw() }
        place()
    }
    private func draw() {
        let n = Int(bounds.width), h = bounds.height
        guard n > 1, h > 1 else { return }
        var top = [Float](repeating: 0, count: n)
        for p in tracks {
            let per = duration * p.rate / Double(n)
            for x in 0..<n { let a = Double(x) * per; if a < Double(p.up.count) { top[x] = max(top[x], Float(Peaks.sample(p.up, a, a + per)), Float(Peaks.sample(p.down, a, a + per))) } }
        }
        let most = max(0.05, top.max() ?? 1), path = CGMutablePath()
        for x in 0..<n { let half = max(0.5, Double(top[x] / most) * (h / 2 - 2)); path.addRect(CGRect(x: Double(x), y: h / 2 - half, width: 1, height: half * 2)) }
        mini.path = path
    }
    private func place() {
        let w = bounds.width, a = max(0, visible.lowerBound) / duration * w, b = min(duration, visible.upperBound) / duration * w
        pane.frame = CGRect(x: min(a, w - 8), y: 1, width: max(8, b - a), height: bounds.height - 2)
    }
    private func time(_ e: NSEvent) -> Double { convert(e.locationInWindow, from: nil).x / max(1, bounds.width) * duration }
    override func mouseDown(with e: NSEvent) {
        let t = time(e), span = visible.upperBound - visible.lowerBound
        grab = pane.frame.contains(convert(e.locationInWindow, from: nil)) ? t - visible.lowerBound : span / 2
        model.setOffset(t - grab)
    }
    override func mouseDragged(with e: NSEvent) { model.setOffset(time(e) - grab) }
}

// MARK: Espectro

/// Espectrograma del canal abierto, con lo quitado en rojo.
struct SpectrumLane: View {
    @Environment(DeskModel.self) var model
    let track: Track
    var body: some View {
        Surface(model: model, track: track, data: model.rendered(track), visible: model.visible, processed: model.listen == .processed, essFrom: track.chain.voices.essFrom)
            .accessibilityLabel("Espectro de \(track.name)")
    }
    private struct Surface: NSViewRepresentable {
        let model: DeskModel, track: Track, data: Rendered, visible: ClosedRange<Double>, processed: Bool, essFrom: Double
        func makeNSView(context: Context) -> SpectrumView { SpectrumView(model) }
        func updateNSView(_ v: SpectrumView, context: Context) { v.show(track, data, visible, processed, essFrom) }
    }
}
/// Escala de frecuencias, logarítmica como el dibujo.
struct HzScale: View, Equatable {
    @Environment(\.colorScheme) var scheme
    nonisolated static func == (a: Self, b: Self) -> Bool { true }
    var body: some View {
        let _ = scheme
        return Canvas { g, size in
            for hz in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
                let y = size.height * (1 - (Spectrum.row(hz) + 0.5) / Double(Spectrum.rows))
                g.fill(Path(CGRect(x: 0, y: y, width: 5, height: 1)), with: .color(.wash(0.4)))
                g.draw(Text(hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))").font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft),
                       at: CGPoint(x: 10, y: y.clamped(8, size.height - 8)), anchor: .leading)
            }
        }.accessibilityLabel("Frecuencia en hertz")
    }
}

final class SpectrumView: NSView, TimeSpace {
    private let model: DeskModel
    var shown: ClosedRange<Double> = 0...1
    private var track: Track?, data: Rendered?, processed = true, essFrom = 6500.0
    private let picture = CALayer(), head = CALayer()
    private var follow: AnyCancellable?, anchor: Double?
    private var have: (start: Double, end: Double, per: Double, key: AnyHashableSendable)?, busy = false
    init(_ m: DeskModel) {
        model = m; super.init(frame: .zero); wantsLayer = true
        layer?.masksToBounds = true; layer?.backgroundColor = NSColor.black.cgColor
        picture.magnificationFilter = .linear; picture.contentsGravity = .resize; head.backgroundColor = NSColor.white.cgColor
        for l in [picture, head] { l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]; layer?.addSublayer(l) }
        follow = m.head.moved.sink { [weak self] t in self?.placeHead(t) }
        setAccessibilityElement(true); setAccessibilityRole(.image); TimeSpaces.add(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { let changed = s != frame.size; super.setFrameSize(s); if changed { place(); refresh() } }
    var ready: Bool { have != nil && !busy }

    func show(_ t: Track, _ d: Rendered, _ v: ClosedRange<Double>, _ p: Bool, _ ess: Double) {
        track = t; data = d; shown = v; processed = p; essFrom = ess
        place(); refresh()
    }
    private func x(_ t: Double) -> Double { TimeMap.x(t, width: bounds.width, offset: shown.lowerBound, span: shown.upperBound - shown.lowerBound) }
    private func placeHead(_ t: Double) { head.frame = CGRect(x: x(t), y: 0, width: 1, height: bounds.height) }
    /// La imagen que hay se estira a su lugar; la nueva llega después.
    private func place() {
        placeHead(model.head.time)
        if let h = have { picture.frame = CGRect(x: x(h.start), y: 0, width: x(h.end) - x(h.start), height: bounds.height) }
    }
    private func refresh() {
        guard !busy, let track, let data, let url = track.url, let p = track.peaks.fine, bounds.width > 1 else { return }
        let scale = window?.backingScaleFactor ?? 2, width = Int(bounds.width * min(2, scale))
        let key = AnyHashableSendable(ObjectIdentifier(data).hashValue ^ (processed ? 1 : 0), url.absoluteString)
        let a = max(0, shown.lowerBound), b = min(p.duration, shown.upperBound), per = (shown.upperBound - shown.lowerBound) / Double(width)
        guard b > a else { return }
        if let h = have, h.key == key, h.start <= a + per, h.end >= b - per, h.per <= per * 1.4, h.per >= per / 3 { return }
        let span = shown.upperBound - shown.lowerBound, from = max(0, a - span * ViewPlan.margin), to = min(p.duration, b + span * ViewPlan.margin)
        let columns = max(1, min(12000, Int((to - from) / per)))
        busy = true
        let engine = model.engine, id = track.engineID, processed = processed, ess = essFrom
        DispatchQueue.global(qos: .userInitiated).async {
            let image = SpectrumSource.image(engine: engine, id: id, url: url, data: data, processed: processed, essFrom: ess, start: from, end: to, columns: columns)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                busy = false; have = (from, to, (to - from) / Double(columns), key)
                picture.contents = image; place(); refresh()
            }
        }
    }
    private func time(_ e: NSEvent) -> Double { TimeMap.time(x: convert(e.locationInWindow, from: nil).x, width: bounds.width, offset: shown.lowerBound, span: shown.upperBound - shown.lowerBound).clamped(0, model.duration) }
    override func mouseDown(with e: NSEvent) { anchor = time(e); model.range = nil; model.seek(anchor!) }
    override func mouseDragged(with e: NSEvent) {
        guard let a = anchor, let id = track?.id else { return }
        let b = time(e); if abs(x(b) - x(a)) > 3 { model.range = TimeSelection(track: id, span: min(a, b)...max(a, b)) }
    }
    override func magnify(with e: NSEvent) { model.zoom(by: 1 + e.magnification, at: time(e)) }
}

enum SpectrumSource {
    /// Del motor; si no puede, se calcula del archivo original y se le aplica la ganancia de cada momento.
    static func image(engine: AudioEngine?, id: Int32?, url: URL, data: Rendered, processed: Bool, essFrom: Double, start: Double, end: Double, columns: Int) -> CGImage? {
        let what = UInt32(processed ? PB_VIEW_PROCESSED : PB_VIEW_ORIGINAL), rows = Spectrum.rows, rate = data.source.rate, per = (end - start) / Double(columns)
        var out: Spectrum
        if let engine, let id, let s = engine.spectrum(id, what: what, start: start, end: end, columns: columns) { out = s }
        else {
            guard let r = AudioFileRange.read(url, start: start - 0.05, end: end + 0.05) else { return nil }
            out = Spectrum.compute(r.samples, rate: r.rate, start: start, end: end, first: r.start, columns: columns)
            if processed {
                for x in 0..<columns {
                    let a = (start + Double(x) * per) * rate
                    let s = Peaks.sample(data.source.up, a, a + per * rate), o = Peaks.sample(data.up, a, a + per * rate)
                    let db = s < 1e-4 ? 0 : Float(Preview.dB(o / s))
                    for y in 0..<rows { out.db[y * columns + x] = max(-110, out.db[y * columns + x] + db) }
                }
            }
        }
        var red: [Float]?
        if let r = data.removed {
            var m = [Float](repeating: 0, count: rows * columns)
            if let engine, let id, let flag = AudioEngine.flag(r.tool), let s = engine.spectrum(id, what: flag, start: start, end: end, columns: columns) {
                for i in m.indices { m[i] = max(0, min(1, (s.db[i] + 80) / 40)) }
            } else if !r.db.isEmpty { // respaldo: la banda donde actúa la herramienta, mientras baja
                let band = r.tool == .ess ? Int(Spectrum.row(essFrom).rounded())..<rows : 0..<Int(Spectrum.row(220).rounded())
                for x in 0..<columns {
                    let a = (start + Double(x) * per) * rate, db = Float(Peaks.sample(r.db, a, a + max(per * rate, 0.02)))
                    if db < 0.2 { continue }
                    for y in band { m[y * columns + x] = min(1, db / 4) * max(0, min(1, (out.db[y * columns + x] + 80) / 40)) }
                }
            }
            red = m
        }
        return out.image(removed: red)
    }
}
