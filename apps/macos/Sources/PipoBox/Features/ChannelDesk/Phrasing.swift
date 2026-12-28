import SwiftUI

/// Lo que Alinear muestra y no va a la sesión. Aparte, para que solo se redibuje lo suyo.
@MainActor @Observable final class AlignState {
    enum Monitor: String, CaseIterable { case mix = "Todo", channel = "Canal", sides = "Con la guía", centre = "Al centro" }
    struct Candidate: Identifiable { let id: Int, track: Int, span: ClosedRange<Double>, score: Double, same: Bool }
    struct Pick: Equatable { var track: Int; var phrase: Int; var point: Int? = nil }
    var monitor = Monitor.mix
    var pick: Pick?
    var job: (done: Int, total: Int)?
    var summary: String?
    /// Recorrido de «Revisar»: en qué frase va y en qué canales.
    var review: Pick?
    var reviewing: Set<Int> = []
    var allItems = false // revisar también las menores
    var suggestion: [Int: Int]?
    var suggesting = false
    @ObservationIgnored var reviewKey = (0.0, 0, 0.0)
    @ObservationIgnored var activity: [String: (on: [Bool], top: [Float], ref: Float)] = [:]
    var candidates: [Candidate]?
    var listening: Int? // candidato que se está probando
    var searching = false
    @ObservationIgnored var loop: ClosedRange<Double>?
    @ObservationIgnored var works: [Work] = []
    @ObservationIgnored var nextID = 1
    @ObservationIgnored var lines: [String: [Double]] = [:] // ataques de cada canal, para las líneas
}

extension DeskModel {
    static let aligning = "alinear"
    /// La herramienta Alinear está a la vista.
    var alignOpen: Bool { showTools && workspace == .voices && openTool == .align }
    /// El canal que se edita sobre la onda.
    var alignTrack: Track? { alignOpen && layout == .one ? current : nil }
    // MARK: Motor

    private func warp(_ t: Track) -> Warp { Warp(t.chain.on.contains(.align) ? t.phrasing : nil, duration: t.peaks.duration) }
    /// Lo que hay que mandarle al motor de cada canal.
    func arrange() {
        for t in tracks {
            guard let e = t.engineID else { continue }
            var p = t.chain.on.contains(.align) ? t.phrasing : nil
            // La prueba de un relleno suena sin entrar en Deshacer.
            if let c = align_.listening, let r = align_.review, r.track == t.id, let i = p?.phrases.firstIndex(where: { $0.id == r.phrase }),
               let cand = align_.candidates?.first(where: { $0.id == c }) { fill(&p!.phrases[i], with: cand) }
            arranger.want(e, p.map { Clip.list($0) { id in self.tracks.first { $0.id == id }?.engineID } } ?? [])
        }
    }
    func markAligned(_ e: Int32) {
        if aligner.applied[e]?.guide != nil || !(arranger.applied[e] ?? []).isEmpty { renderer.aligned.insert(e) } else { renderer.aligned.remove(e) }
    }
    func arranged(_ e: Int32) { markAligned(e); renderer.refresh(e) }
    /// Las ediciones de Silencio quedan pegadas a su sonido cuando una frase se mueve.
    func stick(_ old: [Track], _ new: inout [Track], edits: Bool = true) {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in new.indices {
            guard let o = before[new[i].id], o.phrasing != new[i].phrasing || o.chain.on.contains(.align) != new[i].chain.on.contains(.align) else { continue }
            let a = warp(o), b = warp(new[i])
            if a == b { continue }
            let name = new[i].name
            func at(_ t: Double) -> Double { b.out(a.source(t)) }
            func move(_ s: inout Edit.Shape) {
                let x = at(s.start), y = at(s.end), was = s.end - s.start
                s.start = max(0, x); s.end = max(s.start + 0.002, y)
                // A caballo de dos frases no puede seguir pegada a su sonido: que se sepa.
                if abs((s.end - s.start) - was) > 0.15 { message = "Un tramo de Silencio de \(name) quedó entre dos frases y cambió de largo. Conviene revisarlo." }
            }
            if edits { for k in new[i].edits.indices { move(&new[i].edits[k].shape); if new[i].edits[k].origin != nil { move(&new[i].edits[k].origin!) } } }
            forgetPauses(new[i]) { at($0) }
        }
    }
    /// Cambiar de herramienta o de canal deja la escucha como estaba.
    func relisten() {
        if !alignOpen { align_.monitor = .mix; align_.loop = nil }
        guard let engine else { return }
        let t = current?.engineID, g = current.flatMap { target($0) }?.engineID
        switch align_.monitor {
        case .mix: engine.setPair(-1, -1, center: false)
        case .channel: engine.setPair(t ?? -1, -1, center: false)
        case .sides, .centre:
            if let t, let g, t != g { engine.setPair(g, t, center: align_.monitor == .centre) } else { engine.setPair(t ?? -1, -1, center: false) }
        }
    }
    func listen(_ m: AlignState.Monitor) { align_.monitor = m; relisten() }

