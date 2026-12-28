import CPipoBox
import IOSurface
import QuartzCore

/// Una edición o una propuesta sobre la onda.
struct WaveMark: Equatable, Sendable {
    enum State: Equatable, Sendable { case applied, chosen, off, proposal, discarded }
    var id = 0, key = "" // id de la edición, o clave de la propuesta
    var shape: Edit.Shape, state: State
    var isEdit: Bool { state == .applied || state == .chosen || state == .off }
}

/// Lo que se dibuja sobre la onda además de la señal.
struct WaveStyle: Equatable {
    var marks: [WaveMark] = []
    var dim = false // la herramienta Silencio está cerrada: lo aplicado se ve tenue
    var threshold: Double? // dB; línea arrastrable
    var reduction = false // línea fina de compresión
    var editable = false // las ediciones se eligen y se arrastran
}

/// Todo lo necesario para pintar fuera del hilo principal.
struct WaveJob: Sendable {
    var data: Rendered, visible: ClosedRange<Double>
    var w: Int, h: Int, scale: Double
    var color: SIMD3<Float> = [0, 0, 0] // 0 a 255
    var processed = true, detailed = false, aligned = false, tall = 1.0 // zoom vertical
    var original: Series?, proc: Series?, removed: Series? // tramos a pedido
    var marks: [WaveMark] = []
    var dim = false, handles = false
    var threshold: Double?, reduction = false, events: [ClosedRange<Double>] = []
    var light = false // tema claro
    var classic: ClassicPalette?, unit = RulerUnit.db, invert = false // Clásica; `invert`: también la versión de la selección
}

/// Una columna de píxeles.
struct PixelColumn { var lo: Float = 0, hi: Float = 0, rms: Float = 0, ghostLo: Float = 0, ghostHi: Float = 0, redLo: Float = 0, redHi: Float = 0, on = false }

enum WavePaint {
    /// Amplitud 1 (0 dB) ocupa esta parte de la mitad del alto.
    static func fill(_ detailed: Bool) -> Double { detailed ? 0.92 : 0.96 }
    static let lane = 9.0 // puntos del carril de marcas
    /// Altura de la curva de ganancia para `k` (lineal), en una onda de `h` puntos.
    static func gainY(_ k: Double, height h: Double) -> Double { h - 2 - k * (h - 4 - lane * 0.5) }
    static let markDBs: [Double] = [0, -3, -6, -9, -12, -18, -24, -30, -36, -48]
    /// Las líneas de dB que entran con al menos `gap` puntos entre sí.
    static func dbMarks(half: Double, limit: Double = .infinity, gap: Double = 15) -> [Double] {
        var out: [Double] = [], last = Double.infinity
        for d in markDBs { let y = Preview.lin(d) * half; if y <= limit && last - y >= gap && y >= gap { out.append(d); last = y } }
        return out
    }

    /// Valor de una columna de picos en `t`, interpolado entre centros.
    private static func at(_ v: [Float], _ i: Double) -> Float {
        let p = max(0, min(Double(v.count - 1), i - 0.5)), k = Int(p), f = Float(p - Double(k))
        return v[k] + (v[min(k + 1, v.count - 1)] - v[k]) * f
    }
    /// Cuánto hay que escalar el original para llegar a `out`, en el instante de la columna `i`.
    static func gain(_ out: [Float], _ source: [Float], _ i: Double) -> Float {
        let s = at(source, i), o = at(out, i)
        return s < 1e-4 ? (o < 1e-4 ? 0 : 1) : min(200, o / s)
    }

    /// Valor de una serie de muestras en `t`, con recta entre muestras.
    static func sample(_ s: Series, _ t: Double) -> Float {
        let p = max(0, min(Double(s.lo.count - 1), (t - s.start) * s.rate)), k = Int(p), f = Float(p - Double(k))
        return s.hi[k] + (s.hi[min(k + 1, s.hi.count - 1)] - s.hi[k]) * f
    }

