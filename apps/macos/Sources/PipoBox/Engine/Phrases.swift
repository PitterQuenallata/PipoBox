import CPipoBox
import Foundation

/// Una frase del canal: qué tramo de su audio es (`src`) y dónde queda (`at`). El original nunca cambia.
struct Phrase: Codable, Equatable, Identifiable, Sendable {
    enum State: Int, Codable, Sendable { case moved, doubt, nomatch, missing, extra, manual }
    struct Point: Codable, Equatable, Sendable { var src, dst: Double }
    struct Map: Codable, Equatable, Sendable {
        var start, end: Double, points: [Point] = []
        var span: ClosedRange<Double> { start...max(start, end) }
    }
    /// Relleno de una falta: el audio sale de otra parte (`track`), con su volumen y fundidos.
    struct Fill: Codable, Equatable, Sendable { var track: Int, gain = 0.0, fadeIn = 25.0, fadeOut = 40.0, shift = 0.0 } // dB y ms

    var id: Int
    var src: ClosedRange<Double>
    var at: Map
    var proposed: Map? // lo que propuso el análisis
    var confidence = 1.0
    var state: State
    var muted = false, touched = false, approved = false, pinned = false
    var fill: Fill?
    var weight: Double? // cuánto importa: duración y nivel
    var minor: Bool?    // respiración, ruido o donde el grupo calla: se cuenta, pero no se pide revisar

    /// Mueve audio propio (lo que falta no tiene).
    var own: Bool { state != .missing }
    var identity: Map { Map(start: src.lowerBound, end: src.upperBound) }
    var still: Bool { at.points.allSatisfy { abs($0.dst - $0.src) < 1e-6 } && abs(at.start - src.lowerBound) < 1e-6 && abs(at.end - src.upperBound) < 1e-6 }
    /// Ni reanalizar la toca.
    var kept: Bool { touched || approved || pinned || fill != nil }
    /// Espera una decisión en «Revisar».
    var pending: Bool { !touched && !approved && !pinned && fill == nil && (state == .doubt || state == .nomatch || state == .missing) }
    /// «Revisar» la pide.
    var asks: Bool { pending && minor != true }
}

/// Lo que Alinear hizo en un canal.
struct Phrasing: Codable, Equatable, Sendable {
    var phrases: [Phrase] = []
    var guide: String // contra qué audio se analizó
    var sorted: [Phrase] { phrases.sorted { ($0.at.start, $0.id) < ($1.at.start, $1.id) } }
    /// Las propias, en el orden del audio: nunca se cruzan ni se pisan.
    var own: [Phrase] { phrases.filter(\.own).sorted { ($0.src.lowerBound, $0.id) < ($1.src.lowerBound, $1.id) } }
}

/// Instantes del audio propio ↔ del resultado, rectas entre puntos; en las pausas también.
struct Warp: Equatable {
    var src: [Double] = [0], dst: [Double] = [0]
    init(_ p: Phrasing?, duration: Double) {
        for q in p?.own ?? [] {
            add(q.src.lowerBound, q.at.start)
            for k in q.at.points { add(k.src, k.dst) }
            add(q.src.upperBound, q.at.end)
        }
        add(duration, duration)
    }
    private mutating func add(_ s: Double, _ d: Double) { if s > src.last! + 1e-9, d > dst.last! + 1e-9 { src.append(s); dst.append(d) } }
    var identity: Bool { zip(src, dst).allSatisfy { abs($0 - $1) < 1e-6 } }
    private static func map(_ t: Double, _ a: [Double], _ b: [Double]) -> Double {
        var lo = 0, hi = a.count - 1
        if t <= a[0] { return t }
        if t >= a[hi] { return b[hi] + t - a[hi] }
        while hi - lo > 1 { let m = (lo + hi) / 2; if a[m] <= t { lo = m } else { hi = m } }
        return b[lo] + (t - a[lo]) * (b[hi] - b[lo]) / (a[hi] - a[lo])
    }
    func out(_ t: Double) -> Double { Self.map(t, src, dst) }
    func source(_ t: Double) -> Double { Self.map(t, dst, src) }
}

