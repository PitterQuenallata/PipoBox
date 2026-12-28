import AppKit
import AVFoundation
import CPipoBox

/// Pruebas de la onda, la navegación, el silencio con fundidos y la entrega al DAW.
extension SelfTest {
    static func navigation(_ check: (String, Bool) -> Void) async {
        PipoFolders.root = FileManager.default.temporaryDirectory.appending(path: "pipobox-nav-\(getpid())", directoryHint: .isDirectory)
        let root = PipoFolders.root
        defer { try? FileManager.default.removeItem(at: root) }
        levels(check)
        zoom(check)
        silence(check)
        await desk(check)
        await delivery(root, check)
    }

    private static func levels(_ check: (String, Bool) -> Void) {
        let n = 100_000
        var lo = [Float](repeating: -0.1, count: n), hi = [Float](repeating: 0.1, count: n)
        hi[54_321] = 0.9; lo[54_322] = -0.7
        let p = Pyramid(sampleRate: 48000, frames: n * Pyramid.base, lo: lo, hi: hi, rms: [Float](repeating: 0.05, count: n))
        check("niveles: cada uno junta 4 y conserva picos y RMS", p.levels.count > 2 && p.levels.allSatisfy { $0.hi.max() == 0.9 && $0.lo.min() == -0.7 && abs($0.rms[0] - 0.05) < 1e-6 })
        let coarse = p.level(secondsPerPixel: p.duration / 2000), fine = p.level(secondsPerPixel: 0.001)
        check("niveles: alejado usa el grueso; cerca, el fino", coarse.rate < p.levels[0].rate && 1 / coarse.rate <= p.duration / 2000 && fine.rate == p.levels[0].rate)

        let v: AnyHashableSendable = .init(1, "a"), first = ViewPlan.need(visible: 10...11, width: 2000, sampleRate: 48000, duration: 60, version: v, have: nil)!
        check("tramo: lo visible más media pantalla a cada lado, una columna por píxel", abs(first.start - 9.5) < 0.001 && abs(first.end - 11.5) < 0.001 && abs(first.columns - 4000) <= 2)
        let have = Tile(start: first.start, end: first.end, columns: first.columns, version: v, series: nil)
        check("tramo: dentro del margen no pide de nuevo", ViewPlan.need(visible: 10.3...11.3, width: 2000, sampleRate: 48000, duration: 60, version: v, have: have) == nil)
        check("tramo: pide al salir, al acercar o si cambió el audio", ViewPlan.need(visible: 11...12, width: 2000, sampleRate: 48000, duration: 60, version: v, have: have) != nil
              && ViewPlan.need(visible: 10...10.2, width: 2000, sampleRate: 48000, duration: 60, version: v, have: have) != nil
              && ViewPlan.need(visible: 10...11, width: 2000, sampleRate: 48000, duration: 60, version: .init(2, "a"), have: have) != nil)
        let close = ViewPlan.need(visible: 10...10.005, width: 2000, sampleRate: 48000, duration: 60, version: v, have: nil)!
        check("tramo: a nivel de muestra, una columna por muestra", abs(close.columns - 480) <= 2 && close.columns <= 482)
        let x: [Float] = (0..<64).map { Float($0 % 2 == 0 ? 0.5 : -0.25) }
        let raw = ViewPlan.columns(x, start: 1, rate: 48000, count: 64), four = ViewPlan.columns(x, start: 1, rate: 48000, count: 4)
        check("columnas: con signo y no simétricas; una por muestra repite la muestra", raw.hi == x && raw.lo == x && four.hi == [Float](repeating: 0.5, count: 4) && four.lo == [Float](repeating: -0.25, count: 4) && abs(four.rms[1] - (0.15625 as Float).squareRoot()) < 1e-4)

        // Un motor falso que no puede: se dibuja con el original; y lo quitado, sin alto mínimo.
        let source = Peaks(up: [Float](repeating: 0.5, count: 100), down: [Float](repeating: 0.25, count: 100), rate: 100), data = Rendered(source)
        data.up = data.up.map { $0 / 2 }; data.down = data.down.map { $0 / 2 }; data.refUp = data.up; data.refDown = data.down
        data.removed = .init(tool: .ess, chain: Chain(), up: [Float](repeating: 0.002, count: 100), down: [Float](repeating: 0.002, count: 100), db: [])
        let job = WaveJob(data: data, visible: 0...1, w: 100, h: 100, scale: 1), cols = WavePaint.columns(job).cols
        check("sin motor de detalle: la onda procesada sale de la del canal", abs(cols[50].hi - 0.25) < 1e-4 && abs(cols[50].lo + 0.125) < 1e-4)
        check("lo quitado se dibuja en su tamaño real", abs(cols[50].redHi - 0.002) < 1e-6 && abs(cols[50].redLo + 0.002) < 1e-6)
        var fake = job; fake.proc = Series(start: 0, rate: 100, lo: [Float](repeating: -0.4, count: 100), hi: [Float](repeating: 0.1, count: 100), rms: [Float](repeating: 0.05, count: 100))
        let got = WavePaint.columns(fake).cols[50]
        check("con el tramo del motor, manda el motor", got.hi == 0.1 && got.lo == -0.4 && got.rms == 0.05)
        var painted = false
        if let s = WavePaint.paint(job) { painted = s.width == 100 }
        check("pinta una superficie del tamaño pedido", painted)
    }

