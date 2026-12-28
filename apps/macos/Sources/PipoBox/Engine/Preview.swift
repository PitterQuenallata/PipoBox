import Foundation

/// Onda procesada: del motor, o de `Preview` en los canales de ejemplo. Es clase para poder compararlo por identidad al dibujar.
/// Nadie lo modifica después de crearlo, por eso puede cruzar hilos.
final class Rendered: @unchecked Sendable {
    /// Lo que quita una herramienta, con las mismas columnas. `db`: cuánto baja (solo Eses y Golpes de P).
    struct Removed: Sendable { var tool: Tool, chain: Chain, up: [Float], down: [Float], db: [Float] }
    var removed: Removed?
    let source: Peaks
    var up: [Float], down: [Float], refUp: [Float], refDown: [Float], reduction: [Float]
    var deepest: Float = 0, peak: Float = 0, sourcePeak: Float = 0
    init(_ p: Peaks) {
        source = p; up = p.up; down = p.down; refUp = p.up; refDown = p.down
        reduction = [Float](repeating: 0, count: p.up.count)
    }
}

/// Vista previa sobre los picos, solo para los canales de ejemplo (sin audio). NO es el motor.
/// Equalizer, Eses, Golpes de P y Alinear todavía no cambian el dibujo.
enum Preview {
    static func lin(_ d: Double) -> Double { exp(d * 0.11512925464970229) } // 10^(d/20)
    static func dB(_ v: Double) -> Double { 8.685889638065037 * log(max(v, 1e-6)) }

    static func knee(_ x: Double, _ t: Double, _ r: Double, _ k: Double) -> Double {
        let o = x - t
        if o <= -k / 2 { return x }
        if o >= k / 2 { return t + o / r }
        let a = o + k / 2; return x + (1 / r - 1) * a * a / (2 * k)
    }

