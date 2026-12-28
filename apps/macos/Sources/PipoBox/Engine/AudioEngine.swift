import CPipoBox
import Foundation

struct EngineError: Error { let text: String }

/// Avance y cancelación de un trabajo largo del motor. El motor avisa desde su hilo.
final class Work: @unchecked Sendable {
    private let lock = NSLock()
    private var at = 0.0, off = false
    var done: Double { lock.withLock { at } }
    var cancelled: Bool { lock.withLock { off } }
    func cancel() { lock.withLock { off = true } }
    fileprivate func report(_ d: Double) -> Int32 { lock.withLock { at = d; return off ? 0 : 1 } }
    static let callback: pb_progress = { d, context in Unmanaged<Work>.fromOpaque(context!).takeUnretainedValue().report(d) }
}

/// Envoltura fina de la API C del motor. Las funciones del motor valen desde cualquier hilo, menos abrir y destruir.
final class AudioEngine: @unchecked Sendable {
    private let raw: OpaquePointer
    var handle: OpaquePointer { raw }

    init?() { guard let e = pb_create() else { return nil }; raw = e }
    @MainActor func openDevice() throws { if pb_open_device(raw) == 0 { throw Self.lastError() } }
    /// Nadie más puede estar usando el motor.
    @MainActor func destroy() { pb_destroy(raw) }
    /// El error es por hilo: leerlo en el mismo que falló.
    static func lastError() -> EngineError { EngineError(text: String(cString: pb_last_error())) }

    /// Tarda: llamar fuera del hilo principal. Entra mudo hasta que el modelo lo tenga.
    func add(_ url: URL) throws -> Int32 {
        let id = url.withUnsafeFileSystemRepresentation { pb_track_add(raw, $0) }
        guard id >= 0 else { throw Self.lastError() }
        setAudible(id, false)
        return id
    }
    func remove(_ id: Int32) { _ = pb_track_remove(raw, id) }
    func info(_ id: Int32) -> pb_track_info? { var i = pb_track_info(); return pb_track_get_info(raw, id, &i) == 0 ? nil : i }
    func setChain(_ id: Int32, _ c: Chain) { var p = Self.convert(c); _ = pb_track_set_chain(raw, id, &p) }
    func setRanges(_ id: Int32, cuts: [ClosedRange<Double>], soft: [ClosedRange<Double>]) {
        let c = cuts.map { pb_range(start: $0.lowerBound, end: $0.upperBound) }, s = soft.map { pb_range(start: $0.lowerBound, end: $0.upperBound) }
        _ = pb_track_set_ranges(raw, id, c, Int32(c.count), s, Int32(s.count))
    }
    /// Las ediciones ya filtradas: solo las que suenan.
    func setEdits(_ id: Int32, _ edits: [Edit]) {
        let v = (edits.map(\.shape) + EditPlan.bridges(edits)).map { pb_edit(start: $0.start, end: $0.end, fade_out_ms: $0.fadeOut, fade_in_ms: $0.fadeIn, depth_db: $0.depth) }
        _ = pb_track_set_edits(raw, id, v, Int32(v.count))
    }
    /// Pausas bajo el umbral, sin márgenes, sobre el audio que suena. Rápida.
    func silences(_ id: Int32, below: Double, longer: Double) -> [ClosedRange<Double>] {
        var out = [pb_range](repeating: pb_range(), count: 16384)
        let n = pb_track_find_silences(raw, id, below, longer, &out, Int32(out.count))
        return out.prefix(max(0, Int(n))).map { $0.start...max($0.start, $0.end) }
    }
    /// Solo para comparar con lo que hacían las versiones anteriores.
    func setRaw(_ id: Int32, _ p: inout pb_chain) { _ = pb_track_set_chain(raw, id, &p) }
    func setAudible(_ id: Int32, _ on: Bool) { _ = pb_track_set_audible(raw, id, on ? 1 : 0) }