    /// Las columnas a dibujar. `samples`: ya se ve muestra por muestra (línea).
    static func columns(_ n: WaveJob) -> (cols: [PixelColumn], samples: Series?) {
        let d = n.data, src = d.source, rate = src.rate, v = n.visible, per = (v.upperBound - v.lowerBound) / Double(n.w)
        var out = [PixelColumn](repeating: PixelColumn(), count: n.w)
        let pyramid = src.fine, duration = pyramid?.duration ?? src.duration
        // El nivel de detalle del original: el tramo pedido si es más fino que la pirámide, y si no, la pirámide.
        let level = pyramid?.level(secondsPerPixel: per)
        let fine = n.original.flatMap { s in level.map { 1 / s.rate < 1 / $0.rate } ?? true ? s : nil }
        let detail = per * rate < 1 // más cerca que las columnas del motor
        let sr = pyramid?.sampleRate ?? 48000
        func isSamples(_ s: Series?) -> Bool { s.map { abs($0.rate - sr) < 1 && per * $0.rate < ViewPlan.line } ?? false }
        let line: Series? = n.processed ? (isSamples(n.proc) ? n.proc : isSamples(fine) && !n.aligned ? fine : nil) : (isSamples(fine) ? fine : nil)
        let scaled = n.processed && line != nil && !isSamples(n.proc)

        for x in 0..<n.w {
            let a = v.lowerBound + Double(x) * per, b = a + per
            if a >= duration || b <= 0 { continue }
            var c = PixelColumn(); c.on = true
            let i = (a + per / 2) * rate
            let base = fine?.get(a, b) ?? level?.get(a, b) ?? {
                let up = Float(Peaks.sample(src.up, a * rate, b * rate)), down = Float(Peaks.sample(src.down, a * rate, b * rate))
                return (lo: -down, hi: up, rms: 0)
            }()
            if !n.processed { (c.lo, c.hi, c.rms) = base }
            else {
                if let p = n.proc?.get(a, b) { (c.lo, c.hi, c.rms) = p }
                else if detail && !n.aligned { // respaldo: la forma del original con la ganancia de cada columna del motor
                    let gu = gain(d.up, src.up, i), gd = gain(d.down, src.down, i)
                    c.hi = base.hi * (base.hi >= 0 ? gu : gd); c.lo = base.lo * (base.lo <= 0 ? gd : gu); c.rms = base.rms * (gu + gd) / 2
                } else {
                    let up = Float(Peaks.sample(d.up, a * rate, max(b * rate, a * rate + 0.02))), down = Float(Peaks.sample(d.down, a * rate, max(b * rate, a * rate + 0.02)))
                    c.hi = up; c.lo = -down
                    let s = max(base.hi, -base.lo)
                    c.rms = s > 1e-5 ? min(max(up, down), base.rms * max(up, down) / s) : 0
                }
                // Lo que el compresor recorta: la referencia sin compresión, solo donde asoma.
                // Se compara columna con columna del mismo cálculo, para que no asome donde no se recortó nada.
                if !n.aligned {
                    let to = max(b * rate, a * rate + 0.02)
                    let ru = Float(Peaks.sample(d.refUp, a * rate, to)), rd = Float(Peaks.sample(d.refDown, a * rate, to))
                    let ou = Float(Peaks.sample(d.up, a * rate, to)), od = Float(Peaks.sample(d.down, a * rate, to))
                    if ru > ou * 1.04 + 0.002 || rd > od * 1.04 + 0.002 {
                        c.ghostHi = detail ? max(c.hi, c.hi * min(20, ru / max(ou, 1e-5))) : max(ru, c.hi)
                        c.ghostLo = detail ? min(c.lo, c.lo * min(20, rd / max(od, 1e-5))) : min(-rd, c.lo)
                    }
                }
            }
            if let r = d.removed {
                if let s = n.removed { if let q = s.get(a, b) { c.redHi = q.hi; c.redLo = q.lo } }
                else {
                    var up = Float(Peaks.sample(r.up, a * rate, max(b * rate, a * rate + 0.02))), down = Float(Peaks.sample(r.down, a * rate, max(b * rate, a * rate + 0.02)))
                    if up > 0 || down > 0, detail, !n.aligned { // forma fina: el original en la proporción de lo quitado
                        let gu = min(1, gain(r.up, src.up, i)), gd = min(1, gain(r.down, src.down, i))
                        up = max(0, base.hi) * gu; down = max(0, -base.lo) * gd
                    }
                    c.redHi = up; c.redLo = -down
                }
            }
            out[x] = c
        }
        if let s = line {
            for x in 0..<n.w where out[x].on {
                let a = v.lowerBound + Double(x) * per, b = a + per
                if a > s.end || b < s.start { continue }
                var lo = min(sample(s, a), sample(s, b)), hi = max(sample(s, a), sample(s, b))
                var k = max(0, Int(((a - s.start) * s.rate).rounded(.up))) // las muestras que caen dentro de la columna
                while k < s.hi.count, Double(k) < (b - s.start) * s.rate { lo = min(lo, s.hi[k]); hi = max(hi, s.hi[k]); k += 1 }
                if scaled {
                    let i = (a + per / 2) * rate, gu = gain(d.up, src.up, i), gd = gain(d.down, src.down, i)
                    lo *= lo < 0 ? gd : gu; hi *= hi > 0 ? gu : gd
                }
                out[x].lo = lo; out[x].hi = hi; out[x].rms = 0; out[x].ghostLo = 0; out[x].ghostHi = 0
            }
        } else {
            // Que no queden huecos entre columnas vecinas.
            for x in 1..<max(1, n.w) where out[x].on && out[x - 1].on {
                if out[x].hi < out[x - 1].lo { out[x].hi = out[x - 1].lo }
                if out[x].lo > out[x - 1].hi { out[x].lo = out[x - 1].hi }
            }
        }
        return (out, line)
    }

