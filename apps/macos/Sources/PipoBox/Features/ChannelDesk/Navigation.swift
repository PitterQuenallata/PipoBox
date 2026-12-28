import SwiftUI

/// Zoom, navegación, lo que se dibuja sobre cada onda y la lo de cada canal.
extension DeskModel {
    static let rails = 170.0...360.0, railMiniWidth = 66.0
    /// Ancho de la barra izquierda.
    var rail: Double { railMini ? Self.railMiniWidth : railWidth }

    func zoom(by k: Double, at t: Double? = nil) {
        guard count > 0 else { return }
        let c = t ?? (visible.contains(head.time) ? head.time : offset + span / 2)
        (zoom, offset) = TimeMap.zoom(zoom, offset: offset, duration: duration, by: k, at: c)
    }
    func showAll() { zoom = 1; offset = 0 }
    /// Lleva la vista a un tramo. `pad`: nil deja aire alrededor (para una marca); 0 ajusta justo.
    func go(to r: ClosedRange<Double>, pad: Double? = nil) {
        guard count > 0 else { return }
        var want = r
        if pad == nil {
            let mid = (r.lowerBound + r.upperBound) / 2, half = max(0.4, (r.upperBound - r.lowerBound) * 6) / 2
            want = mid - half...mid + half
        }
        (zoom, offset) = TimeMap.fit(want, duration: duration)
    }
    /// E: acerca a la selección y, de nuevo, vuelve.
    func zoomToggle() {
        if let z = zoomBack, range == nil || range?.span == z.span { zoom = z.zoom; setOffset(z.offset); zoomBack = nil }
        else if let r = range?.span { zoomBack = (zoom, offset, r); go(to: r, pad: 0) }
    }
    func goToAttack(next: Bool) {
        guard let t = current else { return }
        let all = Events.onsets(up: t.peaks.up, down: t.peaks.down, rate: t.peaks.rate)
        guard let to = next ? all.first(where: { $0 > head.time + 0.005 }) : all.last(where: { $0 < head.time - 0.005 }) else { return }
        seek(to); reveal(to)
    }
    func reveal(_ t: Double) { if t < offset + span * 0.05 || t > offset + span * 0.95 { setOffset(t - span * 0.3) } }

    /// false: no corresponde y la tecla sigue su camino.
    func perform(_ s: Shortcut) -> Bool {
        if s == .help { showHelp = true; return true }
        if s == .rail { railMini.toggle(); return true }
        guard count > 0 else { return false }
        switch s {
        case .zoomOut: zoom(by: 0.5)
        case .zoomIn: zoom(by: 2)
        case .taller: tall = min(Self.maxTall, tall * 2)
        case .shorter: tall = max(1, tall / 2)
        case .zoomToggle: zoomToggle()
        case .all: showAll()
        case .fit: if let r = range?.span { go(to: r, pad: 0) }
        case .left: setOffset(offset - span * 0.1)
        case .right: setOffset(offset + span * 0.1)
        case .nextAttack: goToAttack(next: true)
        case .previousAttack: goToAttack(next: false)
        case .start: seek(0); setOffset(0)
        case .end: seek(duration); setOffset(duration)
        case .zoomer: zoomTool.toggle()
        case .help, .rail: break
        }
        return true
    }

    // MARK: Sobre la onda

    func style(_ t: Track) -> WaveStyle {
        let c = t.chain, on = c.on.contains(.silence), here = selected.contains(t.id), open = silenceOpen
        var s = WaveStyle()
        s.marks = t.edits.map { e in
            WaveMark(id: e.id, shape: e.shape, state: !e.on || !on ? .off : open && chosenEdits.contains(e.id) ? .chosen : .applied)
        }
        if open && here {
            // Lo que quedaría igual no se dibuja dos veces.
            let same = Set(t.edits.filter { $0.kind == tabKind }.map { "\($0.shape)" })
            s.marks += proposals(t, tabKind).filter { !same.contains("\($0.shape)") }.map { WaveMark(key: $0.key, shape: $0.shape, state: $0.skipped ? .discarded : .proposal) }
            if tabKind == .auto { s.threshold = c.silence.below }
        }
        s.editable = open; s.dim = !open
        s.reduction = showTools && workspace == .classic && openTool == .dynamics && c.on.contains(.dynamics) && c.compressorActive
        // Clásica: sin capas. Las ediciones y propuestas solo con Silencio abierto.
        if classic { s.reduction = false; if !open { s.marks = [] } }
        return s
    }
    func aligned(_ t: Track) -> Bool { t.engineID.map { renderer.aligned.contains($0) } ?? false }

    /// Arrastrar el umbral también muestra la propuesta.
    func setThreshold(_ db: Double) {
        let new = Set(chosen.map(\.id)).subtracting(analyzed[.auto] ?? [])
        if !new.isEmpty { propose(.auto, new) }
        tune(\Chain.silence.below) { $0.silence.below = db }
    }
}
