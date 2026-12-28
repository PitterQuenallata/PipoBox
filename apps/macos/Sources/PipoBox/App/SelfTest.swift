import AppKit
import AVFoundation
import CPipoBox
import QuartzCore

/// `PipoBox --prueba`: comprueba la lógica de la mesa. No toca los presets guardados.
@MainActor enum SelfTest {
    static func run(_ m: DeskModel) async {
        var bad = 0
        func check(_ t: String, _ ok: Bool) { print(ok ? "bien " : "MAL  ", t); if !ok { bad += 1 } }
        var lib = PresetLibrary()
        let nine = lib.curve.first?.value.points ?? [], slope = { (i: Int) in (nine[i + 1].y - nine[i].y) / (nine[i + 1].x - nine[i].x) }
        check("en Curva viene solo el 9.1: 10.09:1 arriba de -11.1 y 1.02:1 abajo", lib.curve.map(\.name) == ["9.1"] && lib.eq.isEmpty && nine.count == 3 && abs(1 / slope(1) - 10.09) < 0.01 && abs(slope(0) - 1.02) < 0.005)
        let sampleCurve = CurveDynamics(points: [CurvePoint(x: -100, y: -100), CurvePoint(x: -18, y: -18), CurvePoint(x: 0, y: -9)])
        lib.curve = [Preset(name: "Prueba", value: sampleCurve)]
        check("presets ida y vuelta por JSON", (try? JSONDecoder().decode(PresetLibrary.self, from: JSONEncoder().encode(lib)))?.curve == lib.curve)
        let f = Preview.curve(Chain(curve: sampleCurve))
        check("la curva pasa por sus puntos", sampleCurve.points.allSatisfy { abs(f($0.x) - $0.y) < 1e-6 })

        for (r, step, log) in [(-20.0...40.0, 0.5, false), (20.0...1500.0, 10.0, true), (0.5...50.0, 0.5, true), (1.0...12.0, 0.1, true)] {
            let ok = stride(from: 0.0, through: 1, by: 0.01).allSatisfy { p in
                let v = Knob.value(p, r, step: step, log: log); return r.contains(v) && abs(Knob.value(Knob.position(v, r, log: log), r, step: step, log: log) - v) < 1e-9 }
            check("perilla \(r): ida y vuelta, y llega a las puntas", ok && Knob.value(0, r, step: step, log: log) == r.lowerBound && Knob.value(1, r, step: step, log: log) == r.upperBound)
        }
        check("aguja: 0 a la derecha y 20 a la izquierda", NeedleDial.place(0) == 1 && NeedleDial.place(20) == 0 && NeedleDial.place(99) == 0)
        do {
            let old = m.head.time, chain = m.tracks[0].chain; m.head.time = 5; m.selected = [0]; m.edit { $0.model = .fet; $0.fet = .factory }
            let on = m.reductionNow; m.listen = .original; let off = m.reductionNow; m.listen = .processed; m.undo(); m.selected = Set(m.tracks.map(\.id)); m.head.time = old
            check("aguja se mueve con FET y descansa en Original", on > 1 && off == 0 && m.tracks[0].chain == chain)
        }

        let before = m.tracks[0].chain
        for g in stride(from: -4.0, through: -8, by: -1) { m.bind(\.gain).wrappedValue = g }
        check("cambia todos los elegidos", m.tracks.allSatisfy { $0.chain.gain == -8 })
        m.undo(); check("arrastrar cuenta como un solo deshacer", m.tracks[0].chain == before)
        m.redo(); check("rehacer", m.tracks[0].chain.gain == -8)
        m.undo(); m.selected = [2]
        m.edit { $0.gain = -20 }; check("no toca los no elegidos", m.tracks[0].chain == before && m.tracks[2].chain.gain == -20); m.undo()
        m.range = TimeSelection(track: 1, span: 2...3); m.silenceRange(in: [1])
        let r = m.rendered(m.tracks[1]), k = m.tracks[1].peaks.rate
        check("Silence deja en cero solo el tramo", r.up[Int(2.1 * k)...Int(2.9 * k)].allSatisfy { $0 == 0 } && r.up[Int(1 * k)] > 0 && m.tracks[0].edits.isEmpty); m.undo()
        m.selected = [0]; m.edit { $0.on = [.amplify] }; m.normalize(toPercent: 50)
        check("Calculate Now al 50 % deja el pico en 0.5", abs(m.rendered(m.tracks[0]).peak - 0.5) < 1e-3)
        m.zoom(by: 4); m.setOffset(999); check("el zoom no se sale del final", abs(m.visible.upperBound - m.duration) < 1e-6)

        // Audio propio: 2 s estéreo a 44.1 kHz, pico 0.5 en el segundo canal.
        let u = FileManager.default.temporaryDirectory.appending(path: "pipobox-prueba-\(getpid()).wav"); defer { try? FileManager.default.removeItem(at: u) }
        do {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 88200)!
            b.frameLength = 88200
            for i in 0..<88200 { b.floatChannelData![0][i] = 0; b.floatChannelData![1][i] = 0.5 * sinf(Float(i) * 0.1) }
            try { try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b) }()
            let p = try Peaks.read(u)
            check("lee WAV estéreo: duración y pico", abs(p.duration - 2) < 0.011 && abs((p.up.max() ?? 0) - 0.5) < 0.01 && abs((p.down.max() ?? 0) - 0.5) < 0.01)
        } catch { check("lee WAV: \(error)", false) }
        // Huella de la vista previa: cambia si una optimización altera el resultado.
        var sum = 0.0
        for model in [DynamicsModel.curve, .optical, .color] { // los tres de la huella original
            var c = before; c.model = model; c.on.insert(.levels); c.autoSilence = true
            c.optical = Optical(type: "2A", reduction: 30, gain: 3, limit: false)
            c.color = ColorComp(character: "Válvula", threshold: -16, ratio: 3, attack: 8, release: 160, saturation: 38, mix: 100, gain: 2)
            c.fet = FET(ratio: "4", input: -12, output: 20, attack: 40, release: 65, mix: 100)
            let r = Preview.render(m.tracks[3].peaks, c, cuts: [1...2], soft: [4...5])
            for (k, v) in [r.up, r.down, r.refUp, r.refDown, r.reduction].enumerated() {
                for i in v.indices { sum += Double(v[i]) * Double((k + 1) * (i % 7 + 1)) }
            }
            sum += Double(r.peak + r.deepest + r.sourcePeak)
        }
        print(String(format: "huella %.4f", sum))
        let long = Peaks(up: (0..<24000).map { Float($0 % 97) / 97 }, down: (0..<24000).map { Float($0 % 89) / 89 }, rate: 100), t = Date()
        for _ in 0..<20 { _ = Preview.render(long, before, cuts: [], soft: []) }
        print(String(format: "20 canales de 4 min: %.0f ms", Date().timeIntervalSince(t) * 1000))
        older(check)
        groups(check)
        meter(check)
        tools(check)
        compatibility(check)
        await engine(m, check)
        await files(check)
        await navigation(check)
        await phrases(check)
        await fromEmpty(check)
        await editing(check)
        await look(check)
        check("la ventana pregunta antes de cerrar", NSApp.windows.contains { $0.delegate.map { String(describing: type(of: $0)).contains("CloseGuard") } == true })
        m.shutdown()
        print(bad == 0 ? "TODO BIEN" : "\(bad) FALLAS"); fflush(stdout); exit(bad == 0 ? 0 : 1)
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    /// Espera a que no quede ninguna onda por calcular.
    @discardableResult private static func settle(_ m: DeskModel, _ limit: Double = 60) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !m.renderer.idle { if Date() > end { return false }; await wait(0.01) }
        return true
    }

    private static func groups(_ check: (String, Bool) -> Void) {
        let m = DeskModel(), names = { m.groups.map(\.name) }
        let six = names()
        check("seis grupos iniciales", six == ["Principal", "Sopranos", "Contraltos", "Tenores", "Bajos", "Coro"])
        check("nombre vacío no vale", m.addGroup("   ") == nil && names() == six && !m.canUndo)
        let id = m.addGroup("Sopranos", moving: [0, 1])!
        check("crear con los elegidos, nombre repetido admitido", names().filter { $0 == "Sopranos" }.count == 2 && m.members(id) == [0, 1] && m.tracks[0].group == id)
        m.undo(); check("deshacer crear devuelve los canales", names() == six && m.tracks[0].group == 0 && m.members(0) == [0, 1, 2])
        m.redo(); check("rehacer crear", m.members(id) == [0, 1])
        m.renameGroup(id, "  Solistas "); m.renameGroup(id, "")
        check("renombrar, sin aceptar vacío", m.group(id)?.name == "Solistas")
        m.colorGroup(id, 0x4DD8E6); check("color", m.group(id)?.hex == 0x4DD8E6)
        m.moveGroup(id, by: -1); check("ordenar", m.groups.map(\.id) == [0, 1, 2, 3, 4, id, 5])
        m.undo(); check("deshacer ordenar", m.groups.last?.id == id)
        m.assign([2, 3], to: id); check("mover varios", m.members(id) == [0, 1, 2, 3])
        m.removeGroup(id); check("borrar deja sus canales sin grupo", m.group(id) == nil && m.members(ChannelGroup.none) == [0, 1, 2, 3])
        m.undo(); check("deshacer borrar", m.group(id)?.name == "Solistas" && m.members(id) == [0, 1, 2, 3])
        check("grupos ida y vuelta por JSON", (try? JSONDecoder().decode([ChannelGroup].self, from: JSONEncoder().encode(m.groups))) == m.groups)
        let p = Peaks(up: [0.1], down: [0.1], rate: 100)
        m.insert([("Tenor 1", p), ("Soprano 1", p)])
        check("proyecto propio: solo los grupos que hacen falta", names() == ["Sopranos", "Tenores"] && m.tracks.map(\.group) == [3, 1])
        m.removeGroup(1); m.insert([("Soprano 2", p), ("Bajo", p)])
        check("al agregar, crea los que falten", names() == ["Tenores", "Sopranos", "Bajos"] && m.tracks.map(\.group) == [3, -1, 1, 4])
        m.undo(); check("deshacer agregar quita sus grupos", names() == ["Tenores"] && m.count == 2)
    }

    /// Fase 7: controles que encienden, comparador, fader, canales mínimos y nombres.
    private static func tools(_ check: (String, Bool) -> Void) {
        let m = DeskModel()
        m.edit { $0.on = [] }
        func moves<V: Equatable>(_ name: String, _ p: WritableKeyPath<Chain, V>, _ v: V, _ t: Tool) {
            let old = m.tracks.map(\.chain)
            m.bind(p).wrappedValue = v
            let lit = m.tracks.allSatisfy { $0.chain.on == [t] && $0.chain[keyPath: p] == v }
            m.undo()
            check("mover \(name) enciende \(t.title), en un solo deshacer", lit && m.tracks.map(\.chain) == old)
        }
        moves("la ganancia", \.gain, -7, .amplify)
        moves("un fader", \.eq.bands[2], 4, .equalizer)
        moves("el Master", \.eq.master, 80, .equalizer)
        moves("Eses", \.voices.ess, 70, .ess)
        moves("la frecuencia de Eses", \.voices.essFrom, 7000, .ess)
        moves("Golpes de P", \.voices.pops, 80, .pops)
        moves("Quitar clics", \.voices.declick, 60, .declick)
        moves("Quitar filtración", \.voices.bleed, 60, .bleed)
        moves("Alinear", \.voices.align, 60, .align)
        moves("Igualar niveles", \.voices.level, -12, .levels)
        moves("una regla de Silencio", \.silence.below, -50, .silence)
        moves("una perilla óptica", \.optical.reduction, 40, .dynamics)
        m.bind(\.voices.ess).wrappedValue = 60; m.toggle(.ess)
        check("la casilla sigue apagando", m.tracks.allSatisfy { !$0.chain.on.contains(.ess) && $0.chain.voices.ess == 60 }); m.undo(); m.undo()
        m.setBleed(3); check("elegir qué canal se cuela enciende Quitar filtración", m.tracks[0].chain.on.contains(.bleed)); m.undo()

        check("fader: arrastre relativo, sin saltar al tocar", Knob.dragged(0.3, up: 0, travel: 138, fine: false) == 0.3 && abs(Knob.dragged(0.5, up: 13.8, travel: 138, fine: false) - 0.6) < 1e-9
              && abs(Knob.dragged(0.5, up: -13.8, travel: 138, fine: true) - 0.485) < 1e-9 && Knob.dragged(0.9, up: 500, travel: 138, fine: false) == 1 && Knob.dragged(0.1, up: -500, travel: 138, fine: false) == 0)
        check("fader: 0 dB al medio y 100 % en el Master", Knob.value(0.5, -15...15, step: 0.1, log: false) == 0 && Knob.value(0.5, 0...200, step: 1, log: false) == 100)

        // Comparador
        var chain = Chain()
        check("neutros: ninguno tiene ajustes ni procesa", DynamicsModel.compared.allSatisfy { model in chain.model = model; return !chain.hasSettings(model) && AudioEngine.convert(chain).on & UInt32(PB_DYNAMICS) == 0 })
        check("valores neutros", Optical().reduction == 0 && Optical().gain == 0 && ColorComp().threshold == 0 && ColorComp().ratio == 1 && ColorComp().saturation == 0 && ColorComp().gain == 0 && ColorComp().mix == 100 && FET().input == -30 && FET().output == 30)
        m.listen = .original; m.compare(.fet)
        check("comparar: elige, enciende y vuelve a Procesado", m.listen == .processed && m.tracks.allSatisfy { $0.chain.model == .fet && $0.chain.on.contains(.dynamics) })
        m.undo(); m.bind(\.fet.input).wrappedValue = -10; m.bind(\.optical.reduction).wrappedValue = 50
        let set = m.chain
        for model in [DynamicsModel.curve, .optical, .color, .off, .fet, .off] { m.compare(model) }
        check("comparar no pierde los ajustes", m.chain.fet == set.fet && m.chain.optical == set.optical && m.chain.model == .off && AudioEngine.convert(m.chain).on & UInt32(PB_DYNAMICS) == 0)
        check("solo marcan los que tienen ajustes", m.chain.hasSettings(.fet) && m.chain.hasSettings(.optical) && !m.chain.hasSettings(.color) && !m.chain.hasSettings(.curve))
        let after = m.chain; m.undo()
        check("comparar seguido cuenta como un solo deshacer", m.chain.model == set.model && after.model == .off && m.chain.fet == set.fet)
        check("«Sin compresor» se guarda", (try? JSONDecoder().decode(Chain.self, from: JSONEncoder().encode(after)))?.model == .off)

        // Canales mínimos
        m.selected = [1]
        check("con un canal no se iguala; alinear cuenta la guía", !m.enough(.levels) && m.enough(.align))
        m.selected = [0]; check("la guía sola no alcanza para alinear", !m.enough(.align))
        m.selected = [0, 1]; check("con dos alcanza", m.enough(.levels) && m.enough(.align))
        check("nombres", Tool.ess.title == "Eses" && Tool.ess.english == "De-esser" && Tool.dynamics.title == "Compresión" && DeskModel.Workspace.classic.title == "Básicos" && DeskModel.Workspace.classic.rawValue == "Clásico")
        let z = DeskModel.zones([0, 2, 3, 0, 0, 1.5, 0, 0, 0, 0, 0, 0, 0, 6.2, 0.4])
        check("zonas: las muy cercanas cuentan como una", z.0 == 2 && z.1 == 6.2)
        check("mismo volumen: mitad de amplitud son 6 dB, sin contar el silencio", abs(Matcher.difference([0.4, 0.2, 0.001], [0.2, 0.1, 0.9]) - 6.0206) < 0.001 && Matcher.difference([0, 0], [0, 0]) == 0)
    }

    /// Sesiones y presets de versiones anteriores suenan igual.
    private static func compatibility(_ check: (String, Bool) -> Void) {
        let json = JSONDecoder()
        func sent(_ text: String) -> pb_chain? { (try? json.decode(Chain.self, from: Data(text.utf8))).map(AudioEngine.convert) }
        func old(_ model: String, _ extra: String = "") -> String { #"{"model":""# + model + #"","on":["dynamics"]"# + extra + "}" }
        let o = sent(old("Óptico")), c = sent(old("Color")), f = sent(old("FET")), part = sent(old("FET", #","fet":{"ratio":"8"}"#))
        check("un modelo de antes sin sus ajustes suena como antes", o?.optical_reduction == 30 && o?.optical_gain_db == 3 && c?.color_threshold_db == -16 && c?.color_ratio == 3 && c?.color_saturation == 38 && c?.color_gain_db == 2 && f?.fet_input_db == -12 && f?.fet_output_db == 20
              && [o, c, f].allSatisfy { ($0?.on ?? 0) & UInt32(PB_DYNAMICS) != 0 } && part?.fet_input_db == -12 && part?.fet_ratio == Int32(PB_FET_8))
        let saved = sent(old("FET", #","fet":{"ratio":"4","input":-12,"output":20,"attack":40,"release":65,"mix":100},"optical":{"type":"2A","reduction":30,"gain":3},"color":{"attack":8,"character":"Válvula","gain":2,"mix":100,"ratio":3,"release":160,"saturation":38,"threshold":-16}"#))
        check("lo guardado manda sobre el neutro", saved?.fet_input_db == -12 && saved?.optical_reduction == 30 && saved?.color_threshold_db == -16)
        let lib = PresetLibrary()
        check("presets de fábrica con sus valores de siempre", lib.optical[0].value == Optical(type: "2A", reduction: 30, gain: 3, limit: false)
              && lib.color[0].value == ColorComp(character: "Válvula", threshold: -16, ratio: 3, attack: 8, release: 160, saturation: 38, mix: 100, gain: 2)
              && lib.fet[0].value == FET(ratio: "4", input: -12, output: 20, attack: 40, release: 65, mix: 100))
        check("presets generales con sus valores de siempre", lib.general.count == 4 && lib.general.allSatisfy { $0.value.fet == .factory && $0.value.color == .factory }
              && lib.general[0].value.optical == .factory && lib.general[1].value.optical.reduction == 46)
    }

    /// El arranque vacío y, con audio de verdad, lo que quita cada herramienta y «Mismo volumen».
    private static func fromEmpty(_ check: (String, Bool) -> Void) async {
        let m = DeskModel(demo: false); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        check("arranca vacío, sin cambios sin guardar", m.head.time == 0 && m.count == 0 && m.tracks.isEmpty && m.groups.isEmpty && !m.isDemo && !m.dirty && !m.canSave && !m.canExport && !m.canUndo)
        m.togglePlay(); m.rewind(); m.zoom(by: 2); m.zoom(by: 0.5); m.show(.one); m.show(.all); m.pickAll(); m.undo(); m.redo(); m.startExport(); m.silenceRange(in: []); m.normalize(toPercent: 100)
        m.analyze(.breath); m.analyze(.auto); m.apply(.auto); m.apply(.breath); m.step(1); m.deleteKind(.auto); m.deleteEdits([1]); m.audition = true; m.audition = false; m.compare(.fet); m.hear(.ess); m.toggle(.ess); m.bind(\.gain).wrappedValue = -9; m.remove(0); m.seek(3); m.setGuide(0); m.setBleed(0); m.matchVolume = true; m.matchVolume = false
        check("todas las acciones con 0 canales no hacen nada ni fallan", !m.head.playing && m.head.time == 0 && m.count == 0 && m.export == nil && m.hearing == nil && !m.dirty && !m.save(to: URL(filePath: "/no-se-escribe")) && m.current == nil && m.duration == 1)

        let dir = FileManager.default.temporaryDirectory.appending(path: "pipobox-vacio-\(getpid())", directoryHint: .isDirectory); defer { try? FileManager.default.removeItem(at: dir) }
        // Voz sintética con eses (agudos) y golpes (45 Hz).
        var seed: UInt32 = 7, last = 0.0
        let x: [Float] = (0..<288000).map { i in
            let t = Double(i) / 48000; seed = seed &* 1664525 &+ 1013904223; let w = Double(seed) / 2147483648 - 1
            let hiss = 0.09 * (w - last); last = w
            var v = 0.12 * sin(2 * .pi * 220 * t) + 0.06 * sin(2 * .pi * 660 * t)
            if t.truncatingRemainder(dividingBy: 1) > 0.8 { v = hiss }
            if t.truncatingRemainder(dividingBy: 2) > 0.3, t.truncatingRemainder(dividingBy: 2) < 0.42 { v += 0.6 * sin(2 * .pi * 45 * t) }
            return Float(v)
        }
        let urls = ["Uno", "Dos"].map { dir.appending(path: $0 + ".wav") }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); for u in urls { try write(u, x) } } catch { check("escribe WAV: \(error)", false); return }
        await m.add(urls).value
        check("agregar desde vacío", m.count == 2 && !m.groups.isEmpty && m.dirty && m.canSave && m.selected.count == 2 && m.hasGuide)
        @MainActor func ready() async { await m.settled(); await settle(m); while m.matcher.busy { await wait(0.05) }; await settle(m) }
        await ready()
        m.workspace = .voices; m.openTool = .ess; m.bind(\.voices.ess).wrappedValue = 70; await ready()
        let s = m.removedSummary(.ess), red = m.rendered(m.tracks[0]).removed
        print("Eses en la prueba: \(s?.zones ?? -1) zonas, hasta \((s?.db ?? 0).text()) dB")
        check("el panel tiene el dato real de Eses", (s?.zones ?? 0) >= 10 && (s?.db ?? 0) > 3)
        check("lo quitado llega para pintarlo en rojo", red?.tool == .ess && (red?.up.max() ?? 0) > 0.01)
        m.openTool = .pops; m.bind(\.voices.pops).wrappedValue = 80; await ready()
        check("Golpes de P: zonas y dB", (m.removedSummary(.pops)?.zones ?? 0) >= 4 && m.rendered(m.tracks[0]).removed?.tool == .pops)
        m.hear(.pops); check("oír solo lo que quita", m.hearing == .pops); m.hear(.ess); check("uno a la vez", m.hearing == .ess && m.openTool == .ess)
        m.openTool = nil; check("cerrar la herramienta lo apaga", m.hearing == nil)
        m.hear(.ess); m.toggle(.ess); check("apagar la herramienta lo apaga", m.hearing == nil); m.undo()
        m.hear(.ess); m.workspace = .classic; check("cambiar de procesos lo apaga, y sin rojo", m.hearing == nil && m.renderer.removedTool == nil)
        await ready(); check("sin herramienta abierta no hay rojo", m.rendered(m.tracks[0]).removed == nil)
        m.hear(.declick); check("encender desde los audífonos", m.hearing == .declick && m.chain.on.contains(.declick)); m.hearing = nil; m.toggle(.declick)

        // Mismo volumen, con dos compresores muy distintos.
        let e = m.tracks[0].engineID!
        func loud(_ r: Rendered) -> [Float] { zip(r.up, r.down).map { max($0, $1) } }
        m.edit { $0.on = []; $0.curve.points = [CurvePoint(x: -100, y: -100), CurvePoint(x: -40, y: -40), CurvePoint(x: 0, y: -34)]; $0.fet = FET(ratio: "Todos", input: 6, output: 30, attack: 80, release: 60, mix: 100) }
        await ready()
        let plain = loud(m.rendered(m.tracks[0]))
        func exported() -> Data? { let u = dir.appending(path: "salida.wav"); _ = try? m.engine?.export(e, to: u, bits: 32, Work()); return try? Data(contentsOf: u) }
        for model in [DynamicsModel.curve, .fet] {
            m.compare(model); await ready()
            let off = exported()
            m.matchVolume = true; await ready()
            let db = m.matcher.trim[e] ?? 0, gap = Matcher.difference(plain, loud(m.rendered(m.tracks[0]))) - db
            print("mismo volumen, \(model.title): \(db.text()) dB; queda a \(gap.text(2)) dB")
            check("mismo volumen: \(model.title) queda a menos de 0.5 dB", abs(db) > 2 && abs(gap) < 0.5)
            check("mismo volumen no cambia lo exportado", off != nil && exported() == off)
            m.matchVolume = false
        }
        check("al apagarlo no queda compensación", m.matcher.trim[e] == 0)
        m.matchVolume = true; m.compare(.off); check("sin compresor lleva 0 dB al instante", m.matcher.trim[e] == 0)
        m.compare(.curve); check("volver a uno ya oído es inmediato", abs(m.matcher.trim[e] ?? 0) > 2 && !m.matcher.busy); m.matchVolume = false

        let ids = m.tracks.map(\.id)
        m.togglePlay(); await wait(0.1); for id in ids { m.remove(id) }
        check("borrar todos deja la mesa vacía y en silencio", m.count == 0 && !m.head.playing && m.head.time == 0 && !m.dirty && !m.canSave && m.engine?.isPlaying == false)
        m.undo(); m.undo(); check("y Deshacer los devuelve", m.tracks.map(\.id) == ids && m.canSave)
        m.redo(); m.redo(); m.undo(); m.newSession(); check("Nueva vuelve a la mesa vacía", m.count == 0 && m.groups.isEmpty && !m.canUndo && !m.dirty)
        await m.add([urls[0]]).value; check("y se puede volver a agregar", m.count == 1)
    }

    private static func meter(_ check: (String, Bool) -> Void) {
        let l = LevelMeter()
        l.feed(0.5, 0.033); let top = l.db
        l.feed(0, 0.1)
        check("medidor: sube al instante y cae suave", abs(top + 6.02) < 0.01 && abs(l.db - (top - 3)) < 0.01 && !l.over)
        l.feed(1.2, 0.033); l.feed(0, 1)
        check("medidor: avisa y recuerda que pasó de 0 dB", l.over && l.db < 0)

        let pts = [CurvePoint(x: -100, y: -100), CurvePoint(x: -40, y: -30), CurvePoint(x: -18, y: -18), CurvePoint(x: 0, y: -9)]
        var c = Chain(curve: CurveDynamics(points: pts))
        let y = AudioEngine.dynamicsCurve(c, pts.map(\.x))
        check("curva del motor: pasa por sus puntos", zip(y, pts).allSatisfy { abs($0 - $1.y) < 0.05 })
        let x = stride(from: -60.0, through: 0, by: 3).map { $0 }
        for model in [DynamicsModel.optical, .color] {
            c.model = model; c.optical = .factory; c.color = .factory
            let out = AudioEngine.dynamicsCurve(c, x)
            check("curva del motor: \(model.rawValue) comprime arriba", out.last! < -0.5 && zip(out, x).allSatisfy { $0 <= $1 + 0.05 })
        }
    }

    /// Con el motor de verdad. Señal muy baja y volumen de escucha bajo: casi no se oye.
    private static func engine(_ m: DeskModel, _ check: (String, Bool) -> Void) async {
        var c = Chain(on: [.amplify, .equalizer, .ess, .align])
        c.model = .optical; c.optical.type = "3A"; c.color.character = "Cinta"; c.gain = -7; c.eq.bands = [1, 2, 3, 4, 5, 6, 7, 8]
        c.curve.points = (0..<80).map { CurvePoint(x: Double($0) - 100, y: Double($0) - 101) }; c.voices.essFrom = 7000
        var p = AudioEngine.convert(c)
        let x = withUnsafeBytes(of: &p.point_x) { Array($0.bindMemory(to: Double.self)) }, eq = withUnsafeBytes(of: &p.eq_db) { Array($0.bindMemory(to: Double.self)) }
        check("cadena: herramientas, óptico, color, puntos y EQ", p.on == UInt32(PB_AMPLIFY | PB_EQUALIZER | PB_ESS) && p.gain_db == -7 && p.model == Int32(PB_MODEL_OPTICAL)
              && p.optical_type == Int32(PB_OPTICAL_3A) && p.color_character == Int32(PB_TAPE) && p.point_count == 64 && x[0] == -100 && x[62] == -38 && x[63] == -21
              && eq == c.eq.bands && p.ess_from_hz == 7000)
        let names = ["Sopráno 1", "contralto", "TENOR alto", "Bajo 2", "Solista", "soliosta", "piano"]
        check("grupo por nombre", names.map(DeskModel.group) == [1, 2, 3, 4, 0, 0, 5])

        let dir = FileManager.default.temporaryDirectory.appending(path: "pipobox-motor-\(getpid())"); defer { try? FileManager.default.removeItem(at: dir) }
        let urls = [dir.appending(path: "Soprano muda.wav"), dir.appending(path: "Tenor bajito.wav")]
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
            for (k, u) in urls.enumerated() {
                let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 72000)!; b.frameLength = 72000
                for i in 0..<72000 { b.floatChannelData![0][i] = Float(k) * 0.001 * sinf(Float(i) * 0.05) }
                try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b)
            }
        } catch { check("escribe WAV: \(error)", false); return }
        m.message = nil; m.monitorTrim = -120
        await m.add(urls).value
        let ids = m.tracks.compactMap(\.engineID)
        check("agrega WAV al motor, con su grupo", ids.count == 2 && m.tracks.map(\.group) == [1, 3] && m.message == nil && !m.isDemo)
        guard ids.count == 2 else { print(m.message ?? ""); return }
        await waves(m, check)
        m.seek(0); m.togglePlay(); await wait(0.6)
        check("el medidor sale del motor", m.meter.db > LevelMeter.floor)
        check("reproduce y la posición avanza", m.head.playing && m.head.time > 0.2 && (m.engine?.position ?? 0) > 0.2)
        m.togglePlay(); await wait(0.1); let at = m.head.time; await wait(0.2)
        check("pausa", !m.head.playing && m.head.time == at && m.engine?.isPlaying == false)
        m.seek(1.2); check("saltar mueve el motor", abs((m.engine?.position ?? 0) - 1.2) < 0.01)
        m.togglePlay(); await wait(0.7)
        check("al final queda detenido en el final", !m.head.playing && m.head.time == m.duration)
        m.togglePlay(); await wait(0.4)
        check("reproducir de nuevo empieza de cero", m.head.playing && m.head.time > 0.1 && m.head.time < 1); m.togglePlay()

        m.remove(m.tracks[1].id)
        check("borrar lo deja mudo en el motor, sin quitarlo", m.engine?.info(ids[1]) != nil && m.sent[ids[1]]?.audible == false)
        m.undo(); check("deshacer lo vuelve a oír", m.sent[ids[1]]?.audible == true && m.engine?.info(ids[1]) != nil)
        m.update(m.tracks[0].id) { $0.solo = true }
        check("solo calla al resto", m.sent[ids[0]]?.audible == true && m.sent[ids[1]]?.audible == false); m.undo()
        await slowRate(m, dir, check)
        await settle(m)
    }

    /// Las ondas del motor: llegan en segundo plano, siguen a los cambios y coinciden en tiempo.
    private static func waves(_ m: DeskModel, _ check: (String, Bool) -> Void) async {
        check("las ondas del motor llegan", await settle(m))
        let t = m.tracks[1], w = m.wave(t)!, k = t.peaks.rate
        check("tienen las columnas de Peaks", w.data.up.count == t.peaks.up.count && w.data.reduction.count == t.peaks.up.count && w.data.source.rate == k)
        m.selected = Set(m.tracks.map(\.id))
        let before = w.data
        m.edit { $0.gain -= 6 }
        check("mientras llega, se ve la última onda", m.rendered(m.tracks[1]) === before)
        await settle(m)
        check("la onda sigue a la ganancia", abs(Double(w.data.peak / before.peak) - Preview.lin(-6)) < 0.02 && abs(Double((w.data.refUp.max() ?? 0) / (before.refUp.max() ?? 1)) - Preview.lin(-6)) < 0.02)
        let start = w.data
        var swaps = 0, last = start
        for _ in 0..<20 { m.edit("arrastre") { $0.gain -= 0.5 }; await wait(0.016); if w.data !== last { swaps += 1; last = w.data } }
        check("al arrastrar no se calcula cada paso", swaps == 0 && m.renderer.running.isEmpty)
        await settle(m)
        check("queda solo el último resultado", abs(Double(w.data.peak / start.peak) - Preview.lin(-10)) < 0.02)
        m.undo(); m.undo(); await settle(m)
        check("deshacer recalcula la onda", abs(w.data.peak - before.peak) < before.peak * 0.02)
        m.range = TimeSelection(track: t.id, span: 0.5...1); m.silenceRange(in: [t.id]); await settle(m)
        check("Silence en su tiempo", w.data.up[Int(0.6 * k)...Int(0.9 * k)].allSatisfy { $0 < 1e-7 } && w.data.up[Int(0.2 * k)] > 0 && w.data.up[Int(1.2 * k)] > 0 && w.data.refUp[Int(0.7 * k)] > 0)
        m.undo(); await settle(m)

        // Indicador: no aparece en cambios rápidos; aparece si demora y avisa al terminar.
        await wait(2.2)
        m.edit { $0.gain -= 1 }
        check("el indicador no aparece de entrada", !w.slow && m.renderer.activity.text == nil)
        await settle(m); m.undo(); await settle(m)
    }

    /// 22050 Hz: las columnas no son 100 por segundo.
    private static func slowRate(_ m: DeskModel, _ dir: URL, _ check: (String, Bool) -> Void) async {
        let u = dir.appending(path: "Bajo lento.wav")
        do {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!, b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 220500)!
            b.frameLength = 220500
            for i in 0..<220500 { b.floatChannelData![0][i] = (198450..<209475).contains(i) ? 0.5 * sinf(Float(i) * 0.2) : 0 } // de 9 a 9.5 s
            try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b)
        } catch { check("escribe WAV: \(error)", false); return }
        await m.add([u]).value
        await settle(m)
        guard let t = m.tracks.last, t.peaks.rate != 100 else { check("frecuencia 22050", false); return }
        let d = m.rendered(t), loud = { (v: [Float]) in (v.firstIndex { $0 > 0.05 } ?? -1, v.lastIndex { $0 > 0.05 } ?? -1) }
        let a = loud(t.peaks.up), b = loud(d.up)
        check("columnas de 22050 Hz sin corrimiento", t.peaks.up.count == 998 && a == (897, 947))
        print("columnas con señal: original \(a), motor \(b), a \(t.peaks.rate) por segundo")
        check("a 22050 Hz la onda coincide en tiempo", d !== m.rendered(m.tracks[0]) && abs(a.0 - b.0) <= 1 && abs(a.1 - b.1) <= 1)
    }

    // MARK: Archivos de antes

    /// Una cadena tal como la escribía la versión anterior (sin FET, Limit, clics ni filtración).
    private static let oldChain = #"{"autoSilence":false,"color":{"attack":8,"character":"Válvula","gain":2,"mix":100,"ratio":3,"release":160,"saturation":38,"threshold":-16},"curve":{"attack":1,"detAttack":0.5,"detRelease":300,"high":24000,"inGain":0,"joint":true,"lookahead":3,"low":0,"outGain":0,"points":[{"x":-100,"y":-100},{"x":0,"y":0}],"release":500,"rms":false,"splines":false},"eq":{"bands":[0,0,0,0,0,0,0,0],"master":100},"gain":-5,"model":"Óptico","on":["dynamics","align"],"optical":{"gain":3,"reduction":55,"type":"2A"},"silence":{"below":-36,"longerThan":250},"voices":{"align":65,"ess":40,"essFrom":6500,"level":-16,"pops":50}}"#

    private static func older(_ check: (String, Bool) -> Void) {
        let json = JSONDecoder()
        let c = try? json.decode(Chain.self, from: Data(oldChain.utf8))
        check("cadena de antes: conserva lo suyo y completa lo nuevo", c.map { $0.gain == -5 && $0.on == [.dynamics, .align] && $0.model == .optical && $0.optical.reduction == 55 && !$0.optical.limit
              && $0.voices.align == 65 && $0.voices.declick == Voices().declick && $0.fet == FET() } == true)
        check("apagados por defecto", Chain().on.isDisjoint(with: [.declick, .bleed]))
        let file = #"{"silence":[],"amplify":[{"name":"mío","value":-2}],"curve":[],"optical":[{"name":"Mi óptico","value":{"gain":4,"reduction":12,"type":"3A"}}],"color":[],"eq":[],"general":[{"name":"Mío","value":"# + oldChain + #"},{"name":"Voz con FET","value":"# + oldChain + "}]}"
        guard let lib = try? json.decode(PresetLibrary.self, from: Data(file.utf8)) else { check("lee presets de antes", false); return }
        check("presets de antes: no se pierde ninguno", lib.amplify.map(\.name) == ["mío"] && lib.silence.isEmpty && lib.optical.first?.value == Optical(type: "3A", reduction: 12, gain: 4) && lib.general.first?.value == c)
        check("ven los nuevos sin duplicar los suyos", lib.fet.count == 3 && lib.optical.map(\.name) == ["Mi óptico", "Voz firme, Limit"] && lib.general.map(\.name) == ["Mío", "Voz con FET"] && lib.general[1].value == c)
        var mine = lib; mine.fet.removeFirst(); mine.optical.removeLast()
        let again = try? json.decode(PresetLibrary.self, from: JSONEncoder().encode(mine))
        check("lo que borrás de fábrica no vuelve", again?.fet == mine.fet && again?.optical == mine.optical && again?.general == mine.general)
        check("presets de fábrica sin nombres repetidos", { let l = PresetLibrary(); return [l.optical.map(\.name), l.general.map(\.name), l.fet.map(\.name)].allSatisfy { Set($0).count == $0.count } }())
        var f = Chain(); f.model = .fet; f.fet = FET(ratio: "Todos", input: 7, output: 9, attack: 80, release: 20, mix: 60); f.optical.limit = true
        let p = AudioEngine.convert(f)
        check("cadena: FET y Limit", p.model == Int32(PB_MODEL_FET) && p.fet_ratio == Int32(PB_FET_SMASH) && p.fet_input_db == 7 && p.fet_output_db == 9 && p.fet_attack == 80 && p.fet_release == 20 && p.fet_mix == 60 && p.optical_limit == 1)
        let x = [-60.0, -20, -6], y = AudioEngine.dynamicsCurve(f, x)
        check("gráfico del FET", abs(y[0] - x[0]) < 0.01 && y[2] < x[2] - 6)
    }

    /// Quitar clics y filtración, sobre el audio que sale del motor.
    private static func repairs(_ root: URL, _ check: (String, Bool) -> Void) async {
        func tones(_ starts: [Double], _ hz: Float) -> [Float] {
            var v = [Float](repeating: 0, count: 8 * 48000)
            for t in starts { for i in 0..<28800 { let env = min(1, Float(i) / 720, Float(28800 - i) / 2400); for h in 1...5 { v[Int(t * 48000) + i] += 0.2 * env * sinf(Float(i) * hz * Float(h) * 2 * .pi / 48000) / Float(h) } } }
            return v
        }
        let voice = tones([0.3, 2.3, 4.3, 6.3], 190), other = tones([1.3, 3.4, 5.2, 7.2], 263)
        var mic = voice
        for i in 480..<mic.count { mic[i] += 0.2 * other[i - 480] }
        let clicks = [0.11, 1.05, 3.01, 4.02, 6.11].map { Int($0 * 48000) }
        for i in clicks { mic[i] += 0.5 }
        let urls = ["Micro", "Se cuela"].map { root.appending(path: $0 + ".wav") }
        do { try write(urls[0], mic); try write(urls[1], other) } catch { check("escribe WAV: \(error)", false); return }
        let m = DeskModel(); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        await m.add(urls).value
        guard m.count == 2, m.engine != nil, let e = m.tracks[0].engineID else { check("carga: \(m.message ?? "")", false); return }
        func now(_ model: DeskModel = m) async -> [Float] {
            await model.settled(); try? await Task.sleep(for: .milliseconds(60))
            let u = root.appending(path: "arreglado.wav")
            _ = try? model.engine!.export(model.tracks[0].engineID!, to: u, bits: 32, Work())
            return read(u).samples
        }
        /// Energía de lo colado en un tramo donde la voz calla.
        func leak(_ v: [Float]) -> Double { v[Int(1.4 * 48000)..<Int(1.8 * 48000)].reduce(0) { $0 + Double($1) * Double($1) } }
        m.selected = [m.tracks[0].id]; m.edit { $0.on = [] }
        var x = await now(); check("sin arreglos, el original", x == mic)
        m.edit { $0.on = [.declick] }; x = await now()
        check("quitar clics: repara y cuenta", clicks.allSatisfy { abs(x[$0] - mic[$0] + 0.5) < 0.1 } && m.repaired[e]?.clicks == 5 && m.results(.declick).count == 1)
        m.edit { $0.on = [.bleed] }; x = await now()
        check("filtración sin elegir canal: no hace nada", x == mic && m.repaired[e] == nil)
        m.setBleed(m.tracks[1].id); x = await now()
        let down = m.repaired[e]?.removed ?? 0
        check("quitar filtración: baja en las pausas y lo informa", 10 * log10(leak(mic) / leak(x)) > 8 && down > 8 && m.results(.bleed).count == 1)
        m.undo(); x = await now(); check("deshacer el canal vuelve al original", x == mic && m.bleedFrom == -1)
        m.redo(); m.update(m.tracks[0].id) { $0.oldAlign = true }; m.setGuide(m.tracks[1].id); m.edit { $0.on = [.declick, .bleed, .align]; $0.voices.align = 40 }; x = await now()
        check("los tres juntos", x != mic && x.count == mic.count && (m.repaired[e]?.clicks ?? 0) >= 5 && (m.repaired[e]?.removed ?? 0) > 5 && m.renderer.aligned.contains(e))
        m.edit { $0.on = [.declick, .bleed] }; x = await now(); check("sin alinear, la onda compara con el original", !m.renderer.aligned.contains(e))
        for v in stride(from: 90.0, through: 40, by: -10) { m.edit("arrastre") { $0.voices.bleed = v }; await wait(0.02) }
        await wait(0.45); m.edit { $0.voices.bleed = 100 }; let last = await now()
        check("queda el último estado pedido", m.aligner.applied[e]?.bleedAmount == 100 && m.aligner.running.isEmpty)
        m.message = nil; m.remove(m.tracks[1].id); x = await now()
        check("canal que se cuela borrado: avisa y quedan los clics", m.message?.contains("se colaba") == true && leak(x) > 0.5 * leak(mic) && m.repaired[e]?.clicks == 5 && m.results(.bleed).isEmpty)
        m.undo(); x = await now(); check("al volver, se quita de nuevo", x == last)

        let file = root.appending(path: "Arreglos.pipobox")
        check("guardar en versión 2", m.save(to: file) && (try? SessionFile.read(file))?.bleed == 1)
        let n = DeskModel(); n.monitorTrim = -120; n.ask = { .discard }
        defer { n.shutdown() }
        var opened = await n.open(file); var y = await now(n)
        check("al abrir quedan puestos", opened && n.bleedFrom == n.tracks[1].id && y == last && !n.dirty)

        // Una sesión como las de antes: versión 1 y sin ningún campo nuevo.
        guard var doc = try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], var tracks = doc["tracks"] as? [[String: Any]],
              let chain = try? JSONSerialization.jsonObject(with: Data(oldChain.utf8)) else { check("arma la sesión vieja", false); return }
        for i in tracks.indices { tracks[i]["chain"] = chain }
        doc["tracks"] = tracks; doc["version"] = 1; doc["bleed"] = nil
        let v1 = root.appending(path: "Vieja.pipobox")
        try? JSONSerialization.data(withJSONObject: doc).write(to: v1)
        n.message = nil; opened = await n.open(v1); y = await now(n)
        check("una sesión versión 1 abre entera", opened && n.count == 2 && n.message == nil && n.bleedFrom == -1 && n.tracks.allSatisfy { $0.chain.gain == -5 && $0.chain.voices.align == 65 && $0.chain.fet == FET() })
    }

    // MARK: Exportar, alinear, respiraciones y sesión

    static func write(_ u: URL, _ samples: [Float], _ rate: Double = 48000) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b)
    }
    static func read(_ u: URL) -> (samples: [Float], rate: Double, bits: Int) {
        guard let f = try? AVAudioFile(forReading: u), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 65536) else { return ([], 0, 0) }
        var all: [Float] = []
        while f.framePosition < f.length { // una sola lectura puede quedarse corta
            guard (try? f.read(into: b)) != nil, b.frameLength > 0 else { break }
            all += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
        }
        return (all, f.fileFormat.sampleRate, Int(f.fileFormat.streamDescription.pointee.mBitsPerChannel))
    }
    /// Sílabas de tono que empiezan en `at`; `shift` las atrasa de a una.
    private static func syllables(_ shift: (Int) -> Double) -> [Float] {
        var x = [Float](repeating: 0, count: 48000 * 6)
        for i in 0..<9 {
            let a = Int((0.4 + 0.6 * Double(i) + shift(i)) * 48000), n = Int((0.22 + 0.02 * Double(i % 4)) * 48000), hz = 150 + 35 * Double(i)
            for k in 0..<n {
                let t = Double(k) / 48000, env = min(1, t / 0.02, Double(n - k) / 48000 / 0.04)
                x[a + k] = Float(0.2 * env * (1...6).reduce(0) { $0 + sin(2 * .pi * hz * Double($1) * t) / Double($1) })
            }
        }
        return x
    }
    /// Frases con una respiración antes de cada una, como en las pruebas del motor.
    static func breathing() -> [Float] {
        let rate = 48000.0
        var seed: UInt32 = 11
        func white() -> Double { seed = seed &* 1664525 &+ 1013904223; return Double(seed) / 2147483648 - 1 }
        var v = (0..<Int(20 * rate)).map { _ in Float(0.0004 * white()) }
        for i in 0..<6 {
            let t = 0.3 + 3.2 * Double(i), length = 0.25 + 0.05 * Double(i), a = Int(t * rate), n = Int(length * rate)
            let cl = 1 - exp(-2 * .pi * 3500 / rate), ch = 1 - exp(-2 * .pi * 500 / rate)
            var l1 = 0.0, l2 = 0.0, s1 = 0.0, s2 = 0.0
            for k in 0..<n {
                let s = Double(k) / rate, env = min(1, s / 0.04, (length - s) / 0.04)
                l1 += cl * (white() - l1); l2 += cl * (l1 - l2); s1 += ch * (l2 - s1); let y = l2 - s1; s2 += ch * (y - s2)
                v[a + k] += Float(0.06 * env * (y - s2))
            }
            let start = Int((t + length + 0.12) * rate)
            for k in 0..<Int(0.9 * rate) {
                let s = Double(k) / rate, env = min(1, s / 0.02, (0.9 - s) / 0.04), hz = 180 + 30 * Double(i)
                v[start + k] += Float(0.18 * env * (1...10).reduce(0) { $0 + sin(2 * .pi * hz * Double($1) * s) / Double($1) })
            }
        }
        return v
    }

    private static func files(_ check: (String, Bool) -> Void) async {
        check("nombres: caracteres inválidos", ExportNames.clean(" ../a/b:c\n ") == "-a-b-c" && ExportNames.clean("  ") == "Canal" && ExportNames.clean(String(repeating: "ñ", count: 300)).utf8.count <= 200)
        check("nombres repetidos sin mirar mayúsculas", ExportNames.unique(["Voz", "voz", "VOZ 2", "Voz"]) == ["Voz", "voz 2", "VOZ 2 2", "Voz 3"]
              && ExportNames.unique(["Voz"], taken: ["VOZ", "voz 2"]) == ["Voz 3"])
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: "pipobox-archivos-\(getpid())"), dir = root.appending(path: "audios")
        defer { try? fm.removeItem(at: root) }
        let lead = syllables { _ in 0 }, dub = syllables { [0.05, -0.04, 0.06][$0 % 3] }, lead2 = syllables { [-0.05, 0.06, -0.03][$0 % 3] }
        let urls = ["Guia", "Doble", "Otra guia", "Respira"].map { dir.appending(path: $0 + ".wav") }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (u, x) in zip(urls, [lead, dub, lead2, breathing()]) { try write(u, x) }
        } catch { check("escribe WAV: \(error)", false); return }
        let m = DeskModel(); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        await m.add(urls).value
        guard m.count == 4 else { check("carga: \(m.message ?? "")", false); return }
        check("proyecto nuevo con audios queda sin guardar", m.dirty)
        m.selected = Set(m.tracks.map(\.id)); m.edit { $0.on = [] }

        // Exportar
        let out = root.appending(path: "salida", directoryHint: .isDirectory)
        @MainActor func export(_ bits: Int, keepBoth: Bool = false, to folder: URL = out) async -> Export {
            m.startExport(); let e = m.export!
            e.bits = bits; e.setFolder(folder)
            await e.start(keepBoth: keepBoth)?.value
            m.export = nil
            return e
        }
        m.update(m.tracks[1].id) { $0.name = "guia" }
        var e = await export(32)
        var names = e.written.map(\.lastPathComponent).sorted()
        check("exporta y nombra los repetidos", names == ["Guia.wav", "Otra guia.wav", "Respira.wav", "guia 2.wav"] && e.clipped.isEmpty)
        let back = read(out.appending(path: "guia 2.wav"))
        check("releído: 32 flotante, 48 kHz, mismas muestras", back.bits == 32 && back.rate == 48000 && back.samples == dub)
        for bits in [16, 24] {
            e = await export(bits)
            let r = read(out.appending(path: "Guia.wav"))
            check("\(bits) bits reemplaza y se relee", e.written.count == 4 && r.bits == bits && r.samples.count == lead.count && zip(r.samples, lead).allSatisfy { abs($0 - $1) < 1e-3 })
        }
        m.startExport(); m.export!.setFolder(out); m.export!.request()
        check("avisa que ya existen", m.export!.clash == 4 && m.export!.phase == .setup); m.export = nil
        e = await export(24, keepBoth: true)
        names = e.written.map(\.lastPathComponent).sorted()
        check("conservar ambos numera sin pisar", names == ["Guia 3.wav", "Otra guia 2.wav", "Respira 2.wav", "guia 4.wav"])
        m.startExport(); m.export!.setFolder(dir)
        check("en la carpeta de los originales propone PipoBox", m.export!.proposed && m.export!.folder?.lastPathComponent == "PipoBox"); m.export = nil

        m.selected = [m.tracks[0].id]; m.edit { $0.on = [.amplify]; $0.gain = 20 }
        e = await export(24, to: root.appending(path: "saturado"))
        check("saturación avisada con sus dB", e.clipped.count == 1 && e.clipped[0].name == "Guia" && e.clipped[0].db > 0.5)
        e = await export(32, to: root.appending(path: "flotante"))
        check("en 32 flotante no satura", e.clipped.isEmpty && e.written.count == 4)
        m.undo()

        let none = root.appending(path: "cancelada")
        m.startExport(); var c = m.export!; c.setFolder(none)
        var task = c.start(keepBoth: false)
        check("mientras exporta no se edita", { let g = m.tracks[0].chain.gain; m.edit { $0.gain -= 3 }; m.undo(); return m.tracks[0].chain.gain == g }())
        c.cancel(); await task?.value; m.export = nil
        check("cancelar no deja restos", c.cancelled && c.written.isEmpty && !fm.fileExists(atPath: none.path))
        let big = root.appending(path: "a-medias")
        try? fm.createDirectory(at: big, withIntermediateDirectories: true)
        m.startExport(); c = m.export!; c.setFolder(big); task = c.start(keepBoth: false)
        await wait(0.07); c.cancel(); await task?.value; m.export = nil
        let left = (try? fm.contentsOfDirectory(atPath: big.path)) ?? []
        check("cancelar en curso: solo archivos completos", Set(left) == Set(c.written.map(\.lastPathComponent)) && left.allSatisfy { read(big.appending(path: $0)).samples.count >= 6 * 48000 })
        print("cancelada en curso: quedaron \(left.count) completos")

        await align(m, root, dub, check)
        await repairs(root, check)
        await breaths(m, check)
        await session(m, root, dir, check)
    }

    /// Lo que suena de verdad: se exporta el canal sin herramientas y se compara.
    private static func align(_ m: DeskModel, _ root: URL, _ dub: [Float], _ check: (String, Bool) -> Void) async {
        let id = m.tracks[1].id, engine = m.engine!, e = m.tracks[1].engineID!
        func now() async -> [Float] {
            await m.settled(); let u = root.appending(path: "ahora.wav")
            _ = try? engine.export(e, to: u, bits: 32, Work())
            return read(u).samples
        }
        check("guía inicial: el primer canal", m.guide == m.tracks[0].id)
        m.selected = [id]; m.change { for i in $0.indices { $0[i].oldAlign = true } } // la alineación de antes, la de las sesiones viejas
        m.edit { $0.on = [.align]; $0.voices.align = 100 }
        let first = await now()
        check("alinear cambia el audio, mismo largo", first.count == dub.count && first != dub && m.renderer.aligned.contains(e))
        await settle(m)
        let wave = m.rendered(m.tracks[1]), k = wave.source.rate
        check("la onda se redibuja alineada", zip(wave.up, wave.source.up).contains { abs($0 - $1) > 0.02 } && wave.refUp[Int(0.5 * k)] == wave.up[Int(0.5 * k)])
        m.undo(); var x = await now(); check("deshacer vuelve al original exacto", x == dub && !m.renderer.aligned.contains(e))
        m.redo(); x = await now(); check("rehacer alinea igual", x == first)
        m.setGuide(m.tracks[2].id); let second = await now()
        check("cambiar de guía", second != first && second != dub)
        m.undo(); x = await now(); check("deshacer el cambio de guía", m.guide == m.tracks[0].id && x == first)
        for p in stride(from: 90.0, through: 40, by: -10) { m.edit("arrastre") { $0.voices.align = p }; await wait(0.02) }
        m.edit { $0.voices.align = 100 }; await wait(0.45); m.edit { $0.voices.align = 30 }
        let last = await now()
        check("queda el último estado pedido", m.aligner.applied[e]?.amount == 30 && last != first && last != dub && m.aligner.running.isEmpty)
        m.setGuide(id); x = await now(); check("la guía no se alinea a sí misma", x == dub)
        m.setGuide(m.tracks[0].id); _ = await now()
        m.message = nil; m.remove(m.tracks[0].id); x = await now()
        check("guía borrada: sin alinear y avisa", x == dub && m.message?.contains("guía") == true)
        m.undo(); x = await now(); check("al volver la guía, alinea", x == last)
        m.edit { $0 = Chain(on: []) }; x = await now(); check("un preset sin alinear vuelve al original", x == dub)
    }

    private static func breaths(_ m: DeskModel, _ check: (String, Bool) -> Void) async {
        m.workspace = .classic; m.openTool = .silence; m.silenceTab = .breaths; m.selected = [m.tracks[3].id]; m.message = nil
        await m.analyze(.breath)?.value
        check("respiraciones reales: las 6", m.plan(.breath).new == 6 && !m.foundNone)
        m.update(m.tracks[3].id) { $0.oldAlign = true }
        m.edit { $0.on = [.align]; $0.voices.align = 80 }
        check("al alinear se borra el análisis y se avisa", m.stale && m.plan(.breath).channels == 0)
        await m.settled(); m.undo(); await m.settled()
        await m.analyze(.breath)?.value
        m.apply(.breath)
        check("aplicar las 6, a −12 dB", m.tracks[3].edits.count == 6 && m.tracks[3].edits.allSatisfy { $0.kind == .breath && $0.shape.depth == -12 && !$0.touched } && !m.stale && m.plan(.breath).channels == 0); m.undo()
        check("un solo deshacer", m.tracks[3].edits.isEmpty)
        m.selected = [m.tracks[0].id]; await m.analyze(.breath)?.value
        check("sin respiraciones lo dice", m.plan(.breath).new == 0 && m.plan(.breath).channels == 1 && m.foundNone && m.message == nil)
    }

    private static func session(_ m: DeskModel, _ root: URL, _ dir: URL, _ check: (String, Bool) -> Void) async {
        let fm = FileManager.default, file = root.appending(path: "Coro.pipobox")
        m.update(m.tracks[1].id) { $0.oldAlign = true }
        m.selected = [m.tracks[1].id]; m.edit { $0.on = [.align, .amplify]; $0.gain = -5; $0.voices.align = 70 }
        m.update(m.tracks[0].id) { $0.mute = true; $0.edits = [Edit(id: 1, kind: .manual, shape: .init(start: 1, end: 1.5, fadeOut: 10, fadeIn: 10, depth: -80)), Edit(id: 2, kind: .breath, shape: .init(start: 2, end: 2.25, fadeOut: 20, fadeIn: 20, depth: -12), on: false, touched: true)] }
        m.update(m.tracks[2].id) { $0.solo = true }
        m.addGroup("Solistas", moving: [m.tracks[3].id]); m.setGuide(m.tracks[2].id); m.zoom(by: 2); m.setOffset(1)
        check("guardar", m.save(to: file) && !m.dirty && m.title == "Coro")
        m.seek(2); m.zoom(by: 2); m.togglePlay(); await wait(0.1); m.togglePlay()
        check("reproducir, mover y zoom no ensucian", !m.dirty)
        m.edit { $0.gain -= 1 }; check("un cambio sí", m.dirty && m.title.hasSuffix("•")); m.undo(); check("deshacerlo lo limpia", !m.dirty)
        guard let a = try? SessionFile.read(file) else { check("lee la sesión", false); return }
        check("rutas absoluta y relativa", a.tracks[0].path == urlPath(dir, "Guia") && a.tracks[0].relative == "audios/Guia.wav" && a.version == 5 && a.tracks[0].edits?.count == 2 && a.tracks[0].cuts == nil)

        let n = DeskModel(); n.monitorTrim = -120; n.ask = { .discard }
        defer { n.shutdown() }
        let opened = await n.open(file)
        await n.settled()
        check("abrir", opened && n.count == 4 && !n.dirty && n.message == nil && n.guideName == nil && n.guide == n.tracks[2].id && n.groups == m.groups)
        check("queda alineado al abrir", n.aligner.applied[n.tracks[1].engineID!]?.amount == 70)
        let copy = root.appending(path: "Coro 2.pipobox")
        let saved = n.save(to: copy), b = try? SessionFile.read(copy)
        check("ida y vuelta idéntica", saved && b?.tracks == a.tracks && b?.groups == a.groups && b?.guide == a.guide && b?.zoom == a.zoom && b?.offset == a.offset && b?.layout == a.layout)

        // Un audio que falta: se abre el resto y se conserva en el archivo.
        let away = root.appending(path: "otra", directoryHint: .isDirectory)
        try? fm.createDirectory(at: away, withIntermediateDirectories: true)
        try? fm.moveItem(at: dir.appending(path: "Otra guia.wav"), to: away.appending(path: "Otra guia.wav"))
        _ = await n.open(file)
        check("audio que falta: abre el resto y lo dice", n.count == 3 && n.missing.count == 1 && n.askMissing && n.missingText.contains("Otra guia.wav") && !n.dirty)
        let kept = n.save(to: copy), k = try? SessionFile.read(copy)
        check("guardar sin encontrarlo lo conserva", kept && k?.tracks == a.tracks && k?.guide == a.guide)
        await n.locate(in: away)
        check("buscar la carpeta lo recupera en su lugar", n.count == 4 && n.missing.isEmpty && n.tracks[2].name == a.tracks[2].name && n.guide == n.tracks[2].id && n.dirty)

        // Archivos que no sirven: ni el archivo ni la mesa cambian.
        for (text, word) in [("{\"version\": 1, \"tracks\":", "dañado"), ("{\"version\": 99}", "más nueva")] {
            let bad = root.appending(path: "mala.pipobox"), before = n.tracks.map(\.name)
            try? text.write(to: bad, atomically: true, encoding: .utf8)
            n.message = nil
            let ok = await n.open(bad)
            check("archivo de sesión \(word): mensaje y nada cambia", !ok && n.message?.contains(word) == true && n.tracks.map(\.name) == before && (try? String(contentsOf: bad, encoding: .utf8)) == text)
        }
        n.ask = { .cancel }; n.newSession(); check("cancelar no descarta", n.count == 4 && n.dirty)
        n.ask = { .discard }; n.newSession(); check("sesión nueva: mesa vacía", !n.isDemo && n.count == 0 && n.groups.isEmpty && !n.dirty && !n.canUndo && !n.canSave)
    }
    private static func urlPath(_ dir: URL, _ name: String) -> String { dir.appending(path: name + ".wav").standardizedFileURL.path }

    /// `--sesion <carpeta>`: abre sus WAV (solo lectura), reproduce 2 s sin sonido y cuenta los grupos.
    static func wavs(_ folder: String) -> [URL] {
        let found = FileManager.default.enumerator(at: URL(filePath: folder), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let all = found?.allObjects.compactMap { $0 as? URL } ?? [] // también en subcarpetas (Cubase los deja en Audio/)
        return all.filter { $0.pathExtension.lowercased() == "wav" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func session(_ m: DeskModel, _ folder: String?) async {
        func end(_ error: String?) -> Never { if let error { print("MAL  ", error) }; m.shutdown(); fflush(stdout); exit(error == nil ? 0 : 1) }
        let urls = folder.map(wavs) ?? []
        guard !urls.isEmpty else { end("no hay WAV en la carpeta") }
        m.monitorTrim = -120
        var t = Date()
        await m.add(urls).value
        print(String(format: "cargó %d de %d en %.1f s", m.isDemo ? 0 : m.count, urls.count, Date().timeIntervalSince(t)))
        guard !m.isDemo, m.count == urls.count else { end(m.message ?? "faltan canales") }
        t = Date(); m.togglePlay()
        while m.head.time < 2, Date().timeIntervalSince(t) < 5 { await wait(0.02) }
        print(String(format: "posición %.2f s en %.2f s de reloj", m.head.time, Date().timeIntervalSince(t)))
        guard m.head.time >= 2 else { end(m.message ?? "la posición no avanza") }
        func ready(_ name: String, _ change: () async -> Void) async {
            await wait(0.3)
            let old = m.tracks.map { m.rendered($0) }, watch = Stall(), from = Date()
            await change()
            let ok = await settle(m, 90), seconds = Date().timeIntervalSince(from)
            await wait(0.3) // que el último dibujo también cuente
            let block = watch.stop(), fresh = zip(old, m.tracks).filter { $0 !== m.rendered($1) }.count
            print(String(format: "%@: %d de %d ondas nuevas en %.2f s; hilo principal bloqueado %.0f ms como máximo", name, fresh, m.count, seconds, block * 1000))
            if !ok || fresh != m.count { print("MAL   no quedaron todas listas"); failed = true }
            if block > 0.05 { print("MAL   el hilo principal se bloqueó más de 50 ms"); failed = true }
        }
        var failed = false
        print(await settle(m, 90) ? "ondas iniciales listas" : "MAL   las ondas iniciales no terminaron")
        m.selected = Set(m.tracks.map(\.id))
        await ready("un cambio sonando") { m.edit { $0.gain -= 1 } }
        m.togglePlay()
        await ready("un cambio en pausa") { m.edit { $0.gain -= 1 } }
        await ready("arrastrar 1 s") { for _ in 0..<60 { m.edit("arrastre") { $0.gain -= 0.1 }; await wait(0.016) } }
        await ready("con Igualar niveles") { m.edit { $0.on.insert(.levels) } }
        print("cortes de audio: \(m.engine?.dropouts ?? -1)")
        await silenceStall(m, &failed)
        await exportAll(m, urls, CommandLine.arguments, &failed)
        await alignSopranos(m, &failed)
        for g in m.groups { print("\(g.name): \(m.members(g.id).count)") }
        if failed { end("ver arriba") }
        end(nil)
    }

    /// Con `--exportar <carpeta>`: exporta todos, compara con los originales y borra solo lo que creó.
    private static func exportAll(_ m: DeskModel, _ originals: [URL], _ args: [String], _ failed: inout Bool) async {
        guard let i = args.firstIndex(of: "--exportar"), args.indices.contains(i + 1) else { return }
        let folder = URL(filePath: args[i + 1], directoryHint: .isDirectory)
        // Primero se cancela a mitad de camino: solo pueden quedar archivos completos.
        m.startExport()
        if let c = m.export {
            c.setFolder(folder)
            let task = c.start(keepBoth: true)
            while c.total < 0.2, c.phase == .running { await wait(0.02) }
            let from = Date(); c.cancel(); await task?.value; m.export = nil
            let there = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []), mine = Set(c.written.map(\.lastPathComponent))
            print(String(format: "cancelar a mitad: paró en %.2f s, %d completos, %d sobrantes", Date().timeIntervalSince(from), mine.count, there.subtracting(mine).count))
            if !there.subtracting(mine).isEmpty { failed = true; print("MAL   quedaron restos") }
            for u in c.written { try? FileManager.default.removeItem(at: u) }
        }
        let t = Date()
        m.startExport()
        guard let e = m.export else { failed = true; return }
        e.setFolder(folder)
        await e.start(keepBoth: true)?.value
        m.export = nil
        let seconds = Date().timeIntervalSince(t)
        func shape(_ u: URL) -> String { (try? AVAudioFile(forReading: u)).map { "\($0.length) \($0.fileFormat.sampleRate) \($0.fileFormat.channelCount)" } ?? "?" }
        let same = e.written.filter { w in originals.contains { $0.deletingPathExtension().lastPathComponent == w.deletingPathExtension().lastPathComponent && shape($0) == shape(w) } }.count
        print(String(format: "exportó %d de %d en %.1f s; %d con la duración, frecuencia y canales del original; saturaron %d", e.written.count, originals.count, seconds, same, e.clipped.count))
        for c in e.clipped { print(String(format: "  saturó %@: +%.2f dB", c.name, c.db)) }
        if same != originals.count { failed = true; print("MAL   la exportación no coincide") }
        for u in e.written { try? FileManager.default.removeItem(at: u) }
    }
    /// Alinear por frases: todos contra la primera soprano, midiendo el hilo principal; una edición suelta y vuelta.
    private static func alignSopranos(_ m: DeskModel, _ failed: inout Bool) async {
        guard let lead = m.tracks.first(where: { $0.name.uppercased().contains("SOPR") }) else { print("sin sopranos para alinear"); return }
        m.selected = Set(m.tracks.map(\.id)); m.setGuide(lead.id); m.message = nil
        m.workspace = .voices; m.openTool = .align
        await m.settled(); _ = await settle(m, 90)
        func analyze(_ label: String) async {
            let watch = Stall(), t = Date()
            await m.analyzeAlign()?.value
            await m.settled()
            let seconds = Date().timeIntervalSince(t)
            await settle(m, 90)
            let block = watch.stop()
            let done = m.tracks.filter { $0.phrasing != nil && m.target($0) != nil }, n = m.alignCounts(done)
            print(String(format: "%@: %d canales en %.1f s; %@; %d menores; «Revisar» pide %d; hilo principal bloqueado %.0f ms", label, done.count, seconds, m.alignSummary(of: done), n.minor, m.pendingList(Set(done.map(\.id))).count, block * 1000))
            if done.count < m.count - m.guideSet.count { failed = true; print("MAL  ", m.message ?? "no analizó todos") }
            if block > 0.06 { failed = true; print("MAL   el hilo principal se bloqueó más de 60 ms al acomodar") }
        }
        await analyze("una guía, \(lead.name)")
        await m.suggestGuides().value
        let proposed = m.align_.suggestion ?? [:]
        for g in m.groups { if let id = proposed[g.id], let t = m.tracks.first(where: { $0.id == id }) { print("guía sugerida de \(g.name): \(t.name)") } }
        m.setGroupGuides(proposed.mapValues { $0 }); m.selected = Set(m.tracks.map(\.id))
        await analyze("guías por grupo")
        let done = m.tracks.filter { $0.phrasing != nil && m.target($0) != nil }
        // Una frase movida: cuánto tarda en estar en el motor y dibujada la onda del canal visible.
        m.selected = [done[0].id]; m.layout = .one
        await m.settled(); _ = await settle(m, 90)
        var times: [Double] = [], audio: [Double] = []
        let e = done[0].engineID!
        for q in done[0].phrasing!.own.dropFirst(2).prefix(12) {
            let from = Date()
            m.movePhrase(.init(track: done[0].id, phrase: q.id), by: -0.02, push: true)
            while !m.arranger.idle { try? await Task.sleep(for: .milliseconds(1)) }
            audio.append(Date().timeIntervalSince(from) * 1000)
            let w = m.renderer.wave(e, done[0].peaks)
            while w.drawn != w.version { try? await Task.sleep(for: .milliseconds(1)) }
            times.append(Date().timeIntervalSince(from) * 1000)
            _ = await settle(m, 30)
        }
        times.sort(); audio.sort()
        if !times.isEmpty { print(String(format: "mover una frase: audio completo mediana %.0f, peor %.0f ms; con la onda mediana %.0f, peor %.0f ms (%d veces)", audio[audio.count / 2], audio.last!, times[times.count / 2], times.last!, times.count)) }
        // Cancelar a mitad de camino no cambia nada.
        m.selected = Set(m.tracks.map(\.id))
        let before = m.tracks.map(\.phrasing), from = Date()
        let task = m.analyzeAlign()
        while (m.align_.job?.done ?? 0) < 3, m.align_.job != nil { try? await Task.sleep(for: .milliseconds(5)) }
        let c = Date(); m.cancelAnalysis(); await task?.value
        print(String(format: "cancelar el análisis a mitad: paró en %.2f s (llevaba %.1f s); %@", Date().timeIntervalSince(c), c.timeIntervalSince(from), m.tracks.map(\.phrasing) == before ? "nada cambió" : "MAL cambió"))
        if m.tracks.map(\.phrasing) != before { failed = true }
        await m.settled(); _ = await settle(m, 90)
    }
    /// Silencio en todos los canales: analizar, arrastrar el umbral, aplicar y corregir, midiendo el hilo principal.
    private static func silenceStall(_ m: DeskModel, _ failed: inout Bool) async {
        m.workspace = .classic; m.openTool = .silence; m.silenceTab = .silences; m.selected = Set(m.tracks.map(\.id))
        func timed(_ name: String, _ work: () async -> Void) async {
            await wait(0.3)
            let watch = Stall(), from = Date()
            await work()
            let ok = await settle(m, 90), seconds = Date().timeIntervalSince(from)
            await wait(0.3)
            let block = watch.stop()
            print(String(format: "%@: %.2f s; hilo principal bloqueado %.0f ms como máximo", name, seconds, block * 1000))
            if !ok { failed = true; print("MAL   no terminaron las ondas") }
            if block > 0.05 { failed = true; print("MAL   el hilo principal se bloqueó más de 50 ms") }
        }
        await timed("analizar silencios") { m.analyze(.auto) }
        print("propuestas: \(m.plan(.auto).new)")
        await timed("arrastrar el umbral 1 s") { for i in 0..<60 { m.tune(\Chain.silence.below) { $0.silence.below = -36 - Double(i % 20) }; await wait(0.016) } }
        await timed("arrastrar el fundido 1 s") { for i in 0..<60 { m.tune(\Chain.silence.fadeIn) { $0.silence.fadeIn = Double(10 + i) }; await wait(0.016) } }
        await timed("aplicar") { m.apply(.auto) }
        print("ediciones: \(m.tracks.reduce(0) { $0 + $1.edits.count })")
        if let e = m.listed(m.tracks[0]).first {
            m.choose(e.id, in: m.tracks[0].id)
            await timed("arrastrar una edición 1 s") { for i in 0..<60 { m.reshape([e.id], "arrastre") { $0.depth = -Double(i % 40) }; await wait(0.016) } }
        }
        await timed("oír propuesta y arrastrar") { m.tune { $0.silence.below = -30 }; m.audition = true; for i in 0..<30 { m.tune(\Chain.silence.below) { $0.silence.below = -30 - Double(i % 10) }; await wait(0.016) } }
        m.audition = false
        await timed("borrar todas") { m.deleteKind(.auto) }
    }
}

/// Mide la mayor demora del hilo principal en atender un aviso enviado desde otro hilo.
final class Stall: @unchecked Sendable {
    private let lock = NSLock()
    private var worst = 0.0, running = true
    init() {
        Thread.detachNewThread { [self] in
            Thread.current.qualityOfService = .userInteractive
            while lock.withLock({ running }) {
                let t = CACurrentMediaTime(), seen = DispatchSemaphore(value: 0)
                // La hora se toma en el hilo principal: así no cuenta lo que tarda en despertar este hilo.
                DispatchQueue.main.async { [self] in
                    let d = CACurrentMediaTime() - t
                    lock.withLock { if running { worst = max(worst, d) } }
                    seen.signal()
                }
                seen.wait()
                usleep(2000)
            }
        }
    }
    func stop() -> Double { lock.withLock { running = false; return worst } }
}
