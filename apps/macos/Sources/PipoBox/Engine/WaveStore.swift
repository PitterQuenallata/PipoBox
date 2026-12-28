import Accelerate
import AVFoundation

/// Columnas de una onda: mínimo y máximo con signo y RMS, desde `start`, `rate` por segundo.
struct Series: Sendable {
    var start = 0.0, rate: Double, lo: [Float], hi: [Float], rms: [Float]
    var end: Double { start + Double(lo.count) / rate }
    /// Lo de las columnas que tocan [a, b). nil: fuera de la serie.
    func get(_ a: Double, _ b: Double) -> (lo: Float, hi: Float, rms: Float)? {
        let i = (a - start) * rate, j = (b - start) * rate
        guard j > 0, i < Double(lo.count) else { return nil }
        let from = max(0, min(lo.count - 1, Int(i))), to = max(from + 1, min(lo.count, Int(j.rounded(.up))))
        var l = lo[from], h = hi[from], s = rms[from] * rms[from]
        for k in from + 1..<to { l = min(l, lo[k]); h = max(h, hi[k]); s += rms[k] * rms[k] }
        return (l, h, (s / Float(to - from)).squareRoot())
    }
}

/// El original de un canal en varios niveles de detalle, hecho al abrirlo. Cada nivel junta 4 columnas del anterior.
final class Pyramid: Sendable {
    static let base = 128 // muestras por columna del nivel más fino
    let sampleRate: Double, frames: Int, levels: [Series]
    var duration: Double { Double(frames) / sampleRate }
    init(sampleRate: Double, frames: Int, lo: [Float], hi: [Float], rms: [Float]) {
        self.sampleRate = sampleRate; self.frames = frames
        var all = [Series(rate: sampleRate / Double(Self.base), lo: lo, hi: hi, rms: rms)]
        while all.last!.lo.count > 2000 { all.append(Self.shrink(all.last!)) }
        levels = all
    }
    static func shrink(_ s: Series) -> Series {
        let n = (s.lo.count + 3) / 4
        var out = Series(rate: s.rate / 4, lo: [Float](repeating: 0, count: n), hi: [Float](repeating: 0, count: n), rms: [Float](repeating: 0, count: n))
        for i in 0..<n {
            let v = s.get(Double(i * 4) / s.rate, Double(min(s.lo.count, i * 4 + 4)) / s.rate)!
            (out.lo[i], out.hi[i], out.rms[i]) = (v.lo, v.hi, v.rms)
        }
        return out
    }
    /// El nivel más grueso que todavía tiene una columna o más por píxel.
    func level(secondsPerPixel: Double) -> Series { levels.last { 1 / $0.rate <= secondsPerPixel * 1.001 } ?? levels[0] }
    var bytes: Int { levels.reduce(0) { $0 + $1.lo.count * 12 } }
}

/// Un tramo calculado a pedido. `series` nil: el motor no pudo (se usa el respaldo).
struct Tile: Sendable {
    var start: Double, end: Double, columns: Int, version: AnyHashableSendable, series: Series?
}
struct AnyHashableSendable: Hashable, Sendable { let a: Int, b: String; init(_ a: Int, _ b: String = "") { self.a = a; self.b = b } }

enum ViewPlan {
    static let margin = 0.5 // tramos de más a cada lado, en anchos de pantalla
    static let line = 8.0 // con menos muestras por píxel que esto se piden las muestras y se dibuja la línea
    /// Qué pedir para ver `visible` con `width` píxeles. nil: lo que hay sirve.
    static func need(visible: ClosedRange<Double>, width: Int, sampleRate: Double, duration: Double, version: AnyHashableSendable, have: Tile?) -> (start: Double, end: Double, columns: Int)? {
        let span = visible.upperBound - visible.lowerBound, a = max(0, visible.lowerBound), b = min(duration, visible.upperBound)
        guard span > 0, width > 1, b > a else { return nil }
        var per = span / Double(width) // segundos por columna
        if per * sampleRate < line { per = 1 / sampleRate }
        if let t = have, t.version == version, t.start <= a + per, t.end >= b - per {
            let had = (t.end - t.start) / Double(max(1, t.columns))
            if had <= per * 1.4, had >= per / 3 { return nil }
        }
        let first = (max(0, a - span * margin) / per).rounded(.down), last = (min(duration, b + span * margin) / per).rounded(.up)
        return (first * per, last * per, max(1, Int(last - first)))
    }
    /// Columnas (lo, hi, rms) de muestras sueltas. Con tantas columnas como muestras, cada una es una muestra.
    static func columns(_ x: [Float], start: Double, rate: Double, count: Int) -> Series {
        // Con casi tantas columnas como muestras, una por muestra (el redondeo del tramo puede sumar una o dos).
        let n = count >= x.count - 2 ? max(1, x.count) : max(1, count)
        var lo = [Float](repeating: 0, count: n), hi = lo, rms = lo
        guard !x.isEmpty else { return Series(start: start, rate: rate, lo: lo, hi: hi, rms: rms) }
        let per = Double(x.count) / Double(n)
        x.withUnsafeBufferPointer { b in
            for i in 0..<n {
                let from = Int(Double(i) * per), len = max(1, min(x.count, Int(Double(i + 1) * per)) - from), p = b.baseAddress! + from
                vDSP_minv(p, 1, &lo[i], vDSP_Length(len)); vDSP_maxv(p, 1, &hi[i], vDSP_Length(len))
                let wide = max(len, 64), s = max(0, min(x.count - wide, from + len / 2 - wide / 2)) // RMS sobre al menos 64 muestras
                vDSP_rmsqv(b.baseAddress! + s, 1, &rms[i], vDSP_Length(min(wide, x.count - s)))
            }
        }
        return Series(start: start, rate: rate * Double(n) / Double(x.count), lo: lo, hi: hi, rms: rms)
    }
}