/// Cambios sobre las frases. Todo puro, para probarlo.
enum PhrasePlan {
    static let least = 0.05 // s: lo más corta que puede quedar una frase o un tramo entre puntos

    /// Entre qué instantes puede estar la propia `id` sin pisar a las vecinas.
    static func room(_ p: Phrasing, _ id: Int, duration: Double) -> ClosedRange<Double> {
        let own = p.own
        guard let i = own.firstIndex(where: { $0.id == id }) else { return 0...duration }
        let lo = i > 0 ? own[i - 1].at.end : 0, hi = i + 1 < own.count ? own[i + 1].at.start : duration
        return lo...max(lo, hi)
    }
    private static func shift(_ m: inout Phrase.Map, _ d: Double) { m.start += d; m.end += d; for k in m.points.indices { m.points[k].dst += d } }

    /// Mueve la frase. Sin `push` se detiene en la vecina; con él la empuja.
    static func move(_ p: inout Phrasing, _ id: Int, by d: Double, push: Bool, duration: Double) {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }) else { return }
        let q = p.phrases[i]
        if !q.own { // falta rellena: el relleno se mueve libre
            var m = q.at; shift(&m, d.clamped(-q.at.start, duration - q.at.end)); p.phrases[i].at = m; p.phrases[i].touched = true; return
        }
        let own = p.own, k = own.firstIndex { $0.id == id }!
        var step = d
        if push {
            // Las del camino ceden lo que haga falta; las que no se mueven nunca, frenan.
            let ahead = d > 0 ? Array(own[(k + 1)...]) : own[..<k].reversed()
            var limit = d > 0 ? duration : 0.0, stack = 0.0
            for n in ahead { if n.pinned { limit = d > 0 ? n.at.start : n.at.end; break }; stack += n.at.end - n.at.start }
            step = d > 0 ? min(d, max(0, limit - stack - q.at.end)) : max(d, min(0, limit + stack - q.at.start))
        } else {
            let r = room(p, id, duration: duration)
            step = d.clamped(min(0, r.lowerBound - q.at.start), max(0, r.upperBound - q.at.end))
        }
        if abs(step) < 1e-9 { return }
        var m = q.at; shift(&m, step); p.phrases[i].at = m; p.phrases[i].touched = true
        if push {
            var edge = step > 0 ? m.end : m.start
            for n in step > 0 ? Array(own[(k + 1)...]) : own[..<k].reversed() {
                let over = step > 0 ? edge - n.at.start : edge - n.at.end
                guard step > 0 ? over > 1e-9 : over < -1e-9, let j = p.phrases.firstIndex(where: { $0.id == n.id }) else { break }
                var o = n.at; shift(&o, over); p.phrases[j].at = o; p.phrases[j].touched = true; edge = step > 0 ? o.end : o.start
            }
        }
    }
    /// Estira o acorta desde un borde; los puntos se reparten en proporción al lado que no se mueve.
    static func stretch(_ p: inout Phrasing, _ id: Int, end: Bool, to t: Double, duration: Double) {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }) else { return }
        var q = p.phrases[i]
        let r = q.own ? room(p, id, duration: duration) : 0...duration
        if end {
            let fixed = q.at.points.last?.dst ?? q.at.start
            q.at.end = t.clamped(fixed + least, max(fixed + least, r.upperBound))
        } else {
            let fixed = q.at.points.first?.dst ?? q.at.end
            q.at.start = t.clamped(min(r.lowerBound, fixed - least), fixed - least)
        }
        if q != p.phrases[i] { q.touched = true; p.phrases[i] = q }
    }
    /// Punto de ajuste en el instante `t` del resultado.
    @discardableResult static func addPoint(_ p: inout Phrasing, _ id: Int, at t: Double, duration: Double) -> Int? {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }), p.phrases[i].own else { return nil }
        let w = Warp(p, duration: duration), m = p.phrases[i].at, k = m.points.firstIndex { $0.dst > t } ?? m.points.count
        let lo = k > 0 ? m.points[k - 1].dst : m.start, hi = k < m.points.count ? m.points[k].dst : m.end
        guard t > lo + least / 2, t < hi - least / 2 else { return nil }
        p.phrases[i].at.points.insert(.init(src: w.source(t), dst: t), at: k); p.phrases[i].touched = true
        return k
    }
    static func movePoint(_ p: inout Phrasing, _ id: Int, _ k: Int, to t: Double) {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }), p.phrases[i].at.points.indices.contains(k) else { return }
        let m = p.phrases[i].at
        let lo = (k > 0 ? m.points[k - 1].dst : m.start) + least / 2, hi = (k + 1 < m.points.count ? m.points[k + 1].dst : m.end) - least / 2
        let v = t.clamped(lo, max(lo, hi))
        if v != m.points[k].dst { p.phrases[i].at.points[k].dst = v; p.phrases[i].touched = true }
    }
    static func removePoint(_ p: inout Phrasing, _ id: Int, _ k: Int) {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }), p.phrases[i].at.points.indices.contains(k) else { return }
        p.phrases[i].at.points.remove(at: k); p.phrases[i].touched = true
    }
    /// Divide en `t` (del resultado). Devuelve false si queda muy cerca de un borde.
    @discardableResult static func split(_ p: inout Phrasing, _ id: Int, at t: Double, new: Int, duration: Double) -> Bool {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }), p.phrases[i].own, t > p.phrases[i].at.start + least, t < p.phrases[i].at.end - least else { return false }
        let w = Warp(p, duration: duration), q = p.phrases[i], s = w.source(t).clamped(q.src.lowerBound + 0.001, q.src.upperBound - 0.001)
        var a = q, b = q
        a.src = q.src.lowerBound...s; a.at = .init(start: q.at.start, end: t, points: q.at.points.filter { $0.dst < t - least / 2 }); a.proposed = nil; a.touched = true
        b.id = new; b.src = s...q.src.upperBound; b.at = .init(start: t, end: q.at.end, points: q.at.points.filter { $0.dst > t + least / 2 }); b.proposed = nil; b.touched = true
        p.phrases[i] = a; p.phrases.append(b)
        return true
    }
    /// Une con la propia que le sigue.
    static func join(_ p: inout Phrasing, _ id: Int) {
        let own = p.own
        guard let k = own.firstIndex(where: { $0.id == id }), k + 1 < own.count, let i = p.phrases.firstIndex(where: { $0.id == id }) else { return }
        let a = own[k], b = own[k + 1]
        var q = a
        q.src = a.src.lowerBound...b.src.upperBound
        q.at = .init(start: a.at.start, end: b.at.end, points: a.at.points + [.init(src: a.src.upperBound, dst: a.at.end)]
                     + (b.src.lowerBound > a.src.upperBound + 0.001 && b.at.start > a.at.end + 0.001 ? [.init(src: b.src.lowerBound, dst: b.at.start)] : []) + b.at.points)
        q.proposed = nil; q.touched = true; q.muted = a.muted && b.muted
        p.phrases[i] = q; p.phrases.removeAll { $0.id == b.id }
    }

    /// Vuelve a lo que propuso el análisis, sin pisar a las vecinas.
    static func restore(_ p: inout Phrasing, _ id: Int, duration: Double) {
        guard let i = p.phrases.firstIndex(where: { $0.id == id }), let m = p.phrases[i].proposed else { return }
        p.phrases[i].muted = false; p.phrases[i].pinned = false
        if !p.phrases[i].own { p.phrases[i].fill = nil; p.phrases[i].approved = false; p.phrases[i].at = m; return }
        let r = room(p, id, duration: duration)
        var v = m; v.start = max(v.start, r.lowerBound); v.end = max(v.start + least, min(v.end, r.upperBound)); v.points.removeAll { $0.dst <= v.start || $0.dst >= v.end }
        p.phrases[i].at = v; p.phrases[i].touched = false; p.phrases[i].approved = true
    }

    /// Reanalizar: entra lo nuevo y queda lo corregido a mano, lo dado por bueno y los rellenos.
    /// `range`: solo se reemplaza lo que toca ese tramo.
    static func merge(_ old: [Phrase], _ new: [Phrase], range: ClosedRange<Double>? = nil, duration: Double) -> [Phrase] {
        let keep = old.filter { q in q.kept || range.map { !$0.overlaps(q.src) && !$0.overlaps(q.at.span) } ?? false }
        func touch(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Bool { min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound) > 0.04 }
        let fresh = new.filter { n in !keep.contains { k in n.own ? (k.own && touch(k.src, n.src)) : (touch(k.at.span, n.at.span) && (!k.own || !k.still)) } }
        var all = keep + fresh
        // Lo nuevo no puede pisar ni cruzar lo que queda: si no entra donde proponía, se queda en su sitio.
        let order = all.indices.filter { all[$0].own }.sorted { all[$0].src.lowerBound < all[$1].src.lowerBound }
        var drop: Set<Int> = []
        for (k, i) in order.enumerated() where !all[i].kept {
            let lo = order[..<k].last { !drop.contains($0) }.map { all[$0].at.end } ?? 0
            let hi = order[(k + 1)...].first { all[$0].kept }.map { all[$0].at.start } ?? duration
            var m = all[i].at
            if m.start < lo - 1e-9 || m.end > hi + 1e-9 {
                m.start = max(m.start, lo); m.end = min(m.end, hi); m.points.removeAll { $0.dst <= m.start + 0.01 || $0.dst >= m.end - 0.01 }
                if m.end - m.start < least { if all[i].identity.start >= lo, all[i].identity.end <= hi { m = all[i].identity } else { drop.insert(i); continue } }
                all[i].at = m
            }
        }
        all = all.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        return all.sorted { ($0.at.start, $0.id) < ($1.at.start, $1.id) }
    }
}