    private static func zoom(_ check: (String, Bool) -> Void) {
        var z = 1.0, off = 0.0
        let d = 240.0, at = 100.0
        var still = true
        for k in [2.0, 4, 8, 1.5, 0.5, 3, 16] {
            let before = (at - off) / (d / z)
            (z, off) = TimeMap.zoom(z, offset: off, duration: d, by: k, at: at)
            if off > 0, off < d - d / z { still = still && abs((at - off) / (d / z) - before) < 1e-9 }
        }
        check("el instante bajo el puntero no se mueve al hacer zoom", still && z > 1000)
        check("píxel y tiempo, ida y vuelta", abs(TimeMap.time(x: TimeMap.x(12.3456, width: 900, offset: 12, span: 0.8), width: 900, offset: 12, span: 0.8) - 12.3456) < 1e-9)
        (z, off) = TimeMap.zoom(z, offset: off, duration: d, by: 1e9, at: at)
        check("se acerca hasta 2 ms y no más", abs(d / z - 0.002) < 1e-9)
        (z, off) = TimeMap.zoom(z, offset: off, duration: d, by: 1e-12, at: at)
        check("alejar tiene tope y no sale del audio", z == TimeMap.minZoom && off == 0)
        let fit = TimeMap.fit(10...12, duration: d)
        check("ajustar a un tramo", abs(fit.offset - 10) < 1e-9 && abs(d / fit.zoom - 2) < 1e-9)
        check("la regla llega a milisegundos", TimeMap.step(span: 0.01, width: 900) == 0.001 && TimeMap.step(span: 240, width: 900) == 30 && TimeMap.label(1.234, step: 0.001) == "1.234 s" && TimeMap.label(75, step: 5) == "1:15" && TimeMap.label(61.5, step: 0.5) == "1:01.5")

        func s(_ key: UInt16, _ c: String, cmd: Bool = false, opt: Bool = false, ctl: Bool = false) -> Shortcut? { Shortcut.from(key: key, chars: c, command: cmd, option: opt, control: ctl) }
        check("atajos de Pro Tools", s(15, "r") == .zoomOut && s(17, "t") == .zoomIn && s(14, "e") == .zoomToggle && s(33, "[", cmd: true) == .zoomOut && s(30, "]", cmd: true) == .zoomIn
              && s(0, "a", opt: true) == .all && s(3, "f", opt: true) == .fit && s(123, "") == .left && s(124, "") == .right && s(48, "\t") == .nextAttack && s(48, "\t", opt: true) == .previousAttack
              && s(115, "") == .start && s(119, "") == .end && s(44, "?") == .help && s(37, "l", cmd: true) == .rail && s(6, "z") == .zoomer && s(30, "‘", cmd: true, opt: true) == .taller && s(33, "“", cmd: true, opt: true) == .shorter)
        check("zoom vertical: las líneas de dB no se salen", WavePaint.dbMarks(half: 800, limit: 100).allSatisfy { Preview.lin($0) * 800 <= 100 } && !WavePaint.dbMarks(half: 800, limit: 100).isEmpty)
        check("no pisan los que ya estaban", [s(49, " "), s(36, "\r"), s(53, ""), s(18, "1"), s(29, "0"), s(11, "b", cmd: true), s(17, "t", cmd: true), s(6, "z", cmd: true), s(14, "e", cmd: true), s(15, "r", ctl: true)].allSatisfy { $0 == nil })

        var up = [Float](repeating: 0, count: 500)
        for start in [50, 200, 210, 400] { for i in start..<start + 8 { up[i] = 0.5 } }
        check("ataques: cada entrada, sin repetir las pegadas", Events.onsets(up: up, down: up, rate: 100) == [0.5, 2, 4])
        check("marcas: cada cosa quitada, juntando las pegadas", Events.find([0, 2, 3, 0, 2, 0, 0, 0, 0, 0, 0, 0, 5], rate: 100, floor: 1) == [0.01...0.05, 0.12...0.13])
    }