    // MARK: Analizar

    /// Los elegidos que se pueden acomodar.
    var alignable: [Track] {
        let guides = guideSet
        return chosen.filter { $0.engineID != nil && target($0, among: guides)?.engineID != nil }
    }
    func cancelAnalysis() { for w in align_.works { w.cancel() } }
    private func renumber(_ list: inout [Phrase]) { for i in list.indices { list[i].id = align_.nextID; align_.nextID += 1 } }
    func resetAlign() {
        cancelAnalysis()
        align_.review = nil; align_.pick = nil; align_.candidates = nil; align_.listening = nil; align_.summary = nil; align_.loop = nil; align_.lines = [:]; align_.activity = [:]; align_.suggestion = nil
    }

    /// «Analizar y acomodar»: en segundo plano y entero en un paso de Deshacer. `range`: solo ese tramo de ese canal.
    @discardableResult func analyzeAlign(range: TimeSelection? = nil) -> Task<Void, Never>? {
        var list = range.map { r in alignable.filter { $0.id == r.track } } ?? alignable
        guard let engine, !list.isEmpty, align_.job == nil, !locked else { return nil }
        // Con las guías entre sí, primero las guías (también las que no estaban elegidas) y después quienes las siguen.
        let guides = guideSet
        if alignGuides, range == nil {
            for g in list.compactMap({ target($0, among: guides) }) where target(g, among: guides) != nil && !list.contains(where: { $0.id == g.id }) { list.append(g) }
        }
        let ids = list.map(\.id)
        let phases = [ids.filter(guides.contains), ids.filter { !guides.contains($0) }].filter { !$0.isEmpty }
        align_.job = (0, list.count); align_.summary = nil; endReview(); newStep()
        // Se analiza el audio propio: lo alineado a la manera de antes se quita primero.
        var changed = false
        if list.contains(where: \.oldAlign) { change(Self.aligning) { for i in $0.indices where ids.contains($0[i].id) { $0[i].oldAlign = false } }; changed = true }
        let c = chain.voices
        let works = Dictionary(uniqueKeysWithValues: ids.map { ($0, Work()) })
        align_.works = Array(works.values)
        // Ids propios ya usados, también los que vinieron de la sesión.
        align_.nextID = max(align_.nextID, (tracks.flatMap { $0.phrasing?.phrases.map(\.id) ?? [] }.max() ?? 0) + 1)
        return Task {
            defer { align_.job = nil; align_.works = [] }
            var failed: [String] = [], done: Set<Int> = []
            var cancelled: Bool { works.values.contains(where: \.cancelled) }
            await prepareActivity()
            for phase in phases {
                await settled(unless: { works.values.contains(where: \.cancelled) })
                if cancelled { break }
                // Qué analizar de cada uno, contra quién y con el tramo pedido en su audio propio.
                var keys: [Int: String] = [:]
                let jobs: [(id: Int, engine: Int32, guide: Int32, span: ClosedRange<Double>?, work: Work)] = phase.compactMap { id in
                    guard let t = tracks.first(where: { $0.id == id }), let e = t.engineID, let lead = target(t), let g = lead.engineID, let work = works[id] else { return nil }
                    keys[id] = guideKey(lead)
                    let span = range.map { r -> ClosedRange<Double> in let w = warp(t); let a = w.source(r.span.lowerBound); return a...max(a + 0.01, w.source(r.span.upperBound)) }
                    return (id, e, g, span, work)
                }
                var results: [Int: [Phrase]] = [:]
                await withTaskGroup(of: (Int, Result<[Phrase], EngineError>).self) { group in
                    var next = 0
                    func start() {
                        let job = jobs[next]; next += 1
                        group.addTask {
                            await withCheckedContinuation { done in
                                DispatchQueue.global(qos: .userInitiated).async {
                                    do { done.resume(returning: (job.id, .success(try engine.phrases(job.engine, guide: job.guide, amount: c.align, stretch: c.alignStretch, search: c.alignSearch, strict: c.alignStrict, range: job.span, job.work)))) }
                                    catch { done.resume(returning: (job.id, .failure(error as? EngineError ?? EngineError(text: "")))) }
                                }
                            }
                        }
                    }
                    while next < min(aligner.limit, jobs.count) { start() }
                    for await (id, r) in group {
                        switch r {
                        case .success(let p): results[id] = p
                        case .failure(let e): failed.append(e.text)
                        }
                        align_.job = (align_.job!.done + 1, ids.count)
                        if next < jobs.count, !works.values.contains(where: \.cancelled) { start() }
                    }
                }
                if cancelled { break }
                if !results.isEmpty { apply(results, keys: keys, range: range); changed = true; done.formUnion(results.keys) }
            }
            // Cancelar a mitad no deja nada a medias.
            if cancelled { if changed, !done.isEmpty { undo() }; return }
            align_.summary = alignSummary(of: tracks.filter { done.contains($0.id) })
            if !failed.isEmpty { message = "No se pudieron analizar \(failed.count) canales: \(failed[0])" }
        }
    }
    private func apply(_ results: [Int: [Phrase]], keys: [Int: String], range: TimeSelection?) {
        var made: Int?
        let guides = guideSet
        change(Self.aligning) { list in
            for i in list.indices {
                guard var new = results[list[i].id], let lead = target(list[i], among: guides), let key = keys[list[i].id] else { continue }
                renumber(&new)
                let d = list[i].peaks.duration
                var span: ClosedRange<Double>?
                if let r = range {
                    let w = warp(list[i]), a = w.source(r.span.lowerBound)
                    span = a...max(a + 0.01, w.source(r.span.upperBound))
                    // Sin nada confiable: una manual en su sitio, para moverla a mano.
                    if !new.contains(where: { $0.state == .moved && $0.own }) {
                        let s = span!
                        new = [Phrase(id: align_.nextID, src: s, at: .init(start: s.lowerBound, end: s.upperBound), state: .manual)]
                        align_.nextID += 1
                        new[0].touched = true
                    }
                }
                weigh(&new, of: list[i], guide: lead)
                var old = list[i].phrasing?.phrases ?? []
                // Lo del tramo se rehace aunque estuviera dado por bueno: se pidió a propósito.
                if let s = span { old.removeAll { $0.own && !$0.pinned && $0.src.overlaps(s: s) }; made = new.first?.id }
                list[i].phrasing = Phrasing(phrases: PhrasePlan.merge(old, new, range: span, duration: d), guide: key)
                list[i].chain.on.insert(.align)
            }
        }
        if let r = range, let id = made { align_.pick = .init(track: r.track, phrase: id); self.range = nil }
    }
    /// «42 acomodadas, 5 para revisar, 2 faltan».
    func alignCounts(_ list: [Track]) -> (moved: Int, check: Int, missing: Int, extra: Int, minor: Int) {
        var n = (moved: 0, check: 0, missing: 0, extra: 0, minor: 0)
        for p in list.flatMap({ $0.phrasing?.phrases ?? [] }) {
            if p.pending && p.minor == true { n.minor += 1 }
            if p.pending { if p.state == .missing { n.missing += 1 } else { n.check += 1 } }
            else if p.state == .extra { n.extra += 1 }
            else if p.state != .missing || p.fill != nil { n.moved += 1 }
        }
        return n
    }
    func alignSummary(of list: [Track]) -> String {
        let n = alignCounts(list)
        var parts = [n.moved == 1 ? "1 acomodada" : "\(n.moved) acomodadas", "\(n.check) para revisar", n.missing == 1 ? "falta 1" : "faltan \(n.missing)"]
        if n.extra > 0 { parts.append(n.extra == 1 ? "1 de más" : "\(n.extra) de más") }
        return parts.joined(separator: ", ")
    }

