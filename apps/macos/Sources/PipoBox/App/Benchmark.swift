import AppKit

/// Desarrollo: `PipoBox --medir`. Tiempo que el hilo principal tarda por cuadro en los gestos habituales (a 60 Hz hay 16.7 ms).
@MainActor enum Benchmark {
    static func run(_ m: DeskModel) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else { exit(1) }
            w.setContentSize(NSSize(width: 1440, height: 850)); w.ignoresMouseEvents = true; w.orderBack(nil) // sin tomar el foco
            try? await Task.sleep(for: .seconds(1))
            @MainActor func measure(_ name: String, _ f: @MainActor (Int) -> Void) async {
                var t: [Double] = []
                for i in 0..<60 {
                    let s = CACurrentMediaTime()
                    f(i); await Task.yield(); w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded(); CATransaction.flush()
                    t.append((CACurrentMediaTime() - s) * 1000)
                    try? await Task.sleep(for: .milliseconds(4))
                }
                t.sort(); print(String(format: "%@  mediana %.1f ms, peor %.1f ms", name.padding(toLength: 12, withPad: " ", startingAt: 0), t[30], t[59]))
            }
            if CommandLine.arguments.contains("--largo") { // 20 canales de 4 minutos, como una canción real
                m.insert((0..<20).map { k in
                    let v = (0..<24000).map { (i: Int) -> Float in
                        let t = Double(i), slow = abs(sin(t * 0.013 + Double(k))), fast = abs(sin(t * 0.41 + Double(k)))
                        return Float(slow * fast * 0.8)
                    }
                    return ("Canal \(k + 1)", Peaks(up: v, down: v, rate: 100))
                })
                try? await Task.sleep(for: .seconds(1))
            }
            // `--latencia --carpeta <wavs>`: del cambio de un control al píxel nuevo de la onda del canal elegido.
            if CommandLine.arguments.contains("--latencia"), let i = CommandLine.arguments.firstIndex(of: "--carpeta") {
                m.monitorTrim = -120
                await m.add(SelfTest.wavs(CommandLine.arguments[i + 1])).value
                while !m.renderer.idle { try? await Task.sleep(for: .milliseconds(100)) }
                await latency(m, w); fflush(stdout); exit(0)
            }
            // `--carpeta <wavs>`: con audios reales (solo lectura), mide desplazar y hacer zoom a varias escalas.
            if let i = CommandLine.arguments.firstIndex(of: "--carpeta"), CommandLine.arguments.indices.contains(i + 1) {
                m.monitorTrim = -120
                var from = Date()
                await m.add(SelfTest.wavs(CommandLine.arguments[i + 1])).value
                while !m.renderer.idle { try? await Task.sleep(for: .milliseconds(100)) }
                print(String(format: "%d canales, %.0f s; abiertos y calculados en %.1f s; niveles de detalle %.0f MB", m.count, m.duration, Date().timeIntervalSince(from),
                             Double(m.tracks.reduce(0) { $0 + ($1.peaks.fine?.bytes ?? 0) }) / 1e6))
                m.rowHeight = 56
                for (name, span) in [("todo", m.duration), ("30 s", 30), ("3 s", 3), ("100 ms", 0.1), ("5 ms", 0.005)] {
                    let mid = m.duration * 0.4
                    m.go(to: mid...mid + span, pad: 0); try? await Task.sleep(for: .seconds(1))
                    _ = PaintClock.shared.take(); from = Date()
                    await measure("mover \(name)") { _ in m.setOffset(m.offset + m.span * 0.01) }
                    await measure("zoom \(name)") { k in m.zoom(by: k < 30 ? 1.02 : 1 / 1.02, at: m.offset + m.span * 0.3) }
                    let p = PaintClock.shared.take(), wall = Date().timeIntervalSince(from)
                    if !p.isEmpty { print(String(format: "  %@: %d dibujos en %.1f s, mediana %.1f ms, p95 %.1f ms, peor %.1f ms", name, p.count, wall, p[p.count / 2], p[p.count * 95 / 100], p.last!)) }
                }
                print("tramos calculados: \(m.views.built), guardados: \(m.views.tiles.count)")
                fflush(stdout); exit(0)
            }
            // `--solo control`: repite un gesto para poder perfilarlo.
            if CommandLine.arguments.contains("--solo") {
                for _ in 0..<5 { await measure("control") { m.bind(\.gain).wrappedValue = -3 - Double($0) * 0.1 } }
                fflush(stdout); exit(0)
            }
            await measure("cursor") { m.seek(Double($0) * 0.1) }
            await measure("seleccion") { m.range = TimeSelection(track: 0, span: 2...(2.1 + Double($0) * 0.1)) }
            m.range = nil
            await measure("control") { m.bind(\.gain).wrappedValue = -3 - Double($0) * 0.1 }
            await measure("curva") { i in m.edit("curva") { $0.curve.points[1].y = -9.5 - Double(i) * 0.1 } }
            await measure("zoom") { _ in m.zoom(by: 1.03) }
            await measure("mover") { m.setOffset(Double($0) * 0.05) }
            m.openTool = nil
            await measure("sin panel") { m.bind(\.gain).wrappedValue = -3 - Double($0) * 0.1 }
            m.listen = .original
            await measure("sin ondas") { m.bind(\.gain).wrappedValue = -3 - Double($0) * 0.1 }
            await measure("alto") { m.rowHeight = 50 + Double($0) }
            fflush(stdout); exit(0)
        }
    }
    private static func wave(_ v: NSView, _ id: Int) -> WaveView? {
        if let v = v as? WaveView, v.now?.track.id == id, !v.visibleRect.isEmpty { return v }
        for s in v.subviews { if let f = wave(s, id) { return f } }
        return nil
    }
    private static func latency(_ m: DeskModel, _ w: NSWindow) async {
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        m.edit { $0.model = .curve; $0.curve = PresetLibrary().curve[0].value; $0.on.insert(.dynamics) }
        for (layout, all) in [(DeskModel.Layout.one, false), (.all, true)] {
            for classic in [true, false] {
                m.classic = classic; m.show(layout); m.selected = all ? Set(m.tracks.map(\.id)) : [m.tracks[1].id]
                for (name, span) in [("todo", m.duration), ("3 s", 3.0)] {
                    m.go(to: span == m.duration ? 0...span : 32...35, pad: 0); await pause(1500)
                    while !m.renderer.idle { await pause(100) }
                    guard let t = m.current, let v = wave(w.contentView!, t.id) else { print("sin onda a la vista"); return }
                    // Huella de los píxeles de la onda: cuándo cambian por primera vez y cuándo quedan definitivos.
                    func pixels() -> UInt64 {
                        guard let c = v.layer?.contents else { return 0 }
                        let i = c as! IOSurface
                        i.lock(options: .readOnly, seed: nil); defer { i.unlock(options: .readOnly, seed: nil) }
                        let p = i.baseAddress.bindMemory(to: UInt64.self, capacity: i.allocationSize / 8)
                        var h: UInt64 = 0
                        for k in 0..<i.allocationSize / 8 { h = h &* 31 &+ p[k] }
                        return h
                    }
                    var times: [Double] = [], finals: [Double] = []
                    for k in 0..<10 {
                        await pause(500)
                        let old = ObjectIdentifier(m.rendered(t)), was = pixels(), from = CACurrentMediaTime()
                        var first: Double?
                        m.edit { $0.gain = k % 2 == 0 ? 3 : 1 }
                        repeat {
                            await pause(2)
                            if first == nil, pixels() != was { first = CACurrentMediaTime() - from }
                        } while CACurrentMediaTime() - from < 10 && !({ let now = ObjectIdentifier(m.rendered(t)); return now != old && v.painted == now && m.views.idle && !v.busy }())
                        finals.append((CACurrentMediaTime() - from) * 1000); times.append((first ?? CACurrentMediaTime() - from) * 1000)
                    }
                    times.sort(); finals.sort()
                    // Arrastrando un control 2 s: cuántas veces cambia la onda antes de soltarlo.
                    while !m.renderer.idle { await pause(100) }
                    await pause(500)
                    var during = 0, last = pixels()
                    let stall = Stall()
                    for k in 0..<120 {
                        m.edit("arrastre") { $0.gain = 1 + Double(k) * 0.03 }; await pause(16)
                        if k % 4 == 3 { let now = pixels(); if now != last { during += 1; last = now } }
                    }
                    let block = stall.stop() * 1000
                    print(String(format: "%@, %@, %@: primer píxel nuevo %.0f ms (peor %.0f), definitivo %.0f ms; arrastrando 2 s: %d cambios, bloqueo %.0f ms",
                                 all ? "todos" : "un canal", classic ? "Clásica" : "Detallada", name, times[5], times[9], finals[5], during, block))
                    fflush(stdout)
                }
            }
        }
    }
}