    // MARK: Píxeles

    /// Superficie BGRA con alfa premultiplicado.
    private struct Canvas {
        let px: UnsafeMutablePointer<UInt32>, stride: Int, w: Int, h: Int
        @inline(__always) static func pack(_ c: SIMD4<Float>) -> UInt32 { let v = SIMD4<UInt32>(c, rounding: .toNearestOrEven); return v.x | v.y << 8 | v.z << 16 | v.w << 24 }
        @inline(__always) static func unpack(_ p: UInt32) -> SIMD4<Float> { SIMD4<Float>(SIMD4<UInt32>(p & 255, p >> 8 & 255, p >> 16 & 255, p >> 24)) }
        /// `color` premultiplicado; bordes suaves según cuánto cubre cada píxel.
        func span(_ x: Int, _ top: Float, _ bottom: Float, _ color: SIMD4<Float>) {
            guard x >= 0, x < w, bottom > 0, top < Float(h), bottom > top else { return }
            let first = max(0, Int(top.rounded(.down))), last = min(h, Int(bottom.rounded(.up)))
            guard last > first else { return }
            let opaque = color.w >= 254.5, solid = Self.pack(color)
            var p = px + first * stride + x
            for y in first..<last {
                let cov = min(Float(y + 1), bottom) - max(Float(y), top)
                if cov >= 0.999 && opaque { p.pointee = solid }
                else if cov > 0 {
                    let s = color * min(1, cov)
                    p.pointee = Self.pack(s + Self.unpack(p.pointee) * (1 - s.w / 255))
                }
                p += stride
            }
        }
    }
    static func color(_ rgb: SIMD3<Float>, _ alpha: Float) -> SIMD4<Float> { SIMD4(rgb.z * alpha, rgb.y * alpha, rgb.x * alpha, 255 * alpha) }

