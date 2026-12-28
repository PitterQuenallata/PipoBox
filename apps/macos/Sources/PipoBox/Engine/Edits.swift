import Foundation

/// Un silenciado sobre el audio de un canal. El original nunca cambia: aplicar no es definitivo.
struct Edit: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case manual, auto, breath
        var title: String { switch self { case .manual: "Manual"; case .auto: "Silencio"; case .breath: "Respiración" } }
        var plural: String { switch self { case .manual: "Manuales"; case .auto: "Silencios"; case .breath: "Respiraciones" } }
    }
    struct Shape: Codable, Equatable, Sendable {
        var start, end: Double            // s
        var fadeOut, fadeIn: Double       // ms: al irse la voz y al volver
        var depth: Double                 // dB; −80 es silencio absoluto
        var span: ClosedRange<Double> { start...max(start, end) }
    }
    var id: Int
    var kind: Kind
    var shape: Shape
    var on = true, touched = false
    var origin: Shape? // lo propuesto, para volver
    var span: ClosedRange<Double> { shape.span }
    /// Ni reanalizar ni volver a aplicar la tocan.
    var kept: Bool { kind == .manual || touched }
}

/// Qué respiraciones se editan y cómo.
struct BreathRule: Codable, Equatable {
    var sensitivity = 60.0, minLength = 80.0, maxLength = 900.0, minLevel = -80.0, maxLevel = 0.0 // %, ms y dB
    var depth = -12.0, fadeIn = 20.0, fadeOut = 20.0, before = 0.0, after = 0.0 // margen negativo: agranda
    static let quick: [(name: String, rule: BreathRule)] = [("Suave", BreathRule(depth: -8, fadeIn: 40, fadeOut: 40, before: 10, after: 10)), ("Natural", BreathRule()),
                                                            ("Fuerte", BreathRule(depth: -30, fadeIn: 10, fadeOut: 10))]
    /// Profundidad, fundidos y márgenes de un ajuste rápido; qué se detecta queda.
    mutating func apply(_ q: BreathRule) { depth = q.depth; fadeIn = q.fadeIn; fadeOut = q.fadeOut; before = q.before; after = q.after }
    func matches(_ q: BreathRule) -> Bool { depth == q.depth && fadeIn == q.fadeIn && fadeOut == q.fadeOut && before == q.before && after == q.after }
    init(sensitivity: Double = 60, minLength: Double = 80, maxLength: Double = 900, minLevel: Double = -80, maxLevel: Double = 0,
         depth: Double = -12, fadeIn: Double = 20, fadeOut: Double = 20, before: Double = 0, after: Double = 0) {
        self.sensitivity = sensitivity; self.minLength = minLength; self.maxLength = maxLength; self.minLevel = minLevel; self.maxLevel = maxLevel
        self.depth = depth; self.fadeIn = fadeIn; self.fadeOut = fadeOut; self.before = before; self.after = after
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        func get(_ k: CodingKeys, _ v: inout Double) throws { v = try c.decodeIfPresent(Double.self, forKey: k) ?? v }
        try get(.sensitivity, &sensitivity); try get(.minLength, &minLength); try get(.maxLength, &maxLength); try get(.minLevel, &minLevel); try get(.maxLevel, &maxLevel)
        try get(.depth, &depth); try get(.fadeIn, &fadeIn); try get(.fadeOut, &fadeOut); try get(.before, &before); try get(.after, &after)
    }
}

/// Algo que se va a editar si se aplica.
struct Proposal: Equatable, Sendable { var kind: Edit.Kind, shape: Edit.Shape, key: String, skipped = false }

/// Cuentas de propuestas y ediciones. Todo puro, para probarlo.
enum EditPlan {
    typealias Found = (at: Double, span: ClosedRange<Double>)

    /// Una respiración pegada a otra edición: entre las dos el volumen subiría de golpe y volvería a bajar.
    /// Va un puente de centro a centro con la profundidad de la menos honda; sus fundidos quedan tapados por las dos.
    static func bridges(_ edits: [Edit], gap: Double = 0.1) -> [Edit.Shape] {
        let all = edits.filter(\.on).sorted { $0.shape.start < $1.shape.start }
        return zip(all, all.dropFirst()).compactMap { l, r in
            let a = l.shape, b = r.shape
            guard l.kind == .breath || r.kind == .breath, b.end > a.end, b.start - a.end <= gap else { return nil }
            let from = min((a.start + a.end) / 2, b.start), to = max((b.start + b.end) / 2, a.end)
            return Edit.Shape(start: from, end: to, fadeOut: 2, fadeIn: 2, depth: max(a.depth, b.depth))
        }
    }