    /// Tarda. Sin arreglos (nil) vuelve al original.
    func repair(_ id: Int32, _ r: Repair?, _ work: Work) throws -> pb_repair_result {
        var p = pb_repair(), out = pb_repair_result()
        pb_repair_none(&p)
        if let r {
            p.declick = r.declick
            if let b = r.bleed { p.bleed_id = b; p.bleed_amount = r.bleedAmount }
            if let g = r.guide { p.guide_id = g; p.align_amount = r.amount }
        }
        let ok = withExtendedLifetime(work) { pb_track_repair(raw, id, &p, &out, Work.callback, Unmanaged.passUnretained(work).toOpaque()) }
        if ok == 0 { throw Self.lastError() }
        return out
    }
    /// Tarda. Devuelve el pico: más de 1 en 16 o 24 bits es que saturó.
    func export(_ id: Int32, to url: URL, bits: Int, _ work: Work) throws -> Float {
        var peak: Float = 0
        let ok = withExtendedLifetime(work) { url.withUnsafeFileSystemRepresentation { pb_track_export(raw, id, $0, Int32(bits), &peak, Work.callback, Unmanaged.passUnretained(work).toOpaque()) } }
        if ok == 0 { throw Self.lastError() }
        return peak
    }
    /// Tarda.
    func breaths(_ id: Int32) throws -> [Breath] {
        var out = [pb_breath](repeating: pb_breath(), count: 4096)
        let n = pb_track_find_breaths(raw, id, &out, Int32(out.count))
        guard n >= 0 else { throw Self.lastError() }
        return out.prefix(Int(n)).enumerated().map { Breath(id: $0.offset, span: $0.element.start...max($0.element.start, $0.element.end), clarity: $0.element.clarity, level: $0.element.level_db) }
    }