    // MARK: Cambiar frases

    func phrase(_ p: AlignState.Pick?) -> Phrase? { p.flatMap { s in tracks.first { $0.id == s.track }?.phrasing?.phrases.first { $0.id == s.phrase } } }
    var pickedPhrase: Phrase? { align_.pick?.track == current?.id ? phrase(align_.pick) : nil }
    func editPhrases(_ track: Int, _ key: AnyHashable? = nil, _ f: (inout Phrasing, Double) -> Void) {
        change(key) { list in
            guard let i = list.firstIndex(where: { $0.id == track }), list[i].phrasing != nil else { return }
            f(&list[i].phrasing!, list[i].peaks.duration)
            if !list[i].chain.on.contains(.align) { list[i].chain.on.insert(.align) }
        }
    }
    private func editPhrase(_ s: AlignState.Pick, _ key: AnyHashable? = nil, _ f: (inout Phrase) -> Void) {
        editPhrases(s.track, key) { p, _ in if let i = p.phrases.firstIndex(where: { $0.id == s.phrase }) { f(&p.phrases[i]) } }
    }
    func movePhrase(_ s: AlignState.Pick, by d: Double, push: Bool, key: AnyHashable? = nil) {
        editPhrases(s.track, key) { PhrasePlan.move(&$0, s.phrase, by: d, push: push, duration: $1) }
    }
    /// ⌥ y flechas: 5 ms; con Shift, 1 ms.
    func nudge(_ ms: Double) {
        guard let s = align_.pick, let q = pickedPhrase else { return }
        if let k = s.point, q.at.points.indices.contains(k) { editPhrases(s.track, "punto\(s.phrase)") { p, _ in PhrasePlan.movePoint(&p, s.phrase, k, to: q.at.points[k].dst + ms / 1000) } }
        else { movePhrase(s, by: ms / 1000, push: false, key: "toque\(s.phrase)") }
    }
    func removePickedPoint() -> Bool {
        guard let s = align_.pick, let k = s.point, pickedPhrase?.at.points.indices.contains(k) == true else { return false }
        editPhrases(s.track) { p, _ in PhrasePlan.removePoint(&p, s.phrase, k) }
        align_.pick?.point = nil
        return true
    }
    /// B: divide en el cursor la frase que está ahí.
    func splitAtCursor() {
        guard let t = current, let p = t.phrasing else { return }
        let at = head.time
        guard let q = p.own.first(where: { at > $0.at.start && at < $0.at.end }) else { return }
        align_.nextID = max(align_.nextID, (p.phrases.map(\.id).max() ?? 0) + 1)
        let new = align_.nextID; align_.nextID += 1
        editPhrases(t.id) { PhrasePlan.split(&$0, q.id, at: at, new: new, duration: $1) }
        align_.pick = .init(track: t.id, phrase: q.id)
    }
    func joinNext(_ s: AlignState.Pick) { editPhrases(s.track) { p, _ in PhrasePlan.join(&p, s.phrase) } }
    /// Dejar como estaba.
    func keepOriginal(_ s: AlignState.Pick) {
        editPhrase(s) { q in if q.own { q.at = q.identity; q.muted = false; q.touched = true } else { q.fill = nil; q.approved = true } }
    }
    func restoreProposed(_ s: AlignState.Pick) {
        editPhrases(s.track) { p, duration in PhrasePlan.restore(&p, s.phrase, duration: duration) }
    }
    func toggleMute(_ s: AlignState.Pick) { editPhrase(s) { $0.muted.toggle(); $0.approved = true } }
    func togglePin(_ s: AlignState.Pick) { editPhrase(s) { $0.pinned.toggle(); if $0.pinned { $0.at = $0.identity } } }
    func approve(_ s: AlignState.Pick) { editPhrase(s) { $0.approved = true } }
    /// Volver a intentar: analiza de nuevo solo esa frase, con más margen.
    @discardableResult func retry(_ s: AlignState.Pick) -> Task<Void, Never>? {
        guard let q = phrase(s), let t = tracks.first(where: { $0.id == s.track }) else { return nil }
        let w = warp(t), span = q.own ? q.at.span : w.out(q.at.start)...w.out(q.at.end)
        editPhrase(s) { $0.touched = false; $0.approved = false; $0.pinned = false }
        return analyzeAlign(range: TimeSelection(track: s.track, span: span))
    }
    func editFill(_ s: AlignState.Pick, _ key: AnyHashable, _ f: (inout Phrase.Fill) -> Void) { editPhrase(s, key) { if $0.fill != nil { f(&$0.fill!) } } }