enum AudioFileRange {
    /// Muestras de un tramo del archivo (el canal que más suena, en estéreo). Solo lectura.
    static func read(_ url: URL, start: Double, end: Double) -> (samples: [Float], rate: Double, start: Double)? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let rate = f.processingFormat.sampleRate, first = max(0, Int64((start * rate).rounded(.down))), last = min(f.length, Int64((end * rate).rounded(.up)))
        guard last > first, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 65536) else { return nil }
        f.framePosition = first
        var out: [Float] = []; out.reserveCapacity(Int(last - first))
        while f.framePosition < last {
            guard (try? f.read(into: b, frameCount: AVAudioFrameCount(min(65536, last - f.framePosition)))) != nil, b.frameLength > 0, let ch = b.floatChannelData else { break }
            let n = Int(b.frameLength), at = out.count
            out += UnsafeBufferPointer(start: ch[0], count: n)
            if b.format.channelCount > 1 { for i in 0..<n where abs(ch[1][i]) > abs(out[at + i]) { out[at + i] = ch[1][i] } }
        }
        return (out, rate, Double(first) / rate)
    }
}

/// Pide tramos en segundo plano: uno por clave a la vez, gana el último pedido, y guarda pocos.
@MainActor final class ViewStore {
    struct Key: Hashable, Sendable { let id: Int, what: UInt32 }
    struct Request: Sendable { var start: Double, end: Double, columns: Int, version: AnyHashableSendable, make: @Sendable (Double, Double, Int) -> Series? }
    static let capacity = 96
    private(set) var tiles: [Key: Tile] = [:]
    private var order: [Key] = [], running: Set<Key> = [], next: [Key: Request] = [:]
    private var waiting: [Key: [ObjectIdentifier: () -> Void]] = [:]
    var idle: Bool { running.isEmpty && next.isEmpty }
    private(set) var built = 0

    /// Lo que haya, ya mismo. `arrived` se llama cuando llegue lo pedido.
    func tile(_ k: Key, _ r: Request?, for who: AnyObject, arrived: @escaping () -> Void) -> Tile? {
        if let r {
            waiting[k, default: [:]][ObjectIdentifier(who)] = arrived
            next[k] = r; start(k)
        }
        if let i = order.firstIndex(of: k), i != order.count - 1 { order.remove(at: i); order.append(k) }
        return tiles[k]
    }
    private func start(_ k: Key) {
        guard !running.contains(k), running.count < max(2, ProcessInfo.processInfo.activeProcessorCount - 2), let r = next.removeValue(forKey: k) else { return }
        running.insert(k)
        DispatchQueue.global(qos: .userInitiated).async {
            let s = r.make(r.start, r.end, r.columns)
            DispatchQueue.main.async { [weak self] in self?.done(k, Tile(start: r.start, end: r.end, columns: r.columns, version: r.version, series: s)) }
        }
    }
    private func done(_ k: Key, _ t: Tile) {
        running.remove(k); built += 1
        if tiles[k] == nil { order.append(k) }
        tiles[k] = t
        if let r = next[k], r.start == t.start, r.end == t.end, r.version == t.version { next[k] = nil } // se volvió a pedir lo que llegaba
        while order.count > Self.capacity { tiles[order.removeFirst()] = nil }
        waiting.removeValue(forKey: k)?.values.forEach { $0() }
        for other in Array(next.keys) { start(other) }
    }
    func clear() { tiles = [:]; order = []; next = [:]; waiting = [:] }
}
