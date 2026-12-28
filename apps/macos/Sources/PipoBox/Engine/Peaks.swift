import Accelerate
import AVFoundation

/// Picos de la onda por columna de tiempo (valores positivos hacia arriba y hacia abajo).
struct Peaks {
    var up: [Float], down: [Float], rate: Double // columnas por segundo
    var fine: Pyramid? // solo audios leídos de archivo
    var duration: Double { Double(up.count) / rate }

    /// Máximo de las columnas que caen en un píxel; interpola cuando hay menos columnas que píxeles.
    static func sample(_ v: [Float], _ a: Double, _ b: Double) -> Double {
        guard a >= 0, a < Double(v.count) else { return 0 }
        if b - a <= 1 {
            let i = Int(a), f = a - Double(i)
            return Double(v[i]) * (1 - f) + Double(v[min(i + 1, v.count - 1)]) * f
        }
        var m: Float = 0
        for i in Int(a)..<min(v.count, max(Int(a) + 1, Int(b.rounded(.up)))) { m = max(m, v[i]) }
        return Double(m)
    }

    static func demo(_ i: Int) -> Peaks {
        let d = Array(DemoData.waves[i].utf8).map { Float($0 - 48) }
        func at(_ k: Int) -> Float { (d[k] * 10 + d[k + 1]) / 99 * 1.2 }
        return Peaks(up: (0..<400).map { at($0 * 4) }, down: (0..<400).map { at($0 * 4 + 2) }, rate: 400 / 14)
    }

    /// Lee un audio por bloques, sin cargarlo entero en memoria. De la misma pasada salen las columnas y los niveles de detalle.
    static func read(_ url: URL) throws -> Peaks {
        let f = try AVAudioFile(forReading: url), rate = 100.0, sr = f.processingFormat.sampleRate
        let size = Int((sr / rate).rounded()), fine = Pyramid.base
        guard size > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(size * 512)) else { throw CocoaError(.fileReadCorruptFile) }
        var p = Peaks(up: [], down: [], rate: sr / Double(size))
        var los: [Float] = [], his: [Float] = [], rmss: [Float] = [], frames = 0
        // La lectura puede cortar una columna a la mitad (redondea a 1024 muestras): se sigue en el bloque siguiente.
        var hi: Float = 0, lo: Float = 0, filled = 0, fhi: Float = 0, flo: Float = 0, sum: Float = 0, ffilled = 0
        while f.framePosition < f.length {
            try f.read(into: b)
            let n = Int(b.frameLength); guard n > 0, let ch = b.floatChannelData else { break }
            let channels = Int(b.format.channelCount)
            frames += n
            var s = 0
            while s < n {
                let k = min(size - filled, fine - ffilled, n - s)
                var top: Float = -.greatestFiniteMagnitude, bottom: Float = .greatestFiniteMagnitude, squares: Float = 0
                for c in 0..<channels {
                    var a: Float = 0, z: Float = 0, q: Float = 0
                    vDSP_maxv(ch[c] + s, 1, &a, vDSP_Length(k)); vDSP_minv(ch[c] + s, 1, &z, vDSP_Length(k)); vDSP_svesq(ch[c] + s, 1, &q, vDSP_Length(k))
                    top = max(top, a); bottom = min(bottom, z); squares += q
                }
                hi = max(hi, top); lo = min(lo, bottom)
                if ffilled == 0 { fhi = top; flo = bottom } else { fhi = max(fhi, top); flo = min(flo, bottom) }
                sum += squares / Float(channels)
                s += k; filled += k; ffilled += k
                if filled == size { p.up.append(hi); p.down.append(-lo); hi = 0; lo = 0; filled = 0 }
                if ffilled == fine { his.append(fhi); los.append(flo); rmss.append((sum / Float(fine)).squareRoot()); sum = 0; ffilled = 0 }
            }
        }
        if filled > 0 { p.up.append(hi); p.down.append(-lo) }
        if ffilled > 0 { his.append(fhi); los.append(flo); rmss.append((sum / Float(ffilled)).squareRoot()) }
        guard !p.up.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        p.fine = Pyramid(sampleRate: sr, frames: frames, lo: los, hi: his, rms: rmss)
        return p
    }
}