    /// Márgenes: `before` respeta la voz que vuelve y `after` la que se fue. En los extremos del audio no hay voz.
    static func padded(_ r: ClosedRange<Double>, duration: Double, before: Double, after: Double) -> ClosedRange<Double>? {
        let a = r.lowerBound > 0.02 ? r.lowerBound + after / 1000 : r.lowerBound, b = r.upperBound < duration - 0.02 ? r.upperBound - before / 1000 : r.upperBound
        let lo = max(0, a), hi = min(duration, b)
        return hi - lo >= 0.005 ? lo...hi : nil
    }
    /// Los que se pisan o tocan (márgenes negativos) se unen.
    private static func joined(_ list: [Found]) -> [Found] {
        var out: [Found] = []
        for f in list.sorted(by: { $0.span.lowerBound < $1.span.lowerBound }) {
            if let l = out.last, f.span.lowerBound <= l.span.upperBound { out[out.count - 1].span = l.span.lowerBound...max(l.span.upperBound, f.span.upperBound) } else { out.append(f) }
        }
        return out
    }
    /// `pauses`: lo callado, sin márgenes.
    static func silences(_ pauses: [ClosedRange<Double>], duration: Double, rule: SilenceRule) -> [(at: Double, shape: Edit.Shape)] {
        joined(pauses.compactMap { r in padded(r, duration: duration, before: rule.before, after: rule.after).map { (r.lowerBound, $0) } })
            .map { ($0.at, Edit.Shape(start: $0.span.lowerBound, end: $0.span.upperBound, fadeOut: rule.fadeOut, fadeIn: rule.fadeIn, depth: rule.depth)) }
    }
    static func breaths(_ found: [Breath], duration: Double, rule: BreathRule) -> [(at: Double, shape: Edit.Shape)] {
        let kept = found.filter { b in
            let ms = (b.span.upperBound - b.span.lowerBound) * 1000
            return b.clarity >= 1 - rule.sensitivity / 100 && ms >= rule.minLength - 0.5 && ms <= rule.maxLength + 0.5 && b.level >= rule.minLevel && b.level <= rule.maxLevel
        }
        return joined(kept.compactMap { b in
            let a = max(0, b.span.lowerBound + rule.after / 1000), z = min(duration, b.span.upperBound - rule.before / 1000)
            return z - a >= 0.005 ? (b.span.lowerBound, a...z) : nil
        }).map { ($0.at, Edit.Shape(start: $0.span.lowerBound, end: $0.span.upperBound, fadeOut: rule.fadeOut, fadeIn: rule.fadeIn, depth: rule.depth)) }
    }
    /// Sin lo que ya decidió la persona: fuera lo que pisa una edición tocada, y lo que en su mayor parte ya es manual.
    static func free(_ list: [(at: Double, shape: Edit.Shape)], _ edits: [Edit]) -> [(at: Double, shape: Edit.Shape)] {
        let touched = SilencePlan.merged(edits.filter(\.touched).map(\.span)), manual = SilencePlan.merged(edits.filter { $0.kind == .manual && !$0.touched }.map(\.span))
        if touched.isEmpty && manual.isEmpty { return list }
        /// Cuánto de `r` cubren los tramos, ordenados y sin pisarse.
        func covered(_ v: [ClosedRange<Double>], _ r: ClosedRange<Double>) -> Double {
            var lo = 0, hi = v.count
            while lo < hi { let m = (lo + hi) / 2; if v[m].upperBound <= r.lowerBound { lo = m + 1 } else { hi = m } }
            var sum = 0.0
            while lo < v.count, v[lo].lowerBound < r.upperBound { sum += min(r.upperBound, v[lo].upperBound) - max(r.lowerBound, v[lo].lowerBound); lo += 1 }
            return sum
        }
        return list.filter { covered(touched, $0.shape.span) <= 0 && covered(manual, $0.shape.span) < 0.5 * ($0.shape.end - $0.shape.start) }
    }
    /// Lo que hacía la mesa antes (cortes, tramos a −12 dB y silencio automático) como ediciones, para que suene igual.
    static func legacy(cuts: [ClosedRange<Double>], soft: [ClosedRange<Double>], auto: [(at: Double, shape: Edit.Shape)], rule: SilenceRule) -> [(Edit.Kind, Edit.Shape)] {
        func shape(_ r: ClosedRange<Double>, _ depth: Double) -> Edit.Shape { .init(start: r.lowerBound, end: r.upperBound, fadeOut: rule.fadeOut, fadeIn: rule.fadeIn, depth: depth) }
        var automatic = auto.map(\.shape), manual = SilencePlan.merged(cuts)
        // Un corte que asoma fuera de un silencio automático total se une con él: separados dejarían un salto de volumen.
        if rule.depth <= -80 {
            var i = 0
            while i < manual.count {
                var r = manual[i]
                if let j = automatic.firstIndex(where: { $0.start <= r.upperBound && $0.end >= r.lowerBound && !($0.start <= r.lowerBound && $0.end >= r.upperBound) }) {
                    r = min(r.lowerBound, automatic[j].start)...max(r.upperBound, automatic[j].end); automatic.remove(at: j); manual[i] = r
                } else { i += 1 }
            }
            manual = SilencePlan.merged(manual)
        }
        let all: [(Edit.Kind, Edit.Shape)] = manual.map { (.manual, shape($0, -80)) } + SilencePlan.merged(soft).map { (.breath, shape($0, -12)) } + automatic.map { (.auto, $0) }
        // Antes, un fundido que no cabía se cortaba a la mitad del tramo (no en proporción).
        return all.map { kind, s in
            var s = s; let half = (s.end - s.start) * 500
            s.fadeIn = min(s.fadeIn, half); s.fadeOut = min(s.fadeOut, half)
            return (kind, s)
        }
    }
}