    /// Los puntos de la curva, o su B-spline si Splines está activo.
    static func polyline(_ d: CurveDynamics) -> [CurvePoint] {
        let p = d.points, n = p.count
        guard d.splines, n > 1 else { return p }
        func mirror(_ a: CurvePoint, _ b: CurvePoint) -> CurvePoint { CurvePoint(x: 2 * a.x - b.x, y: 2 * a.y - b.y) }
        let e = [mirror(p[0], p[1])] + p + [mirror(p[n - 1], p[n - 2])]
        var out = [p[0]]
        for i in 0..<(n - 1) {
            for s in 1...24 {
                let t = Double(s) / 24, u = 1 - t
                let w = [u * u * u / 6, (3 * t * t * t - 6 * t * t + 4) / 6, (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6, t * t * t / 6]
                var q = CurvePoint(x: 0, y: 0)
                for j in 0..<4 { q.x += w[j] * e[i + j].x; q.y += w[j] * e[i + j].y }
                out.append(q)
            }
        }
        return out
    }

    /// Curva de entrada a salida, en dB.
    static func curve(_ c: Chain) -> (Double) -> Double {
        switch c.model {
        case .optical: let t = -2 - c.optical.reduction * 0.25, r = c.optical.limit ? 10.0 : 3; return { knee($0, t, r, 14) }
        case .fet:
            let i = FET.ratios.firstIndex(of: c.fet.ratio) ?? 0, t = [-37.0, -34, -32, -30, -32][i], r = [5.0, 8, 12, 20, 20][i]
            return { knee($0, t, r, 2) }
        case .color: let v = c.color; return { knee($0, v.threshold, v.ratio, 6) }
        case .off: return { $0 }
        case .curve:
            let p = polyline(c.curve)
            return { x in
                let i = p.indices.dropFirst().first { x <= p[$0].x } ?? p.count - 1, a = p[i - 1], b = p[i]
                return a.y + (x - a.x) * (b.y - a.y) / max(0.01, b.x - a.x)
            }
        }
    }

    static func render(_ p: Peaks, _ c: Chain, cuts: [ClosedRange<Double>] = [], soft: [ClosedRange<Double>] = [], edits: [Edit] = []) -> Rendered {
        let out = Rendered(p), n = p.up.count, dt = 1000 / p.rate
        func k(_ ms: Double) -> Double { 1 - pow(0.01, dt / max(ms, 1)) }
        let raw = (0..<n).map { Double(max(p.up[$0], p.down[$0])) }
        out.sourcePeak = Float(raw.max() ?? 0)

        var keep = [Double](repeating: 1, count: n)
        if c.on.contains(.silence) {
            if c.autoSilence {
                let need = max(1, Int(c.silence.longerThan / dt)), t = lin(c.silence.below)
                var i = 0
                while i < n { var j = i; while j < n && raw[j] < t { j += 1 }; if j - i >= need { for m in i..<j { keep[m] = 0 } }; i = max(j, i + 1) }
            }
            for (list, g) in [(soft, 0.25), (cuts, 0)] {
                for r in list {
                    let a = Int(r.lowerBound * p.rate).clampedTo(0, n), b = Int((r.upperBound * p.rate).rounded(.up)).clampedTo(0, n)
                    if a < b { for m in a..<b { keep[m] = g } }
                }
            }
            for e in edits where e.on {
                let s = e.shape, a = Int(s.start * p.rate).clampedTo(0, n), b = Int((s.end * p.rate).rounded(.up)).clampedTo(0, n)
                if a < b { for m in a..<b { keep[m] = min(keep[m], SilencePlan.gain(min(s.end, max(s.start, (Double(m) + 0.5) / p.rate)), s.span, fadeIn: s.fadeIn / 1000, fadeOut: s.fadeOut / 1000, depth: s.depth)) } }
            }
        }

        let ig = c.on.contains(.amplify) ? lin(c.gain) : 1, on = c.on.contains(.dynamics) && c.model != .off
        let isCurve = c.model == .curve, opt = c.model == .optical, fet = c.model == .fet, d = c.curve, is3A = c.optical.type == "3A"
        let og = !on ? 1 : isCurve ? lin(d.inGain + d.outGain) : lin(opt ? c.optical.gain : fet ? c.fet.input + c.fet.output : c.color.gain)
        let offset = isCurve ? d.inGain - (d.rms ? 1.8 : 0) : fet ? c.fet.input : 0
        let f = curve(c), table = (0...1200).map { f(Double($0) / 10 - 100) } // −100…+20 dB cada 0.1
        let detA = k(d.detAttack), detR = k(d.detRelease), slowR = k(is3A ? 1800 : 4200), slowA = k(60)
        let att = k(isCurve ? d.attack : opt ? (is3A ? 15 : 40) : fet ? 4.5 * pow(0.0222, c.fet.attack / 100) : c.color.attack)
        let rel = k(isCurve ? d.release : opt ? (is3A ? 180 : 420) : fet ? 1900 * pow(80.0 / 1900, c.fet.release / 100) : c.color.release)
        let mix = fet ? c.fet.mix / 100 : !isCurve && !opt ? c.color.mix / 100 : 1, drive = c.model == .color && on ? 0.05 + c.color.saturation * 0.02 : 0
        let dry = fet ? (1 - mix) / og : 1 - mix // en el FET la señal directa no lleva sus ganancias
        var env = -90.0, g = 0.0, slow = 0.0, deepest = 0.0
        // Arreglos locales: escribir directo en las propiedades de la clase cuesta varias veces más.
        var up = p.up, down = p.down, refUp = p.up, refDown = p.down, reduction = out.reduction
        let pre = Float(fet ? ig : ig * og) // la referencia del FET no suma sus ganancias (ver AudioEngine.render)
        for i in 0..<n {
            var r = 0.0
            if on {
                let level = (dB(raw[i] * ig * keep[i]) + offset).clamped(-100, 20)
                if isCurve { env += (level - env) * (level > env ? detA : detR) } else { env = level }
                let want = table[Int((env + 100) * 10).clampedTo(0, 1200)] - env
                g += (want - g) * (want < g ? att : rel); slow += (want - slow) * (want < slow ? slowA : slowR)
                r = opt ? (g + slow) / 2 : g
            }
            let a = lin(r)
            func shape(_ s: Double) -> Double { ((drive > 0 ? tanh(drive * s * a) / drive : s * a) * mix + s * dry) * og * keep[i] }
            up[i] = Float(shape(Double(p.up[i]) * ig)); down[i] = Float(shape(Double(p.down[i]) * ig))
            refUp[i] = p.up[i] * pre; refDown[i] = p.down[i] * pre
            if keep[i] > 0 { reduction[i] = Float(max(0, -r)); deepest = min(deepest, r) }
        }
        if c.on.contains(.levels) {
            let s = (0..<n).map { Double(max(up[$0], down[$0])) }.filter { $0 > 0.01 }
            if !s.isEmpty {
                let z = Float(lin(c.voices.level) / max(1e-4, sqrt(s.reduce(0) { $0 + $1 * $1 } / Double(s.count))))
                for i in 0..<n { up[i] *= z; down[i] *= z; refUp[i] *= z; refDown[i] *= z }
            }
        }
        out.up = up; out.down = down; out.refUp = refUp; out.refDown = refDown; out.reduction = reduction; out.deepest = Float(deepest)
        out.peak = max(up.max() ?? 0, down.max() ?? 0)
        return out
    }
}
extension Int { func clampedTo(_ lo: Int, _ hi: Int) -> Int { Swift.min(hi, Swift.max(lo, self)) } }
