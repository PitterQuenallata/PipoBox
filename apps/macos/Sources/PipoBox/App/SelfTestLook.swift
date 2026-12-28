import AppKit

/// Preferencias de apariencia, temas, vista Clásica, «Antes», reglas y contrastes.
extension SelfTest {
    /// Preferencias en memoria: las pruebas no escriben las del usuario.
    private final class Memory: UserDefaults {
        nonisolated(unsafe) var box: [String: Any] = [:]
        override func object(forKey k: String) -> Any? { box[k] }
        override func set(_ v: Any?, forKey k: String) { box[k] = v }
    }
    static func look(_ check: (String, Bool) -> Void) async {
        let real = DeskModel.prefs, memory = Memory()
        DeskModel.prefs = memory
        defer { DeskModel.prefs = real; NSApp.appearance = ThemeChoice.dark.appearance }

        let m = DeskModel(demo: false)
        check("de fábrica: tema oscuro, vista Onda, regla en dB", m.theme == .dark && !m.classic && m.shown == .wave && m.rulerUnit == .db && !m.renderer.eager && memory.box.isEmpty)
        m.shown = .classic; m.theme = .light; m.rulerUnit = .percent
        let again = DeskModel(demo: false)
        check("apariencia: se recuerda entre aperturas", again.classic && again.shown == .classic && again.theme == .light && again.rulerUnit == .percent && again.renderer.eager)
        m.shown = .spectrum
        check("elegir Espectro apaga la Clásica", !m.classic && m.oneView == .spectrum && !DeskModel(demo: false).classic)

        // 0 canales
        m.classic = true; m.holdBefore(true); m.showAll(); m.zoom(by: 2); m.range = nil
        check("sin canales: «Antes» no hace nada y la regla y la vista no fallan", !m.holding && m.listen == .processed && m.count == 0)
        let empty = WaveView(m)
        check("sin canales: no hay onda que pintar", empty.job(width: 100, height: 50, scale: 1) == nil)

        // Contrastes (WCAG) en los dos temas.
        func ratio(_ a: NSColor, _ b: NSColor) -> Double {
            let l = [a, b].map { c -> Double in let v = ClassicPalette.rgb(c); return Palette.luminance([Double(v.x), Double(v.y), Double(v.z)]) }
            return (l.max()! + 0.05) / (l.min()! + 0.05)
        }
        for dark in [true, false] {
            var low: [String] = [], worst = 99.0
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                let backs = [("well", Palette.well), ("surface", Palette.surface), ("raised", Palette.raised)]
                let texts = [("texto", Palette.text), ("secundario", Palette.soft), ("dorado", Palette.goldInk), ("aviso", Palette.alert), ("propuesta", Palette.proposal)]
                for (t, c) in texts { for (b, back) in backs where !(b == "raised" && t != "texto" && t != "secundario") {
                    let r = ratio(c, back); worst = min(worst, r); if r < 4.5 { low.append("\(t)/\(b) \(r.text(2))") }
                } }
                if ratio(Palette.onGold, Palette.gold) < 4.5 { low.append("onGold") }
                for g in ChannelGroup.palette.map(\.hex) { let r = ratio(Palette.group(g), Palette.well); if r < 3 { low.append("grupo \(g) \(r.text(2))") } }
            }
            let p = ClassicPalette.theme(dark: dark), wave = ratio(ClassicPalette.color(p.wave), ClassicPalette.color(p.back)), cursor = ratio(ClassicPalette.color(p.cursor), ClassicPalette.color(p.back))
            print(String(format: "contraste %@: texto mínimo %.2f, onda Clásica %.2f, cursor %.2f", dark ? "oscuro" : "claro", worst, wave, cursor))
            check("contraste \(dark ? "oscuro" : "claro"): texto 4.5 o más y grupos legibles \(low.joined(separator: ", "))", low.isEmpty && wave >= 4.5 && cursor >= 7)
        }

        // Reglas.
        let pct = WavePaint.marks(.percent, half: 300, limit: 306), db = WavePaint.marks(.db, half: 300, limit: 306)
        check("regla en %: hasta 100, parejas", pct.last?.text == "100" && pct.allSatisfy { abs(Double($0.text)! / 100 - $0.amp) < 1e-9 })
        check("regla en dB: 0 es amplitud 1", db.first?.text == "0" && db.first?.amp == 1 && db.contains { $0.text == "−6" && abs($0.amp - 0.5012) < 1e-3 })
        check("regla en % con poco alto y con zoom vertical", !WavePaint.marks(.percent, half: 20, limit: 21).isEmpty && WavePaint.marks(.percent, half: 4800, limit: 306).allSatisfy { $0.amp * 4800 <= 307 })
        check("Shift+clic: queda quieto el extremo lejano, o el cursor", DeskModel.anchor(for: 5, range: 1...4, cursor: 9) == 1 && DeskModel.anchor(for: 0, range: 1...4, cursor: 9) == 4 && DeskModel.anchor(for: 7, range: nil, cursor: 2) == 2)

