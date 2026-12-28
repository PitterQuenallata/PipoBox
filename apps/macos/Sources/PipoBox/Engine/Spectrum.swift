import Accelerate
import CoreGraphics

/// Espectrograma: filas de 40 Hz a 20 kHz en escala logarítmica (la primera, la más grave), de −110 a 0 dB.
struct Spectrum: Sendable {
    static let rows = 256, low = 40.0, high = 20000.0
    var start: Double, end: Double, columns: Int, db: [Float] // fila * columns + columna
    static func hz(_ row: Double) -> Double { low * pow(high / low, row / Double(rows - 1)) }
    static func row(_ hz: Double) -> Double { log(hz / low) / log(high / low) * Double(rows - 1) }

    /// Respaldo si el motor no lo da: FFT del archivo original.
    static func compute(_ x: [Float], rate: Double, start: Double, end: Double, first: Double, columns: Int) -> Spectrum {
        let n = 2048, half = n / 2
        var out = [Float](repeating: -110, count: rows * columns)
        guard let fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self) else { return Spectrum(start: start, end: end, columns: columns, db: out) }
        var window = [Float](repeating: 0, count: n); vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
        let bins: [(Int, Int, Float)] = (0..<rows).map { r in
            let a = hz(Double(r) - 0.5) * Double(n) / rate, b = hz(Double(r) + 0.5) * Double(n) / rate, c = hz(Double(r)) * Double(n) / rate
            return b - a < 1 ? (min(half - 2, Int(c)), -1, Float(c - c.rounded(.down))) : (min(half - 1, Int(a)), min(half, Int(b.rounded(.up))), 0)
        }
        let per = (end - start) / Double(columns), hops = max(1, min(6, Int(per * rate / Double(n / 2))))
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o
            let parts = 8
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var frame = [Float](repeating: 0, count: n), re = [Float](repeating: 0, count: half), im = re, power = re, best = re
                for col in stride(from: part, to: columns, by: parts) {
                    best = [Float](repeating: 0, count: half)
                    for h in 0..<hops {
                        let at = Int((start + (Double(col) + (Double(h) + 0.5) / Double(hops)) * per - first) * rate) - half
                        for i in 0..<n { let k = at + i; frame[i] = k >= 0 && k < x.count ? x[k] * window[i] : 0 }
                        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
                            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
                            frame.withUnsafeBufferPointer { $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) } }
                            fft.forward(input: split, output: &split)
                            vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                        } }
                        vDSP_vmax(power, 1, best, 1, &best, 1, vDSP_Length(half))
                    }
                    // Un seno a fondo con ventana de Hann y esta FFT da n/2 de módulo.
                    let ref = Float(n / 2) * Float(n / 2)
                    for (r, b) in bins.enumerated() {
                        let p = b.1 < 0 ? best[b.0] * (1 - b.2) + best[b.0 + 1] * b.2 : best[b.0..<b.1].max() ?? 0
                        o[r * columns + col] = max(-110, min(0, 10 * log10(p / ref + 1e-12)))
                    }
                }
            }
        }
        return Spectrum(start: start, end: end, columns: columns, db: out)
    }

    /// Paleta perceptual, de negro a amarillo claro (la de "inferno").
    static let palette: [(Float, Float, Float)] = {
        let stops: [(Float, Float, Float)] = [(0, 0, 4), (31, 12, 72), (85, 15, 109), (136, 34, 106), (186, 54, 85), (227, 89, 51), (249, 140, 10), (249, 201, 50), (252, 255, 164)]
        return (0..<256).map { i in
            let p = Float(i) / 255 * Float(stops.count - 1), k = min(stops.count - 2, Int(p)), f = p - Float(k), a = stops[k], b = stops[k + 1]
            return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, a.2 + (b.2 - a.2) * f)
        }
    }()
    static let floor: Float = -100, ceiling: Float = -12
    static func index(_ db: Float) -> Int { Int(max(0, min(1, (db - floor) / (ceiling - floor))) * 255) }
    /// Imagen con los agudos arriba. `removed`: cuánto de cada celda va en rojo, 0 a 1.
    func image(removed: [Float]? = nil) -> CGImage? {
        let w = columns, h = Self.rows
        var px = [UInt32](repeating: 0, count: w * h)
        for y in 0..<h {
            let r = h - 1 - y
            for x in 0..<w {
                var (R, G, B) = Self.palette[Self.index(db[r * w + x])]
                if let m = removed?[r * w + x], m > 0 { R += (255 - R) * m; G += (30 - G) * m; B += (30 - B) * m }
                px[y * w + x] = UInt32(B) | UInt32(G) << 8 | UInt32(R) << 16 | 255 << 24
            }
        }
        guard let data = CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData), let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