/// Un trozo que se manda al motor.
struct Clip: Equatable, Sendable {
    var src: ClosedRange<Double>, at: Phrase.Map
    var from: Int32 = -1, over = false, mute = false, gain = 0.0, fadeIn = 0.0, fadeOut = 0.0

    /// Las frases como trozos. `engine`: el canal del motor de un canal de la mesa.
    static func list(_ p: Phrasing, engine: (Int) -> Int32?) -> [Clip] {
        p.phrases.compactMap { q in
            if q.own { return Clip(src: q.src, at: q.pinned ? q.identity : q.at, mute: q.muted) }
            guard let f = q.fill, !q.muted, let e = engine(f.track) else { return nil }
            var m = q.at; let d = f.shift / 1000; m.start += d; m.end += d
            return Clip(src: q.src, at: m, from: e, over: true, gain: f.gain, fadeIn: f.fadeIn, fadeOut: f.fadeOut)
        }
    }
    /// No cambia nada: no hace falta ni mandarlo.
    var idle: Bool { !over && !mute && at.start == src.lowerBound && at.end == src.upperBound && at.points.allSatisfy { $0.src == $0.dst } }
}

extension AudioEngine {
    /// Reemplaza el mapa de frases del canal. Fuera del hilo principal.
    func setClips(_ id: Int32, _ clips: [Clip]) throws {
        var points: [pb_point] = []
        let list = clips.map { c in
            let first = points.count
            points += c.at.points.map { pb_point(src: $0.src, dst: $0.dst) }
            return pb_clip(src_start: c.src.lowerBound, src_end: c.src.upperBound, dst_start: c.at.start, dst_end: c.at.end,
                           point_first: Int32(first), point_count: Int32(c.at.points.count), from_id: c.from, over: c.over ? 1 : 0, mute: c.mute ? 1 : 0,
                           gain_db: c.gain, fade_in_ms: c.fadeIn, fade_out_ms: c.fadeOut)
        }
        if pb_track_set_clips(handle, id, list, Int32(list.count), points, Int32(points.count)) == 0 { throw Self.lastError() }
    }
    /// Tarda. Las frases del canal contra la guía, con lo propuesto en `proposed`; solo lo seguro viene aplicado.
    func phrases(_ id: Int32, guide: Int32, amount: Double, stretch: Double, search: Double, strict: Double, range: ClosedRange<Double>?, _ work: Work) throws -> [Phrase] {
        var o = pb_align_options(amount: amount, max_stretch: stretch, search_ms: search, strictness: strict), total: Int32 = 0
        var out = [pb_phrase](repeating: pb_phrase(), count: 4000), points = [pb_point](repeating: pb_point(), count: 40000)
        let n = withExtendedLifetime(work) {
            pb_track_analyze_phrases(handle, id, guide, &o, range?.lowerBound ?? 0, range?.upperBound ?? 0, &out, Int32(out.count), &points, Int32(points.count), &total,
                                     Work.callback, Unmanaged.passUnretained(work).toOpaque())
        }
        guard n >= 0 else { throw Self.lastError() }
        return out.prefix(Int(n)).enumerated().map { i, p in
            let state = Phrase.State(rawValue: Int(p.state)) ?? .doubt
            let src = p.src_start...max(p.src_start, p.src_end)
            let map = Phrase.Map(start: p.dst_start, end: p.dst_end, points: (0..<Int(p.point_count)).map { let q = points[Int(p.point_first) + $0]; return .init(src: q.src, dst: q.dst) })
            var q = Phrase(id: i, src: src, at: map, proposed: map, confidence: p.confidence, state: state)
            if state == .missing { q.src = map.span } else if state != .moved { q.at = q.identity } // ante la duda, no mover
            return q
        }
    }
    /// Dónde canta `id` algo parecido a lo de la guía en ese tramo.
    func match(_ id: Int32, guide: Int32, span: ClosedRange<Double>, radius: Double) -> [(span: ClosedRange<Double>, score: Double)] {
        var out = [pb_candidate](repeating: pb_candidate(), count: 8)
        let n = pb_track_match(handle, id, guide, span.lowerBound, span.upperBound, radius, &out, 8)
        return out.prefix(max(0, Int(n))).map { ($0.start...max($0.start, $0.end), $0.score) }
    }
    /// Solo escucha: dos canales, a los lados o al centro; left -1 vuelve a lo normal.
    func setPair(_ left: Int32, _ right: Int32, center: Bool) { pb_set_listen_pair(handle, left, right, center ? 1 : 0) }
}