    // MARK: Rellenar

    private func fill(_ q: inout Phrase, with c: AlignState.Candidate) {
        let base = q.proposed?.span ?? q.at.span
        q.src = c.span; q.at = .init(start: base.lowerBound, end: base.upperBound)
        // Otra voz copiada igual suena doblada: un poco corrida y más baja.
        q.fill = .init(track: c.track, gain: c.same ? 0 : -3, shift: c.same ? 0 : 18)
    }
    /// Candidatos para una falta: primero la misma cantante en otra parte; después, otra voz del grupo en ese momento.
    @discardableResult func findFill(_ s: AlignState.Pick) -> Task<Void, Never>? {
        guard let engine, let q = phrase(s), q.state == .missing, let t = tracks.first(where: { $0.id == s.track }), let e = t.engineID, let lead = target(t), let g = lead.engineID else { return nil }
        let span = q.proposed?.span ?? q.at.span
        var others = tracks.filter { $0.group == t.group && $0.id != t.id && $0.engineID != nil }
        if others.isEmpty { others = tracks.filter { $0.id != t.id && $0.id != lead.id && $0.engineID != nil } }
        let voices = others.prefix(12).map { ($0.id, $0.engineID!) }
        align_.candidates = nil; align_.listening = nil; align_.searching = true
        align_.review = .init(track: s.track, phrase: s.phrase)
        return Task {
            await settled()
            let found = await Task.detached { () -> [(Int, ClosedRange<Double>, Double, Bool)] in
                let own = engine.match(e, guide: g, span: span, radius: 0).filter { !$0.span.overlaps(span) && $0.score >= 0.35 }.prefix(2).map { (s.track, $0.span, $0.score, true) }
                let other = voices.compactMap { id, v in engine.match(v, guide: g, span: span, radius: 0.4).first.flatMap { $0.score >= 0.35 ? (id, $0.span, $0.score, false) : nil } }
                return own + other.sorted { $0.2 > $1.2 }.prefix(3)
            }.value
            guard align_.review == .init(track: s.track, phrase: s.phrase) else { return }
            align_.candidates = found.enumerated().map { .init(id: $0.offset, track: $0.element.0, span: $0.element.1, score: $0.element.2, same: $0.element.3) }
            align_.searching = false
        }
    }
    /// Probar un candidato antes de elegirlo.
    func tryFill(_ c: AlignState.Candidate) {
        align_.listening = c.id; arrange()
        if let q = phrase(align_.review) { loopAround(q.proposed?.span ?? q.at.span) }
    }
    func chooseFill(_ c: AlignState.Candidate) {
        guard let s = align_.review else { return }
        align_.listening = nil
        editPhrase(s) { q in fill(&q, with: c); q.approved = true }
        align_.candidates = nil; align_.pick = s
        arrange()
    }
    func closeFill() { align_.candidates = nil; align_.searching = false; if align_.listening != nil { align_.listening = nil; arrange() } }