    private static func silence(_ check: (String, Bool) -> Void) {
        let new = SilenceRule()
        check("audios nuevos: fundidos 10 ms, márgenes 20 y 60, profundidad total", new.fadeIn == 10 && new.fadeOut == 10 && new.before == 20 && new.after == 60 && new.depth == -80 && Chain().voices.ride == 0)
        let old = try? JSONDecoder().decode(Chain.self, from: Data(#"{"on":["silence"],"autoSilence":true,"silence":{"below":-40,"longerThan":300}}"#.utf8))
        let bare = try? JSONDecoder().decode(Chain.self, from: Data(#"{"on":["silence"]}"#.utf8))
        check("sesiones anteriores: 3 ms, sin márgenes y silencio total", old?.silence == .legacy(below: -40, longerThan: 300) && bare?.silence == .legacy() && old?.voices.ride == 0)
        let p = AudioEngine.convert(old ?? Chain())
        var c = Chain(); c.silence.depth = -24; c.voices.ride = 35
        let q = AudioEngine.convert(c)
        check("llegan al motor", p.silence_fade_in_ms == 3 && p.silence_fade_out_ms == 3 && p.silence_pad_before_ms == 0 && p.silence_pad_after_ms == 0 && p.silence_depth_db == -80
              && q.silence_fade_in_ms == 10 && q.silence_pad_before_ms == 20 && q.silence_pad_after_ms == 60 && q.silence_depth_db == -24 && q.level_ride == 35)
        check("lo nuevo se guarda y vuelve igual", (try? JSONDecoder().decode(Chain.self, from: JSONEncoder().encode(c))) == c)
        check("Emparejar frases marca Igualar niveles", c.tools(changedFrom: { var o = c; o.voices.ride = 0; return o }()) == [.levels])
        check("ajustes rápidos: Seco, Natural, Suave", SilenceRule.quick.map(\.name) == ["Seco", "Natural", "Suave"] && SilenceRule.quick[1].rule == SilenceRule()
              && { var r = SilenceRule(below: -50, longerThan: 900); r.apply(SilenceRule.quick[2].rule); return r.below == -50 && r.longerThan == 900 && r.matches(SilenceRule.quick[2].rule) }())

        // 1 s de voz, 1 s de pausa, 1 s de voz, y 1 s de cola.
        let env: [Float] = (0..<400).map { (100..<200).contains($0) || $0 >= 300 ? 0.001 : 0.5 }
        let rule = SilenceRule(below: -36, longerThan: 250, fadeIn: 10, fadeOut: 10, before: 100, after: 200)
        let r = SilencePlan.regions(up: env, down: env, rate: 100, rule: rule)
        check("márgenes: respeta antes y después de la voz, no el final", r.count == 2 && abs(r[0].lowerBound - 1.2) < 1e-9 && abs(r[0].upperBound - 1.9) < 1e-9 && abs(r[1].lowerBound - 3.2) < 1e-9 && r[1].upperBound == 4)
        check("pausas cortas: no", SilencePlan.regions(up: env, down: env, rate: 100, rule: SilenceRule(below: -36, longerThan: 1500)).isEmpty)
        let t = 1.0...2.0, g = { (x: Double) in SilencePlan.gain(x, t, fadeIn: 0.2, fadeOut: 0.1, depth: -80) }
        check("fundidos dentro del tramo: baja al irse la voz y sube al volver", g(0.9) == 1 && abs(g(1) - 1) < 1e-9 && abs(g(1.05) - 0.5) < 1e-9 && g(1.5) == 0 && abs(g(1.9) - 0.5) < 1e-9 && abs(g(2) - 1) < 1e-9)
        check("profundidad parcial", abs(SilencePlan.gain(1.5, t, fadeIn: 0, fadeOut: 0, depth: -20) - 0.1) < 1e-6)
        check("fundidos más largos que el tramo se acortan", SilencePlan.gain(1.5, t, fadeIn: 3, fadeOut: 1, depth: -80) <= 1)
        check("cortes que se tocan, unidos", SilencePlan.merged([3...4, 1...2, 2...2.5]) == [1...2.5, 3...4])
    }

    private static func desk(_ check: (String, Bool) -> Void) async {
        let m = DeskModel()
        m.head.time = 4
        m.zoom(by: 4, at: 7)
        check("zoom en el puntero desde la mesa", abs((7 - m.offset) / m.span - 0.5) < 1e-9)
        m.showAll(); m.range = TimeSelection(track: 0, span: 5...6)
        _ = m.perform(.zoomToggle); let close = (m.zoom, m.offset); _ = m.perform(.zoomToggle)
        check("E acerca a la selección y vuelve", abs(close.1 - 5) < 1e-9 && abs(m.duration / close.0 - 1) < 1e-9 && m.zoom == 1 && m.offset == 0)
        _ = m.perform(.fit); let fitted = m.span; _ = m.perform(.all)
        check("⌥F la selección y ⌥A toda la sesión", abs(fitted - 1) < 1e-9 && m.zoom == 1)
        _ = m.perform(.zoomIn); _ = m.perform(.zoomIn); let at = m.offset; _ = m.perform(.right)
        check("flechas mueven la vista", m.offset > at)
        _ = m.perform(.end); let end = m.head.time; _ = m.perform(.start)
        check("Inicio y Fin", end == m.duration && m.head.time == 0 && m.offset == 0)
        _ = m.perform(.nextAttack); let a = m.head.time; _ = m.perform(.nextAttack); let b = m.head.time; _ = m.perform(.previousAttack)
        check("Tab y ⌥Tab saltan de ataque en ataque", a > 0 && b > a && m.head.time == a)
        m.go(to: 3...3.01)
        check("una marca: la centra y acerca", abs(m.offset + m.span / 2 - 3.005) < 1e-6 && m.span <= 0.41)

        m.selected = [0]; m.tune { $0.silence.fadeIn = 25 }
        m.range = TimeSelection(track: 0, span: 1...2); m.silenceRange(in: [0])
        let id = m.tracks[0].edits[0].id
        m.reshape([id], "borde") { $0.end = 2.5 }; m.reshape([id], "borde") { $0.end = 2.7 }
        check("arrastrar un borde cambia la edición, en un solo deshacer", m.tracks[0].edits[0].span == 1...2.7 && m.tracks[0].edits[0].touched && { m.undo(); return m.tracks[0].edits[0].span == 1...2 }())
        m.range = TimeSelection(track: 0, span: 4...5); m.silenceRange(in: [0])
        m.reshape([id]) { $0.fadeOut = 120 }
        check("arrastrar un fundido cambia solo esa edición", m.tracks[0].edits.map(\.shape.fadeOut) == [120, 10] && m.tracks[0].chain.silence.fadeOut == 10 && m.tracks[0].edits[0].shape.fadeIn == 25)
        m.deleteEdits(Set(m.tracks[0].edits.map(\.id))); check("borrar ediciones", m.tracks[0].edits.isEmpty)
        m.openTool = .silence; m.silenceTab = .silences; m.showTools = true
        check("con Silencios abierto: umbral y sin propuesta hasta analizar", m.style(m.tracks[0]).threshold == -36 && m.style(m.tracks[0]).marks.isEmpty && m.style(m.tracks[1]).threshold == nil)
        m.setThreshold(-30)
        check("arrastrar el umbral muestra la propuesta", m.tracks[0].chain.silence.below == -30 && m.tracks[0].chain.on.contains(.silence) && m.style(m.tracks[0]).marks.contains { $0.state == .proposal } && m.tracks[0].edits.isEmpty)
        m.openTool = .dynamics
        check("con Compresión abierta, línea de reducción", m.style(m.tracks[0]).threshold == nil)
        check("barra minimizada", m.rail == m.railWidth && m.perform(.rail) && m.rail == DeskModel.railMiniWidth && m.perform(.rail))
    }

    private static func delivery(_ root: URL, _ check: (String, Bool) -> Void) async {
        let fm = FileManager.default, dir = root.appending(path: "fuentes", directoryHint: .isDirectory), out = root.appending(path: "entrega", directoryHint: .isDirectory)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true); try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        func part(_ s: String) -> URL { let u = out.appending(path: ".p-\(UUID().uuidString)"); try? Data(s.utf8).write(to: u); return u }
        var used: Set<String> = []
        let a = try? Daw.deliver(part("uno"), name: "Voz", into: out, used: &used), b = try? Daw.deliver(part("uno"), name: "voz", into: out, used: &used)
        check("nombres repetidos en la misma entrega", a?.lastPathComponent == "Voz.wav" && b?.lastPathComponent == "voz 2.wav")
        used = []
        let same = try? Daw.deliver(part("uno"), name: "Voz", into: out, used: &used)
        used = []
        let other = try? Daw.deliver(part("dos"), name: "Voz", into: out, used: &used)
        check("mismo contenido: el mismo archivo; cambiado: nombre nuevo y lo entregado intacto", same == a && other != a && other?.lastPathComponent == "Voz 3.wav" && (try? String(contentsOf: a!, encoding: .utf8)) == "uno")

        // Con el motor: dos canales con el mismo nombre.
        let urls = ["Uno", "Dos"].map { dir.appending(path: $0 + ".wav") }
        do {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            for (k, u) in urls.enumerated() {
                let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 96000)!; buffer.frameLength = 96000
                for i in 0..<96000 { buffer.floatChannelData![0][i] = (24000..<48000).contains(i) ? 0 : 0.01 * Float(k + 1) * sinf(Float(i) * 0.03) }
                try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: buffer)
            }
        } catch { check("escribe WAV: \(error)", false); return }
        let m = DeskModel(); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        await m.add(urls).value
        guard m.count == 2 else { check("carga: \(m.message ?? "")", false); return }
        let pyramid = m.tracks[0].peaks.fine
        check("al abrir quedan los niveles de detalle", pyramid?.frames == 96000 && abs(Double(pyramid?.levels[0].hi.max() ?? 0) - 0.01) < 1e-4 && (pyramid?.levels[0].lo.min() ?? 0) < -0.009)
        let read = AudioFileRange.read(urls[0], start: 0.25, end: 0.26)
        check("leer un tramo del archivo", read?.samples.count == 480 && abs((read?.start ?? 0) - 0.25) < 1e-6 && abs(Double(read?.samples[0] ?? 9) - 0.01 * Double(sinf(12000 * 0.03))) < 1e-5)

        // Proveedor falso: la vista pide una vez y sirve lo que llega.
        let store = ViewStore(), key = ViewStore.Key(id: 0, what: 0), who = NSObject()
        var arrived = 0
        let request = ViewStore.Request(start: 0, end: 1, columns: 4, version: .init(1), make: { s, _, n in Series(start: s, rate: Double(n), lo: [0, 0, 0, 0], hi: [1, 1, 1, 1], rms: [0, 0, 0, 0]) })
        let none = store.tile(key, request, for: who) { arrived += 1 }
        for _ in 0..<100 where !store.idle { try? await Task.sleep(for: .milliseconds(10)) }
        check("tramos en segundo plano: primero nada, después llega y avisa", none == nil && arrived == 1 && store.tile(key, nil, for: who, arrived: {})?.series?.hi == [1, 1, 1, 1])
        for i in 1...ViewStore.capacity + 20 { _ = store.tile(.init(id: i, what: 0), request, for: who) {} }
        for _ in 0..<300 where !store.idle { try? await Task.sleep(for: .milliseconds(10)) }
        check("memoria acotada: guarda pocos tramos", store.tiles.count == ViewStore.capacity)

        m.selected = Set(m.tracks.map(\.id)); m.edit { $0.on = [] }
        m.update(m.tracks[1].id) { $0.name = "Uno" }
        m.startDaw()
        guard let d = m.daw else { check("abre la tarjeta", false); return }
        for _ in 0..<300 where d.progress != nil { try? await Task.sleep(for: .milliseconds(20)) }
        let first = d.current ?? []
        check("prepara los elegidos en orden, en la carpeta inyectada", first.map(\.lastPathComponent) == ["Uno.wav", "Uno 2.wav"] && first.allSatisfy { $0.path.hasPrefix(root.path) && $0.path.contains("Para el DAW") } && !m.locked)
        let file = try? AVAudioFile(forReading: first.first ?? urls[0])
        check("24 bits, mismo largo", file?.fileFormat.streamDescription.pointee.mBitsPerChannel == 24 && file?.length == 96000)
        await d.prepare()?.value
        check("sin cambios, entrega los mismos archivos", d.current == first)
        let bytes = first.map { try? Data(contentsOf: $0) }
        m.edit { $0.on = [.amplify]; $0.gain = -9 }
        check("si cambian los ajustes, la tarjeta vuelve a Preparar", d.current == nil)
        await d.prepare()?.value
        check("lo cambiado sale con nombre nuevo, sin tocar lo entregado", d.current?.map(\.lastPathComponent) == ["Uno 3.wav", "Uno 4.wav"] && first.map { try? Data(contentsOf: $0) } == bytes)
        m.selected = [m.tracks[0].id]
        check("si cambia la selección, también", d.current == nil)
        await d.prepare(m.tracks[1].id)?.value
        check("un solo canal, el que se arrastra con ⌥", d.current?.count == 1 && d.ready?.ids == [m.tracks[1].id])
        m.selected = Set(m.tracks.map(\.id)); m.edit { $0.gain -= 1 }
        let task = d.prepare(); d.cancel(); await task?.value
        let left = (try? fm.contentsOfDirectory(atPath: d.folder.path)) ?? []
        check("cancelar no deja restos", d.current == nil && !left.contains { $0.hasPrefix(".parcial") } && !m.locked)
        let items = FileDragView.items(first, at: .zero), view = FileDragView()
        check("arrastre: archivos reales, en orden y solo copia", items.compactMap { ($0.item as? NSURL)?.path } == first.map(\.path)
              && view.operations == .copy)
    }
}