/// Lleva al motor el último mapa de cada canal, sin esperas: uno por canal a la vez y gana el último.
@MainActor final class Arranger {
    let limit = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    var engine: AudioEngine?
    var done: (Int32) -> Void = { _ in }
    var report: (String) -> Void = { _ in }
    private var wanted: [Int32: [Clip]] = [:]
    private(set) var applied: [Int32: [Clip]] = [:]
    private var running: Set<Int32> = []
    var idle: Bool { running.isEmpty && pending.isEmpty }
    var pending: Set<Int32> { Set(wanted.keys.filter { wanted[$0] != applied[$0] ?? [] }) }
    func want(_ e: Int32, _ clips: [Clip]) {
        let c = clips.allSatisfy(\.idle) ? [] : clips
        if wanted[e] ?? [] == c { return }
        wanted[e] = c; pump()
    }
    /// Cambió el audio de base de un canal: los rellenos que salen de él se vuelven a mandar.
    func refill(from source: Int32) {
        for (e, c) in wanted where c.contains(where: { $0.from == source }) { applied[e] = nil }
        pump()
    }
    func forget(_ e: Int32) { wanted[e] = nil; applied[e] = nil }
    private func pump() {
        guard let engine else { return }
        for e in pending.sorted() where running.count < limit && !running.contains(e) {
            let c = wanted[e] ?? []
            running.insert(e)
            DispatchQueue.global(qos: .userInitiated).async {
                var error: String?
                do { try engine.setClips(e, c) } catch let x { error = (x as? EngineError)?.text ?? "\(x)" }
                DispatchQueue.main.async { [weak self, error] in
                    guard let self else { return }
                    running.remove(e)
                    if wanted[e] != nil { applied[e] = c; if let error { report(error) } else { done(e) } }
                    pump()
                }
            }
        }
    }
}