        // Con audio real del motor.
        let u = FileManager.default.temporaryDirectory.appending(path: "pipobox-clasica-\(getpid()).wav"); defer { try? FileManager.default.removeItem(at: u) }
        let a = DeskModel(demo: false); a.monitorTrim = -120; a.classic = true; a.theme = .dark
        do { try write(u, (0..<96000).map { 0.8 * sinf(Float($0) * 0.06) }) } catch { check("escribe el WAV de prueba: \(error)", false); return }
        await a.add([u]).value
        func ready() async { await a.settled(); let end = Date().addingTimeInterval(20); while !a.renderer.idle, Date() < end { try? await Task.sleep(for: .milliseconds(10)) } }
        await ready()
        guard let t = a.current else { check("abre el WAV de prueba", false); return }
        let before = a.rendered(t)
        a.edit { $0.model = .curve; $0.curve = PresetLibrary().curve[0].value; $0.on.insert(.dynamics) }
        await ready()
        let data = a.rendered(a.current!), n = data.up.count
        check("Clásica con 9.1: los picos bajan", data !== before && (data.up.max() ?? 1) < (before.up.max() ?? 0) * 0.8)
        var job = WaveJob(data: data, visible: 0...Double(n) / data.source.rate, w: n, h: 100, scale: 1)
        job.classic = .theme(dark: true); job.invert = true
        let cols = WavePaint.columns(job).cols
        check("columnas de Clásica = columnas procesadas del motor", (1..<n - 1).allSatisfy { abs(cols[$0].hi - data.up[$0]) < 2e-3 && abs(cols[$0].lo + data.down[$0]) < 2e-3 })
        let painted = WavePaint.paintClassic(job), p = job.classic!
        func pixel(_ s: IOSurface?, _ x: Int, _ y: Int) -> SIMD3<Float> {
            guard let s else { return [-1, -1, -1] }
            s.lock(options: .readOnly, seed: nil); defer { s.unlock(options: .readOnly, seed: nil) }
            let v = s.baseAddress.load(fromByteOffset: y * s.bytesPerRow + x * 4, as: UInt32.self)
            return SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255))
        }
        check("Clásica: opaca, de un solo dorado", pixel(painted.0, n / 2 + 3, 2) == p.back && pixel(painted.0, n / 2 + 3, 46) == p.wave && p.wave == [233, 191, 98])
        check("selección invertida: cambian fondo y onda", pixel(painted.inverted, n / 2 + 3, 2) == p.wave && pixel(painted.inverted, n / 2 + 3, 46) == p.back)

        let v = WaveView(a); v.frame = NSRect(x: 0, y: 0, width: 600, height: 120)
        func show() { let tr = a.current!; v.show(WaveSurface(model: a, track: tr, data: a.rendered(tr), visible: a.visible, selection: nil, color: a.hex(tr), processed: a.listen == .processed, detailed: true, style: a.style(tr), aligned: false, tall: 1, classic: a.classic ? ClassicLook(unit: a.rulerUnit) : nil)) }
        show()
        var j = v.job(width: 600, height: 120, scale: 1)
        check("Clásica: sin rojo, sin reducción y sin marcas", j?.classic != nil && j?.reduction == false && j?.events.isEmpty == true && j?.marks.isEmpty == true)
        a.silenceRange(in: [t.id]); a.range = TimeSelection(track: t.id, span: 0.5...1); a.silenceRange(in: [t.id])
        check("las ediciones solo se dibujan con Silencio abierto", a.style(a.current!).marks.isEmpty)
        a.openTool = .silence
        check("con Silencio abierto, sí", a.style(a.current!).marks.count == 1)
        a.openTool = .dynamics

        check("Clásica: clic derecho con lo habitual", v.classicMenu(nil).items.map(\.title) == ["Silenciar", "Acercar a la selección", "Ver todo"])

        // Cambio de tema en caliente.
        let was = (a.tracks.count, a.current!.edits.count, a.canUndo)
        a.theme = .light; v.appearance = a.theme.appearance; show(); j = v.job(width: 600, height: 120, scale: 1)
        check("tema claro en caliente: la onda cambia de colores y no se pierde nada", NSApp.appearance?.isDark == false && j?.light == true && j?.classic == .theme(dark: false) && was == (a.tracks.count, a.current!.edits.count, a.canUndo))
        a.theme = .system; check("tema del sistema: la app no fuerza apariencia", NSApp.appearance == nil)
        a.theme = .dark; v.appearance = a.theme.appearance
        check("de vuelta en oscuro", v.job(width: 600, height: 120, scale: 1)?.light == false)

        // Antes.
        a.holdBefore(true); a.holdBefore(true); show()
        check("«Antes» apretado: suena y se ve el original", a.listen == .original && v.job(width: 600, height: 120, scale: 1)?.processed == false)
        a.holdBefore(false); check("al soltar, vuelve", a.listen == .processed && !a.holding)
        a.listen = .original; a.holdBefore(true); a.holdBefore(false); check("si ya estaba en Original, queda así", a.listen == .original)
        a.listen = .processed; a.holdBefore(true); a.classic = false; check("salir de Clásica suelta «Antes»", !a.holding && a.listen == .processed)
        a.shutdown()
    }
}