    func play() { pb_play(raw) }
    func pause() { pb_pause(raw) }
    var isPlaying: Bool { pb_is_playing(raw) != 0 }
    func seek(_ s: Double) { pb_seek(raw, s) }
    var position: Double { pb_position(raw) }
    func isBusy(_ id: Int32) -> Bool { pb_track_is_busy(raw, id) != 0 }
    /// Lo más alto de la mezcla desde la última lectura, antes del tope de la escucha.
    func masterPeak() -> Float { pb_read_master_peak(raw) }
    /// Onda procesada con las mismas columnas que `source`. Tarda: fuera del hilo principal. nil: el canal cambió.
    func render(_ id: Int32, _ source: Peaks, _ c: Chain, aligned: Bool = false) -> Rendered? {
        let n = source.up.count
        var up = [Float](repeating: 0, count: n), down = up, reduction = up
        guard pb_track_render_peaks(raw, id, source.rate, &up, &down, &reduction, Int32(n)) >= 0 else { return nil }
        let out = Rendered(source)
        out.up = up; out.down = down; out.reduction = reduction
        // Referencia: el original con las ganancias y sin compresión; lo que asoma es lo que se recorta.
        // El FET no suma las suyas: empuja más de 20 dB que la reducción devuelve, y la referencia taparía todo.
        let active = c.on.contains(.dynamics) && c.compressorActive
        let dynamics = c.model == .curve ? c.curve.inGain + c.curve.outGain : c.model == .optical ? c.optical.gain : c.model == .color ? c.color.gain : 0
        var pre = Float(Preview.lin((c.on.contains(.amplify) ? c.gain : 0) + (active ? dynamics : 0)))
        if c.on.contains(.levels) { // la ganancia de niveles la calcula el motor: se deduce de la onda
            var got: Float = 0, want: Float = 0
            for i in 0..<n where up[i] > 0.001 { got += up[i]; want += source.up[i] * pre * Float(Preview.lin(-Double(reduction[i]))) }
            if want > 0 { pre *= got / want }
        }
        let fet = c.model == .fet && active
        if aligned && fet { out.refUp = up; out.refDown = down }
        else if aligned { // los picos del original ya no coinciden en el tiempo: la referencia es lo que sale, sin la compresión
            out.refUp = zip(up, reduction).map { $0 * Float(Preview.lin(Double($1))) }
            out.refDown = zip(down, reduction).map { $0 * Float(Preview.lin(Double($1))) }
        } else { out.refUp = source.up.map { $0 * pre }; out.refDown = source.down.map { $0 * pre } }
        out.deepest = -(reduction.max() ?? 0)
        out.peak = max(up.max() ?? 0, down.max() ?? 0); out.sourcePeak = max(source.up.max() ?? 0, source.down.max() ?? 0)
        return out
    }
    private static let removedFlags: [Tool: UInt32] = [.ess: UInt32(PB_ESS), .pops: UInt32(PB_POPS), .declick: UInt32(PB_DECLICK), .bleed: UInt32(PB_BLEED)]
    /// Escucha solo lo que quita esa herramienta; nil vuelve a lo normal.
    func setRemoved(_ t: Tool?) { _ = pb_set_listen_removed(raw, t.flatMap { Self.removedFlags[$0] } ?? 0) }
    /// Compensación de volumen de un canal, solo en la escucha.
    func setTrim(_ id: Int32, _ db: Double) { _ = pb_track_set_listen_trim(raw, id, db) }
    /// Tarda. nil: el canal cambió.
    func removed(_ id: Int32, _ tool: Tool, _ source: Peaks, _ c: Chain) -> Rendered.Removed? {
        guard let flag = Self.removedFlags[tool] else { return nil }
        let n = source.up.count
        var out = Rendered.Removed(tool: tool, chain: c, up: [Float](repeating: 0, count: n), down: [Float](repeating: 0, count: n), db: [])
        guard pb_track_render_removed(raw, id, flag, source.rate, &out.up, &out.down, Int32(n)) >= 0 else { return nil }
        if tool == .ess || tool == .pops {
            // El bit alto pide al motor, en vez de los picos, cuántos dB baja cada columna.
            var db = [Float](repeating: 0, count: n), none = db
            guard pb_track_render_removed(raw, id, flag | 0x8000_0000, source.rate, &db, &none, Int32(n)) >= 0 else { return nil }
            out.db = db
        }
        return out
    }
    static func flag(_ t: Tool) -> UInt32? { removedFlags[t] }
    /// Detalle de un tramo. nil: el motor no lo tiene (se dibuja con el respaldo). Fuera del hilo principal.
    func view(_ id: Int32, what: UInt32, start: Double, end: Double, columns: Int) -> Series? {
        var lo = [Float](repeating: 0, count: columns), hi = lo, rms = lo
        let n = Int(pb_track_render_view(raw, id, what, start, end, &lo, &hi, &rms, Int32(columns)))
        guard n > 0 else { return nil }
        if n < columns { lo.removeLast(columns - n); hi.removeLast(columns - n); rms.removeLast(columns - n) }
        return Series(start: start, rate: Double(columns) / (end - start), lo: lo, hi: hi, rms: rms)
    }
    /// nil: el motor no lo tiene. Fuera del hilo principal.
    func spectrum(_ id: Int32, what: UInt32, start: Double, end: Double, columns: Int) -> Spectrum? {
        var db = [Float](repeating: -110, count: columns * Spectrum.rows)
        let n = Int(pb_track_render_spectrum(raw, id, what, start, end, &db, Int32(columns), Int32(Spectrum.rows)))
        return n == columns ? Spectrum(start: start, end: end, columns: columns, db: db) : nil
    }
    /// Curva de entrada a salida de Dynamics, la misma que aplica el motor.
    static func dynamicsCurve(_ c: Chain, _ x: [Double]) -> [Double] {
        var p = convert(c); p.on |= UInt32(PB_DYNAMICS)
        var y = x
        _ = pb_dynamics_curve(&p, x, &y, Int32(x.count))
        return y
    }
    var dropouts: Int { Int(pb_device_dropouts(raw, nil)) }
    func setProcessed(_ on: Bool) { pb_set_listen_processed(raw, on ? 1 : 0) }
    func setMonitorGain(_ db: Double) { pb_set_monitor_gain(raw, db) }