    // MARK: Revisar

    /// Lo que se revisa de un canal: cada falta sola; las dudosas seguidas, juntas.
    func runs(_ t: Track) -> [[Phrase]] {
        var out: [[Phrase]] = [], open = false
        for q in t.phrasing?.sorted ?? [] {
            if align_.allItems ? !q.pending : !q.asks { if !q.pending { open = false }; continue }
            if open, q.state != .missing, let last = out.last?.last, q.at.start - last.at.end < 4 { out[out.count - 1].append(q) } else { out.append([q]) }
            open = q.state != .missing
        }
        return out
    }
    /// Las que se deciden juntas con `s`.
    func run(_ s: AlignState.Pick) -> [Phrase] {
        guard let t = tracks.first(where: { $0.id == s.track }) else { return [] }
        return runs(t).first { $0.contains { $0.id == s.phrase } } ?? phrase(s).map { [$0] } ?? []
    }
    private func order(_ r: [Phrase], _ track: Int) -> (Double, Int, Double) { (-r.reduce(0) { $0 + ($1.weight ?? $1.at.end - $1.at.start) }, track, r.first?.at.start ?? 0) }
    /// Lo que espera una decisión, primero lo que más se nota (largo y fuerte).
    func pendingList(_ ids: Set<Int>) -> [AlignState.Pick] {
        tracks.enumerated().filter { ids.contains($0.element.id) }.flatMap { i, t in runs(t).map { (order($0, i), AlignState.Pick(track: t.id, phrase: $0[0].id)) } }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }
    var reviewCount: Int { pendingList(align_.reviewing.isEmpty ? selected : align_.reviewing).count }
    func startReview() {
        align_.reviewing = selected
        guard let first = pendingList(align_.reviewing).first else { align_.reviewing = []; return }
        visit(first)
    }
    /// N y ⇧N: la siguiente o la anterior en importancia, desde donde se está.
    func reviewStep(_ d: Int) {
        if align_.review == nil { startReview(); return }
        let all = pendingList(align_.reviewing)
        guard !all.isEmpty, let now = align_.review else { endReview(); return }
        func key(_ s: AlignState.Pick) -> (Double, Int, Double) { order(run(s), tracks.firstIndex { $0.id == s.track } ?? 0) }
        let here = align_.reviewKey
        let next = d > 0 ? all.first { key($0) > here && $0 != now } ?? all.first : all.last { key($0) < here && $0 != now } ?? all.last
        if let next { visit(next) }
    }
    private func loopAround(_ r: ClosedRange<Double>) {
        let loop = max(0, r.lowerBound - 0.8)...min(duration, r.upperBound + 0.6)
        align_.loop = loop; seek(loop.lowerBound)
        if !head.playing { togglePlay(); align_.loop = loop; if head.playing { seek(loop.lowerBound) } }
    }
    func visit(_ s: AlignState.Pick) {
        guard let q = phrase(s) else { return }
        closeFill()
        let together = run(s)
        align_.reviewKey = order(together, tracks.firstIndex { $0.id == s.track } ?? 0)
        selected = [s.track]; layout = .one; workspace = .voices; openTool = .align; showTools = true
        align_.review = s; align_.pick = s
        if align_.monitor == .mix { listen(.sides) } else { relisten() }
        var span = q.state == .missing ? q.at.span : q.at.span.union(q.proposed?.span ?? q.at.span)
        for p in together { span = span.union(p.at.span) }
        go(to: max(0, span.lowerBound - 1.2)...min(duration, span.upperBound + 1.2), pad: 0)
        loopAround(span)
    }
    func endReview() {
        guard align_.review != nil || !align_.reviewing.isEmpty else { return }
        closeFill()
        align_.review = nil; align_.loop = nil
        if head.playing { togglePlay() }
        if !align_.reviewing.isEmpty, align_.reviewing.count > 1 { selected = align_.reviewing; layout = .all }
        align_.reviewing = []; listen(.mix)
    }
    enum Verdict { case good, original, proposal, move, mute }
    /// Lo que se decide en la tarjeta vale para todas las juntas; salvo «Mover», pasa a la siguiente.
    func decide(_ v: Verdict) {
        guard let s = align_.review else { return }
        newStep()
        let ids = run(s).map(\.id), key = "decidir\(s.track) \(s.phrase)"
        if v == .proposal {
            editPhrases(s.track, key) { p, duration in for id in ids { PhrasePlan.restore(&p, id, duration: duration) } }
        } else {
            editPhrases(s.track, key) { p, _ in
                for i in p.phrases.indices where ids.contains(p.phrases[i].id) {
                    switch v {
                    case .good: p.phrases[i].approved = true
                    case .original: if p.phrases[i].own { p.phrases[i].at = p.phrases[i].identity; p.phrases[i].muted = false; p.phrases[i].touched = true } else { p.phrases[i].fill = nil; p.phrases[i].approved = true }
                    case .mute: p.phrases[i].muted = true; p.phrases[i].approved = true
                    case .move: p.phrases[i].approved = true; p.phrases[i].touched = true
                    case .proposal: break
                    }
                }
            }
        }
        if v == .move { align_.pick = s; return } // queda para moverla con el ratón o las flechas
        if pendingList(align_.reviewing).isEmpty { align_.summary = "Listo: no queda nada por revisar."; endReview() } else { reviewStep(1) }
    }
}

private extension ClosedRange where Bound == Double {
    func overlaps(s o: ClosedRange<Double>) -> Bool { Swift.min(upperBound, o.upperBound) - Swift.max(lowerBound, o.lowerBound) > 0.04 }
    func union(_ o: ClosedRange<Double>) -> ClosedRange<Double> { Swift.min(lowerBound, o.lowerBound)...Swift.max(upperBound, o.upperBound) }
}
