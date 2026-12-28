import Foundation

/// Guía por grupo, cuál se sugiere y qué vale la pena revisar.
extension DeskModel {
    var generalGuide: Track? { tracks.first { $0.id == guide } }
    func groupGuide(_ g: Int) -> Track? { group(g)?.guide.flatMap { id in tracks.first { $0.id == id } } }
    /// Los canales que hacen de guía: las de grupo, y la general si alguien la sigue.
    var guideSet: Set<Int> {
        var own: [Int: Int] = [:]
        for g in groups { if let t = groupGuide(g.id) { own[g.id] = t.id } }
        var set = Set(own.values)
        if hasGuide, alignGuides || tracks.contains(where: { $0.id != guide && own[$0.group] == nil }) { set.insert(guide) }
        return set
    }
    /// Contra quién se acomoda cada canal. Una guía no se acomoda (salvo, si se pide, las de grupo contra la general).
    func target(_ t: Track, among guides: Set<Int>? = nil) -> Track? {
        if (guides ?? guideSet).contains(t.id) { return alignGuides && t.id != guide ? generalGuide : nil }
        let lead = groupGuide(t.group) ?? generalGuide
        return lead?.id == t.id ? nil : lead // nadie se sigue a sí mismo
    }
    /// La que se dibuja arriba: la suya, o él mismo si es guía.
    func shownGuide(_ t: Track) -> Track? { target(t) ?? (guideSet.contains(t.id) ? t : nil) }
    func guideKey(_ t: Track?) -> String { t?.url?.path ?? "" }
    /// Algún elegido se analizó contra otra guía que la que hoy le toca.
    var guideChanged: Bool {
        let guides = guideSet
        return chosen.contains { t in
            guard let p = t.phrasing else { return false }
            if let g = target(t, among: guides) { return p.guide != guideKey(g) }
            return !guides.contains(t.id)
        }
    }

    // MARK: Lo que vale la pena revisar

    /// Dónde canta un canal, en casilleros de 50 ms, y su nivel habitual.
    nonisolated static func activity(_ p: Peaks) -> (on: [Bool], top: [Float], ref: Float) {
        let step = max(1, Int(p.rate * 0.05)), n = p.up.count / step
        var top = [Float](repeating: 0, count: n)
        for k in 0..<n { var m: Float = 0; for i in k * step..<(k + 1) * step { m = max(m, max(p.up[i], p.down[i])) }; top[k] = m }
        let loud = top.filter { $0 > 0.003 }.sorted()
        let ref = loud.isEmpty ? 1 : loud[loud.count * 9 / 10]
        return (top.map { $0 > max(0.003, ref * 0.06) }, top, ref)
    }
    private func activityKey(_ t: Track) -> String { "\(t.engineID ?? -1) \(t.id)" }
    /// Fuera del hilo principal: con muchos canales largos se nota.
    func prepareActivity() async {
        let wanted = tracks.map { (activityKey($0), $0.peaks) }.filter { align_.activity[$0.0] == nil }
        if wanted.isEmpty { return }
        let found = await Task.detached { wanted.map { ($0.0, Self.activity($0.1)) } }.value
        for (k, a) in found { align_.activity[k] = a }
    }
    private func activity(of t: Track) -> (on: [Bool], top: [Float], ref: Float) {
        let key = activityKey(t)
        if let a = align_.activity[key] { return a }
        let a = Self.activity(t.peaks); align_.activity[key] = a; return a
    }
    private func cells(_ r: ClosedRange<Double>, _ n: Int) -> Range<Int> { let a = max(0, min(n, Int(r.lowerBound / 0.05))); return a..<max(a, min(n, Int((r.upperBound / 0.05).rounded(.up)))) }
    /// Anota en cada frase cuánto importa y si es tan chica (o tan normal en el grupo) que no hace falta preguntar.
    func weigh(_ phrases: inout [Phrase], of t: Track, guide g: Track) {
        let own = activity(of: t), lead = activity(of: g)
        let others = tracks.filter { $0.group == t.group && t.group != ChannelGroup.none && $0.id != t.id && $0.id != g.id }.map { activity(of: $0) }
        for i in phrases.indices {
            let q = phrases[i], missing = q.state == .missing
            let span = missing ? q.at.span : q.src, a = missing ? lead : own
            let peak = cells(span, a.top.count).map { a.top[$0] }.max() ?? 0
            let db = 20 * log10(Double(max(peak, 1e-5) / a.ref)), length = span.upperBound - span.lowerBound
            phrases[i].weight = length * ((db + 36) / 36).clamped(0.05, 1)
            var minor = length < (missing ? 0.6 : 0.5) || db < -26
            if missing, !minor, !others.isEmpty { // la mayoría del grupo tampoco canta ahí
                let singing = others.filter { o in let r = cells(span, o.on.count); return !r.isEmpty && Double(r.filter { o.on[$0] }.count) >= 0.35 * Double(r.count) }.count
                minor = singing * 2 < others.count
            }
            phrases[i].minor = minor ? true : nil
        }
    }

    // MARK: Sugerir guías

    /// De cada grupo, la voz que más coincide con la mayoría en dónde canta y cuándo ataca; cantar de menos pesa más.
    nonisolated static func representative(_ voices: [(id: Int, peaks: Peaks)]) -> Int? {
        guard voices.count > 1 else { return voices.first?.id }
        let a = voices.map { activity($0.peaks).on }, o = voices.map { Events.onsets(up: $0.peaks.up, down: $0.peaks.down, rate: $0.peaks.rate) }
        let n = a.map(\.count).max() ?? 0
        let most = (0..<n).map { k in a.filter { k < $0.count && $0[k] }.count * 2 > voices.count }
        func near(_ x: [Double], _ y: [Double]) -> Double {
            if x.isEmpty { return 0 }
            var j = 0, hit = 0
            for t in x { while j + 1 < y.count, abs(y[j + 1] - t) <= abs(y[j] - t) { j += 1 }; if j < y.count, abs(y[j] - t) < 0.12 { hit += 1 } }
            return Double(hit) / Double(x.count)
        }
        let scores = voices.indices.map { i in
            var both = 0, miss = 0, extra = 0
            for k in 0..<n { let s = k < a[i].count && a[i][k]; if s && most[k] { both += 1 } else if most[k] { miss += 1 } else if s { extra += 1 } }
            let song = Double(5 * both) / Double(max(1, 5 * both + 4 * miss + extra)) // F2
            let attacks = voices.indices.filter { $0 != i }.map { (near(o[i], o[$0]) + near(o[$0], o[i])) / 2 }.reduce(0, +) / Double(voices.count - 1)
            return 0.55 * song + 0.45 * attacks
        }
        return voices[scores.indices.max { scores[$0] < scores[$1] }!].id
    }
    /// Solo propone: no cambia nada hasta que se acepte.
    @discardableResult func suggestGuides() -> Task<Void, Never> {
        let sets = groups.map { g in (g.id, tracks.filter { $0.group == g.id }.map { (id: $0.id, peaks: $0.peaks) }) }.filter { $0.1.count > 1 }
        align_.suggesting = true
        return Task {
            let found = await Task.detached { sets.compactMap { g, v in Self.representative(v).map { (g, $0) } } }.value
            align_.suggestion = Dictionary(uniqueKeysWithValues: found); align_.suggesting = false
        }
    }
}