    /// Todo lo que el motor recibe de una cadena, para saber si dos suenan igual.
    static func signature(_ c: Chain) -> String { var p = convert(c); return withUnsafeBytes(of: &p) { Data($0).base64EncodedString() } }
    static func convert(_ c: Chain) -> pb_chain {
        var p = pb_chain()
        pb_chain_defaults(&p)
        let flags: [Tool: Int] = [.silence: Int(PB_SILENCE), .amplify: Int(PB_AMPLIFY), .dynamics: Int(PB_DYNAMICS), .equalizer: Int(PB_EQUALIZER),
                                  .levels: Int(PB_LEVELS), .ess: Int(PB_ESS), .pops: Int(PB_POPS)] // clics, filtración y alinear van aparte: pb_track_repair
        p.on = c.on.reduce(0) { $0 | UInt32(flags[$1] ?? 0) }
        if !c.compressorActive { p.on &= ~UInt32(PB_DYNAMICS) } // sin ajustes o sin compresor: ni se procesa
        p.auto_silence = c.autoSilence ? 1 : 0
        p.silence_below_db = c.silence.below; p.silence_longer_ms = c.silence.longerThan
        p.silence_fade_in_ms = c.silence.fadeIn; p.silence_fade_out_ms = c.silence.fadeOut
        p.silence_pad_before_ms = c.silence.before; p.silence_pad_after_ms = c.silence.after; p.silence_depth_db = c.silence.depth
        p.level_ride = c.voices.ride
        p.gain_db = c.gain
        p.model = Int32(c.model == .curve || c.model == .off ? PB_MODEL_CURVE : c.model == .optical ? PB_MODEL_OPTICAL : c.model == .fet ? PB_MODEL_FET : PB_MODEL_COLOR)
        let d = c.curve, max = Int(PB_MAX_POINTS)
        let points = d.points.count > max ? Array(d.points.prefix(max - 1)) + [d.points[d.points.count - 1]] : d.points // conserva el último
        p.point_count = Int32(points.count)
        withUnsafeMutableBytes(of: &p.point_x) { b in for (i, q) in points.enumerated() { b.storeBytes(of: q.x, toByteOffset: i * 8, as: Double.self) } }
        withUnsafeMutableBytes(of: &p.point_y) { b in for (i, q) in points.enumerated() { b.storeBytes(of: q.y, toByteOffset: i * 8, as: Double.self) } }
        p.splines = d.splines ? 1 : 0; p.joint = d.joint ? 1 : 0; p.rms = d.rms ? 1 : 0
        p.attack_ms = d.attack; p.release_ms = d.release; p.det_attack_ms = d.detAttack; p.det_release_ms = d.detRelease; p.lookahead_ms = d.lookahead
        p.in_gain_db = d.inGain; p.out_gain_db = d.outGain; p.low_hz = d.low; p.high_hz = d.high
        p.optical_type = Int32(c.optical.type == "3A" ? PB_OPTICAL_3A : PB_OPTICAL_2A)
        p.optical_reduction = c.optical.reduction; p.optical_gain_db = c.optical.gain; p.optical_limit = c.optical.limit ? 1 : 0
        let f = c.fet
        p.fet_ratio = Int32(FET.ratios.firstIndex(of: f.ratio) ?? 0) // en el orden de PB_FET_4 … PB_FET_SMASH
        p.fet_input_db = f.input; p.fet_output_db = f.output; p.fet_attack = f.attack; p.fet_release = f.release; p.fet_mix = f.mix
        let k = c.color
        p.color_character = Int32(k.character == "Cinta" ? PB_TAPE : k.character == "Transformador" ? PB_TRANSFORMER : PB_TUBE)
        p.color_threshold_db = k.threshold; p.color_ratio = k.ratio; p.color_attack_ms = k.attack; p.color_release_ms = k.release
        p.color_saturation = k.saturation; p.color_mix = k.mix; p.color_gain_db = k.gain
        withUnsafeMutableBytes(of: &p.eq_db) { b in for (i, v) in c.eq.bands.prefix(Int(PB_BANDS)).enumerated() { b.storeBytes(of: v, toByteOffset: i * 8, as: Double.self) } }
        p.eq_master = c.eq.master
        p.level_db = c.voices.level; p.ess = c.voices.ess; p.ess_from_hz = c.voices.essFrom; p.pops = c.voices.pops
        return p
    }
}