    /// Una superficie transparente del tamaño pedido.
    private static func surface(_ w: Int, _ h: Int, _ draw: (Canvas) -> Void) -> IOSurface? {
        guard let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x42475241 as UInt32]) else { return nil } // BGRA
        if let c = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, c) }
        surface.lock(options: [], seed: nil); defer { surface.unlock(options: [], seed: nil) }
        let stride = surface.bytesPerRow / 4, px = surface.baseAddress.bindMemory(to: UInt32.self, capacity: stride * h)
        px.update(repeating: 0, count: stride * h)
        draw(Canvas(px: px, stride: stride, w: w, h: h))
        return surface
    }

    static func paint(_ n: WaveJob) -> IOSurface? { surface(n.w, n.h) { detail(n, $0) } }

    private static func detail(_ n: WaveJob, _ g: Canvas) {
        let w = n.w, h = n.h, scale = Float(n.scale), px = g.px, stride = g.stride
        let mid = Float(h) / 2, amp = mid * Float(fill(n.detailed) * n.tall), v = n.visible, span = v.upperBound - v.lowerBound, per = span / Double(w)
        func x(_ t: Double) -> Float { Float((t - v.lowerBound) / per) }
        func y(_ a: Float) -> Float { mid - max(-1.02 * mid, min(1.02 * mid, a * amp)) }
        // En claro la «tinta» es oscura y los acentos, más intensos.
        let light = n.light, white: SIMD3<Float> = light ? [20, 22, 26] : [255, 255, 255], gold: SIMD3<Float> = light ? [122, 90, 12] : [233, 191, 98]
        let red: SIMD3<Float> = light ? [214, 32, 32] : [255, 46, 46]
        func row(_ at: Float, _ thick: Float, _ c: SIMD4<Float>) {
            let first = max(0, Int(at.rounded())), last = min(h, first + max(1, Int(thick.rounded())))
            for r in first..<max(first, last) { (px + r * stride).update(repeating: Canvas.pack(c), count: w) }
        }

        // Rejilla: dB según el alto, tiempo según el zoom.
        let half = Double(amp) / n.scale
        for d in dbMarks(half: half, limit: Double(mid) / n.scale) { let a = Float(Preview.lin(d)) * amp; row(mid - a, 1, color(white, d == 0 ? 0.13 : 0.07)); row(mid + a, 1, color(white, d == 0 ? 0.13 : 0.07)) }
        let step = TimeMap.step(span: span, width: Double(w) / n.scale)
        var t = (v.lowerBound / step).rounded(.up) * step
        while t < v.upperBound { let at = x(t).rounded(); g.span(Int(at), 0, Float(h), color(white, 0.07)); t += step }

        // Ediciones y propuestas: un tinte detrás de la onda.
        func columnsOf(_ r: ClosedRange<Double>) -> Range<Int> {
            let a = max(0, Int(max(-1, x(r.lowerBound)))), b = min(w, Int(min(Float(w + 1), x(r.upperBound).rounded(.up))))
            return a..<max(a, b)
        }
        let cyan: SIMD3<Float> = light ? [0, 108, 135] : [111, 230, 255]
        for m in n.marks {
            let tint: SIMD4<Float>
            switch m.state {
            case .applied: tint = color(gold, (m.shape.depth <= -80 ? 0.09 : 0.045) * (n.dim ? 0.6 : 1))
            case .chosen: tint = color(gold, 0.22)
            case .off, .discarded: continue
            case .proposal: tint = color(cyan, 0.07)
            }
            for c in columnsOf(m.shape.span) { g.span(c, 0, Float(h), tint) }
        }

        let (cols, line) = columns(n)
        let peak = color(n.color, line != nil ? 1 : light ? 0.36 : 0.58), body = color(light ? n.color * 0.92 : n.color * 0.55 + white * 0.45, 1), ghost = color(white, light ? 0.22 : 0.3), thin = max(1, scale * 0.5)
        for (i, c) in cols.enumerated() where c.on {
            if c.ghostHi > c.ghostLo { g.span(i, y(c.ghostHi), y(c.ghostLo), ghost) }
            var top = y(c.hi), bottom = y(c.lo)
            if line != nil { top -= 0.7 * scale; bottom += 0.7 * scale }
            else if bottom - top < thin { let m = (top + bottom) / 2; top = m - thin / 2; bottom = m + thin / 2 }
            g.span(i, top, bottom, peak)
            if c.rms > 0 { g.span(i, y(min(c.rms, max(0, c.hi))), y(max(-c.rms, min(0, c.lo))), body) }
            // Lo quitado: su forma real, sin alto mínimo.
            if c.redHi > c.redLo { g.span(i, y(c.redHi), y(c.redLo), color(red, 0.95)) }
        }
        row(mid, 1, color(white, 0.16)) // línea de cero
        // Muy cerca: un punto por muestra.
        if let s = line, 1 / (s.rate * per) >= 4.5 * n.scale {
            let radius = 2.2 * scale
            var k = max(0, Int(((v.lowerBound - s.start) * s.rate).rounded(.up)))
            while k < s.hi.count, s.start + Double(k) / s.rate <= v.upperBound {
                let tk = s.start + Double(k) / s.rate, cx = x(tk)
                var value = s.hi[k]
                if n.processed && n.proc == nil { let i = tk * n.data.source.rate; value *= gain(value > 0 ? n.data.up : n.data.down, value > 0 ? n.data.source.up : n.data.source.down, i) }
                let cy = y(value)
                for dx in Int(cx - radius)...Int(cx + radius) {
                    let off = Float(dx) + 0.5 - cx, r = radius * radius - off * off
                    if r > 0 { g.span(dx, cy - r.squareRoot(), cy + r.squareRoot(), color(light ? n.color * 0.7 : n.color * 0.4 + white * 0.6, 1)) }
                }
                k += 1
            }
        }

        // Reducción del compresor: 0 dB arriba, 20 dB a la mitad.
        if n.reduction {
            let top = Float(lane) * scale + 1, rate = n.data.source.rate
            var last: Float?
            for i in 0..<w where cols[i].on {
                let a = (v.lowerBound + Double(i) * per) * rate
                let r = Float(Peaks.sample(n.data.reduction, a, a + max(per * rate, 0.02))), at = top + min(20, r) / 20 * mid
                g.span(i, min(at, last ?? at) - 0.5 * scale, max(at, last ?? at) + 0.5 * scale, color(gold, 0.9)); last = at
            }
        }
        // Umbral del silencio automático.
        if let th = n.threshold {
            let a = min(mid - scale, Float(Preview.lin(th)) * amp), dash = Int(5 * scale)
            for at in [mid - a, mid + a] { for i in 0..<w where i / dash % 2 == 0 { g.span(i, at - 0.5 * scale, at + 0.5 * scale, color(gold, 0.95)) } }
        }
        // Fundidos, como en un editor: la curva de ganancia del tramo, con sus tiradores. La propuesta va punteada.
        let dash = max(1, Int(4 * scale))
        for m in n.marks {
            let e = m.shape, r = e.span, cols = columnsOf(r), chosen = m.state == .chosen, dotted = m.state == .proposal || m.state == .discarded || m.state == .off
            if x(r.upperBound) < 0 || x(r.lowerBound) > Float(w) { continue }
            let alpha: Float = n.dim ? 0.4 : 1
            let line = m.state == .proposal ? color(cyan, 0.95) : m.state == .discarded ? color(cyan, 0.4) : m.state == .off ? color(white, 0.3 * alpha) : chosen ? color(gold, 1) : color(white, (light ? 0.5 : 0.85) * alpha)
            if m.state != .discarded {
                var last: Float?
                let thick = (chosen ? 1.1 : 0.6) * scale
                for c in cols {
                    let t = v.lowerBound + (Double(c) + 0.5) * per
                    let k = SilencePlan.gain(min(r.upperBound, max(r.lowerBound, t)), r, fadeIn: e.fadeIn / 1000, fadeOut: e.fadeOut / 1000, depth: e.depth)
                    let at = Float(h) - 2 * scale - Float(k) * (Float(h) - 4 * scale - Float(lane) * scale * 0.5)
                    if !dotted || c / dash % 2 == 0 { g.span(c, min(at, last ?? at) - thick, max(at, last ?? at) + thick, line) }
                    last = at
                }
            }
            let edge = m.state == .applied ? color(white, (light ? 0.3 : 0.55) * alpha) : line
            for at in [r.lowerBound, r.upperBound] {
                if dotted { var y: Float = 0; while y < Float(h) { g.span(Int(x(at)), y, y + Float(dash), edge); y += Float(2 * dash) } }
                else { g.span(Int(x(at)), 0, Float(h), edge) }
            }
            if n.handles, m.state == .applied || chosen, x(r.upperBound) - x(r.lowerBound) > 14 * scale {
                let len = r.upperBound - r.lowerBound, k = min(1, len / max(1e-9, (e.fadeIn + e.fadeOut) / 1000))
                for at in [r.lowerBound + e.fadeOut / 1000 * k, r.upperBound - e.fadeIn / 1000 * k] {
                    let cx = Int(x(at)), s = Int(3 * scale), top = Float(lane) * scale
                    for i in cx - s...cx + s { g.span(i, top, top + Float(2 * s), chosen ? color(gold, 1) : color(white, light ? 0.65 : 0.95)) }
                }
            }
        }
        // Carril de marcas: acá lo más chico también se ve.
        if !n.events.isEmpty {
            let tall = Float(lane) * scale
            for i in 0..<w { g.span(i, 0, tall, color([0, 0, 0], light ? 0.09 : 0.55)) }
            var drawn = -1
            for e in n.events {
                let a = Int(max(-1e6, min(1e6, x(e.lowerBound)))), b = max(a + Int(3 * scale), Int(max(-1e6, min(1e6, x(e.upperBound)))))
                if b < 0 || a >= w { continue }
                for i in max(0, a, drawn + 1)..<max(max(0, a, drawn + 1), min(w, b)) { g.span(i, scale, tall - scale, color(red, 1)) }
                drawn = max(drawn, b - 1)
            }
        }
    }

    // MARK: Clásica

    /// La onda sola y opaca; y, si hay selección, otra con los colores cambiados.
    static func paintClassic(_ n: WaveJob) -> (IOSurface?, inverted: IOSurface?) {
        guard let p = n.classic else { return (nil, nil) }
        let (cols, line) = columns(n)
        let normal = surface(n.w, n.h) { classic(n, cols, line, p, $0) }
        return (normal, n.invert ? surface(n.w, n.h) { classic(n, cols, line, p.inverted, $0) } : nil)
    }
    private static func classic(_ n: WaveJob, _ cols: [PixelColumn], _ line: Series?, _ p: ClassicPalette, _ g: Canvas) {
        let w = n.w, h = n.h, scale = Float(n.scale), mid = Float(h) / 2, amp = mid * Float(classicFill * n.tall)
        let v = n.visible, span = v.upperBound - v.lowerBound, per = span / Double(w)
        func x(_ t: Double) -> Float { Float((t - v.lowerBound) / per) }
        func y(_ a: Float) -> Float { mid - max(-1.02 * mid, min(1.02 * mid, a * amp)) }
        func row(_ at: Float, _ c: SIMD3<Float>) {
            let r = min(h - 1, max(0, Int(at.rounded())))
            (g.px + r * g.stride).update(repeating: Canvas.pack(color(c, 1)), count: w)
        }
        let back = Canvas.pack(color(p.back, 1))
        for r in 0..<h { (g.px + r * g.stride).update(repeating: back, count: w) }
        for m in marks(n.unit, half: Double(amp) / n.scale, limit: Double(mid) / n.scale) { let a = Float(m.amp) * amp; row(mid - a, p.grid); row(mid + a, p.grid) }
        let step = TimeMap.step(span: span, width: Double(w) / n.scale)
        var t = (v.lowerBound / step).rounded(.up) * step
        while t < v.upperBound { g.span(Int(x(t).rounded()), 0, Float(h), color(p.grid, 1)); t += step }
        row(mid, p.center)

        let solid = color(p.wave, 1), thin = max(1, scale * 0.5)
        for (i, c) in cols.enumerated() where c.on {
            var top = y(c.hi), bottom = y(c.lo)
            if line != nil { top -= 0.7 * scale; bottom += 0.7 * scale }
            else if bottom - top < thin { let m = (top + bottom) / 2; top = m - thin / 2; bottom = m + thin / 2 }
            g.span(i, top, bottom, solid)
        }
        if let s = line, 1 / (s.rate * per) >= 4.5 * n.scale { // un punto por muestra
            let radius = 2.4 * scale
            var k = max(0, Int(((v.lowerBound - s.start) * s.rate).rounded(.up)))
            while k < s.hi.count, s.start + Double(k) / s.rate <= v.upperBound {
                let tk = s.start + Double(k) / s.rate, cx = x(tk)
                var value = s.hi[k]
                if n.processed && n.proc == nil { let i = tk * n.data.source.rate; value *= gain(value > 0 ? n.data.up : n.data.down, value > 0 ? n.data.source.up : n.data.source.down, i) }
                let cy = y(value)
                for dx in Int(cx - radius)...Int(cx + radius) {
                    let off = Float(dx) + 0.5 - cx, r = radius * radius - off * off
                    if r > 0 { g.span(dx, cy - r.squareRoot(), cy + r.squareRoot(), solid) }
                }
                k += 1
            }
        }
        if let th = n.threshold {
            let a = min(mid - scale, Float(Preview.lin(th)) * amp), dash = Int(5 * scale)
            for at in [mid - a, mid + a] { for i in 0..<w where i / dash % 2 == 0 { g.span(i, at - 0.5 * scale, at + 0.5 * scale, color(p.proposal, 1)) } }
        }
        // Ediciones y propuestas: bordes y fundidos finos.
        let dash = max(1, Int(4 * scale))
        for m in n.marks where m.state != .discarded {
            let e = m.shape, r = e.span, chosen = m.state == .chosen, dotted = m.state == .proposal || m.state == .off
            if x(r.upperBound) < 0 || x(r.lowerBound) > Float(w) { continue }
            let ink = m.state == .proposal ? color(p.proposal, 1) : color(chosen ? p.cursor : p.mark, 1), half = (chosen ? 0.9 : 0.4) * scale
            let from = Int(max(0, x(r.lowerBound))), to = Int(min(Float(w), x(r.upperBound).rounded(.up)))
            var last: Float?
            for c in from..<max(from, to) {
                let at = v.lowerBound + (Double(c) + 0.5) * per
                let k = SilencePlan.gain(min(r.upperBound, max(r.lowerBound, at)), r, fadeIn: e.fadeIn / 1000, fadeOut: e.fadeOut / 1000, depth: e.depth)
                let level = Float(h) - 2 * scale - Float(k) * (Float(h) - 4 * scale - Float(lane) * scale * 0.5)
                if !dotted || c / dash % 2 == 0 { g.span(c, min(level, last ?? level) - half, max(level, last ?? level) + half, ink) }
                last = level
            }
            for at in [r.lowerBound, r.upperBound] {
                if dotted { var y: Float = 0; while y < Float(h) { g.span(Int(x(at)), y, y + Float(dash), ink); y += Float(2 * dash) } }
                else { g.span(Int(x(at)), 0, Float(h), ink) }
            }
            if n.handles, m.state == .applied || chosen, x(r.upperBound) - x(r.lowerBound) > 14 * scale {
                let len = r.upperBound - r.lowerBound, k = min(1, len / max(1e-9, (e.fadeIn + e.fadeOut) / 1000))
                for at in [r.lowerBound + e.fadeOut / 1000 * k, r.upperBound - e.fadeIn / 1000 * k] {
                    let cx = Int(x(at)), s = Int(3 * scale), top = Float(lane) * scale
                    for i in cx - s...cx + s { g.span(i, top, top + Float(2 * s), ink) }
                }
            }
        }
    }
}
