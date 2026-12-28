import SwiftUI

/// La herramienta Silencio: analizar, ver la propuesta, aplicar y corregir ediciones.
extension DeskModel {
    var silenceOpen: Bool { showTools && workspace == .classic && openTool == .silence }
    /// Lo que proponen las perillas de la pestaña abierta.
    var tabKind: Edit.Kind { silenceTab == .silences ? .auto : .breath }

    // MARK: Propuesta

    private func pauses(_ t: Track) -> [ClosedRange<Double>] {
        let r = t.chain.silence
        if let c = pauseCache[t.id], c.below == r.below, c.longer == r.longerThan { return c.list }
        let list = if let e = t.engineID, let engine { engine.silences(e, below: r.below, longer: r.longerThan) }
            else { SilencePlan.regions(up: t.peaks.up, down: t.peaks.down, rate: t.peaks.rate, rule: SilenceRule(below: r.below, longerThan: r.longerThan, before: 0, after: 0)) }
        pauseCache[t.id] = (r.below, r.longerThan, list)
        return list
    }
    /// Las pausas que falten, en paralelo: con 40 canales largos, de a una se nota al mover el umbral.
    func warmPauses() {
        guard let engine, let ids = analyzed[.auto], !ids.isEmpty else { return }
        let old = tracks.filter { t in
            ids.contains(t.id) && t.engineID != nil && (pauseCache[t.id].map { $0.below != t.chain.silence.below || $0.longer != t.chain.silence.longerThan } ?? true)
        }
        guard old.count > 1 else { return }
        var out = [[ClosedRange<Double>]](repeating: [], count: old.count)
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: old.count) { i in
                b[i] = engine.silences(old[i].engineID!, below: old[i].chain.silence.below, longer: old[i].chain.silence.longerThan)
            }
        }
        for (t, list) in zip(old, out) { pauseCache[t.id] = (t.chain.silence.below, t.chain.silence.longerThan, list) }
    }
    /// Hay una propuesta a la vista: se analizó y las perillas no son las que ya se aplicaron.
    func pending(_ t: Track, _ k: Edit.Kind) -> Bool {
        guard analyzed[k]?.contains(t.id) == true else { return false }
        return k == .auto ? t.appliedSilence != t.chain.silence : t.appliedBreath != t.chain.breath && (t.engineID.map { found[$0] != nil } ?? true)
    }
    func proposals(_ t: Track, _ k: Edit.Kind) -> [Proposal] {
        guard pending(t, k) else { return [] }
        // La piden la onda, el panel y el motor: se calcula una vez por cambio.
        let id = "\(t.id) \(k.rawValue)", heardFound = t.engineID.flatMap { found[$0]?.count } ?? -1, skip = skipped
        if let c = proposalCache[id], c.silence == t.chain.silence, c.breath == t.chain.breath, c.edits == t.edits, c.skipped == skip, c.found == heardFound { return c.list }
        let d = t.peaks.duration
        let raw = k == .auto ? EditPlan.silences(pauses(t), duration: d, rule: t.chain.silence)
            : EditPlan.breaths(t.engineID.map { found[$0] ?? [] } ?? t.breaths, duration: d, rule: t.chain.breath)
        let list = EditPlan.free(raw, t.edits).map { p in
            let key = "\(id) \(Int((p.at * 1000).rounded()))"
            return Proposal(kind: k, shape: p.shape, key: key, skipped: skip.contains(key))
        }
        proposalCache[id] = .init(silence: t.chain.silence, breath: t.chain.breath, edits: t.edits, skipped: skip, found: heardFound, list: list)
        return list
    }
    func skip(_ key: String) { if skipped.remove(key) == nil { skipped.insert(key) } }
    /// Lo que suena: lo aplicado y, con «Oír propuesta», lo propuesto en lugar de lo que reemplazaría.
    func heard(_ t: Track) -> [Edit] {
        var v = t.edits.filter(\.on)
        if audition {
            for k in [Edit.Kind.auto, .breath] where pending(t, k) {
                v.removeAll { $0.kind == k && !$0.touched }
                v += proposals(t, k).filter { !$0.skipped }.map { Edit(id: 0, kind: k, shape: $0.shape) }
            }
        }
        return v
    }
    /// Canales elegidos con propuesta, cuántas ediciones se crean y cuántas se reemplazan.
    func plan(_ k: Edit.Kind) -> (channels: Int, new: Int, replaced: Int) {
        var out = (channels: 0, new: 0, replaced: 0)
        for t in chosen where pending(t, k) {
            out.channels += 1
            out.new += proposals(t, k).reduce(0) { $0 + ($1.skipped ? 0 : 1) }
            out.replaced += t.edits.reduce(0) { $0 + ($1.kind == k && !$1.touched ? 1 : 0) }
        }
        return out
    }
    /// Lo que aplicar cambiaría: no cuenta lo que ya está igual.
    var pendingCount: Int {
        var n = 0
        for t in tracks {
            for k in [Edit.Kind.auto, .breath] where pending(t, k) {
                let same = Set(t.edits.filter { $0.kind == k }.map { "\($0.shape)" })
                n += proposals(t, k).filter { !$0.skipped && !same.contains("\($0.shape)") }.count
            }
        }
        return n
    }
    var pendingNote: String {
        let n = pendingCount
        return n == 1 ? "Hay 1 propuesta sin aplicar: no sale en estos audios." : "Hay \(n) propuestas sin aplicar: no salen en estos audios."
    }
    /// Crea las ediciones y reemplaza las del mismo tipo que nadie tocó. Un solo paso de Deshacer.
    func apply(_ k: Edit.Kind) {
        let made = Dictionary(uniqueKeysWithValues: chosen.filter { pending($0, k) }.map { ($0.id, proposals($0, k).filter { !$0.skipped }) })
        guard !made.isEmpty else { return }
        chosenEdits = []
        change { list in
            for i in list.indices {
                guard let new = made[list[i].id] else { continue }
                list[i].edits.removeAll { $0.kind == k && !$0.touched }
                list[i].edits += new.map { Edit(id: newEdit(), kind: k, shape: $0.shape, origin: $0.shape) }
                if k == .auto { list[i].appliedSilence = list[i].chain.silence } else { list[i].appliedBreath = list[i].chain.breath }
                if !new.isEmpty { list[i].chain.on.insert(.silence) }
            }
        }
    }
    func newEdit() -> Int { defer { nextEdit += 1 }; return nextEdit }

    // MARK: Elegir ediciones

    /// El canal cuya lista se ve: el de la edición elegida o el primero de los elegidos.
    var editTrack: Track? { focusTrack.flatMap { f in tracks.first { $0.id == f } } ?? current }
    func listed(_ t: Track) -> [Edit] {
        t.edits.filter { editFilter == nil || $0.kind == editFilter }.sorted { ($0.shape.start, $0.id) < ($1.shape.start, $1.id) }
    }
    var picked: [Edit] { chosenEdits.isEmpty ? [] : (editTrack?.edits.filter { chosenEdits.contains($0.id) } ?? []).sorted { $0.shape.start < $1.shape.start } }
    /// ⌘ suma o quita; Shift toma el tramo desde la anterior.
    func choose(_ id: Int, in track: Int, command: Bool = false, shift: Bool = false) {
        if focusTrack != track { if editTrack?.id != track { chosenEdits = [] }; focusTrack = track }
        if command { if chosenEdits.remove(id) == nil { chosenEdits.insert(id); anchor = id } }
        else if shift, let a = anchor, let t = editTrack {
            let order = listed(t).map(\.id)
            if let i = order.firstIndex(of: a), let j = order.firstIndex(of: id) { chosenEdits.formUnion(order[min(i, j)...max(i, j)]) } else { chosenEdits = [id] }
        } else { chosenEdits = [id]; anchor = id }
    }
    /// Lleva el cursor y la vista a una edición.
    func show(_ e: Edit) {
        seek(e.shape.start)
        if e.shape.start < offset || e.shape.end > offset + span { setOffset(e.shape.start - span * 0.3) }
    }
    /// Flechas arriba y abajo.
    func step(_ d: Int) {
        guard let t = editTrack else { return }
        let all = listed(t)
        guard !all.isEmpty else { return }
        let at = all.firstIndex { chosenEdits.contains($0.id) }
        let e = all[at.map { min(all.count - 1, max(0, $0 + d)) } ?? (d > 0 ? 0 : all.count - 1)]
        choose(e.id, in: t.id); show(e)
    }
    /// Suena desde 1 s antes hasta 1 s después.
    func audit(_ e: Edit) {
        seek(e.shape.start - 1)
        if !head.playing { togglePlay() }
        if head.playing { stopAt = min(duration, e.shape.end + 1) }
    }

    // MARK: Cambiar ediciones

    private func editEach(_ ids: Set<Int>, _ key: AnyHashable? = nil, _ f: (inout Edit, Double) -> Void) {
        guard !ids.isEmpty else { return }
        change(key) { list in
            for i in list.indices where list[i].edits.contains(where: { ids.contains($0.id) }) {
                let d = list[i].peaks.duration
                for j in list[i].edits.indices where ids.contains(list[i].edits[j].id) { f(&list[i].edits[j], d) }
            }
        }
    }
    /// Cambio a mano: queda marcada como tocada.
    func reshape(_ ids: Set<Int>, _ key: AnyHashable? = nil, _ f: (inout Edit.Shape) -> Void) {
        editEach(ids, key) { e, d in
            var s = e.shape; f(&s)
            s.start = s.start.clamped(0, max(0, d - TimeMap.minSpan)); s.end = s.end.clamped(s.start + TimeMap.minSpan, max(s.start + TimeMap.minSpan, d))
            s.fadeIn = s.fadeIn.clamped(0, 5000); s.fadeOut = s.fadeOut.clamped(0, 5000); s.depth = s.depth.clamped(-80, 0)
            if s != e.shape { e.shape = s; e.touched = true }
        }
    }
    func toggleEdits(_ ids: Set<Int>) {
        let on = tracks.contains { $0.edits.contains { ids.contains($0.id) && !$0.on } }
        editEach(ids) { e, _ in if e.on != on { e.on = on; e.touched = true } }
    }
    func restoreEdits(_ ids: Set<Int>) { editEach(ids) { e, _ in if let o = e.origin { e.shape = o; e.on = true; e.touched = false } } }
    func makeManual(_ ids: Set<Int>) { editEach(ids) { e, _ in e.kind = .manual; e.touched = true } }
    func deleteEdits(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        change { list in for i in list.indices where list[i].edits.contains(where: { ids.contains($0.id) }) { list[i].edits.removeAll { ids.contains($0.id) } } }
        chosenEdits.subtract(ids)
    }
    /// Donde actúan «Copiar a todas» y «Borrar las de un tipo»: el canal de la lista, o todos los elegidos si es uno de ellos.
    var editTargets: Set<Int> {
        guard let t = editTrack else { return [] }
        return selected.contains(t.id) ? selected : [t.id]
    }
    func deleteKind(_ k: Edit.Kind) {
        let ids = editTargets
        deleteEdits(Set(tracks.filter { ids.contains($0.id) }.flatMap { $0.edits.filter { $0.kind == k }.map(\.id) }))
    }
    /// Fundidos y profundidad de esta a todas las de su tipo.
    func copyToKind(_ from: Edit) {
        let ids = editTargets, s = from.shape
        reshape(Set(tracks.filter { ids.contains($0.id) }.flatMap { $0.edits.filter { $0.kind == from.kind }.map(\.id) })) {
            $0.fadeIn = s.fadeIn; $0.fadeOut = s.fadeOut; $0.depth = s.depth
        }
    }
    /// Silencia la selección a mano. Las manuales que se pisan o tocan se juntan: separadas dejarían un salto de volumen.
    func silenceRange(in ids: Set<Int>) {
        guard let r = range else { return }
        change { list in
            for i in list.indices where ids.contains(list[i].id) {
                var span = r.span, keep: Int?
                while let j = list[i].edits.firstIndex(where: { $0.kind == .manual && $0.on && $0.shape.depth <= -80 && $0.shape.start <= span.upperBound && $0.shape.end >= span.lowerBound }) {
                    let old = list[i].edits.remove(at: j)
                    span = min(span.lowerBound, old.shape.start)...max(span.upperBound, old.shape.end); keep = keep ?? old.id
                }
                let c = list[i].chain.silence, s = Edit.Shape(start: span.lowerBound, end: span.upperBound, fadeOut: c.fadeOut, fadeIn: c.fadeIn, depth: -80)
                list[i].edits.append(Edit(id: keep ?? newEdit(), kind: .manual, shape: s, origin: s))
                list[i].chain.on.insert(.silence)
            }
        }
        range = nil
    }
}
