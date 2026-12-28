import AppKit
import AVFoundation
import CPipoBox

/// Fase 9: la Edición como único concepto de la herramienta Silencio.
extension SelfTest {
    static func editing(_ check: (String, Bool) -> Void) async {
        plans(check)
        desk(check)
        many(check)
        mouse(check)
        await around(check)
        await audio(check)
    }

    private static func shape(_ a: Double, _ b: Double, _ depth: Double = -80, fade: Double = 10) -> Edit.Shape { .init(start: a, end: b, fadeOut: fade, fadeIn: fade, depth: depth) }

    private static func plans(_ check: (String, Bool) -> Void) {
        do {
            func e(_ k: Edit.Kind, _ a: Double, _ b: Double, _ d: Double, on: Bool = true) -> Edit { Edit(id: 0, kind: k, shape: shape(a, b, d, fade: 40), on: on) }
            let list = [e(.auto, 1, 1.4, -80), e(.breath, 1.43, 1.6, -12), e(.auto, 1.61, 2, -80)], b = EditPlan.bridges(list)
            check("respiración pegada a silencios: puentes a −12 dB", b.count == 2 && b.allSatisfy { $0.depth == -12 } && b[0].start < 1.4 && b[0].end > 1.43)
            check("sin puente: lejos, apagada o entre dos silencios", EditPlan.bridges([list[0], e(.breath, 1.6, 1.8, -12)]).isEmpty && EditPlan.bridges([list[0], e(.breath, 1.43, 1.6, -12, on: false)]).isEmpty && EditPlan.bridges([list[0], e(.auto, 1.43, 1.6, -80)]).isEmpty)
        }
        let found = [Breath(id: 0, span: 1...1.07, clarity: 0.9, level: -30), Breath(id: 1, span: 2...2.5, clarity: 0.9, level: -30),
                     Breath(id: 2, span: 3...4.2, clarity: 0.9, level: -30), Breath(id: 3, span: 5...5.4, clarity: 0.3, level: -30), Breath(id: 4, span: 6...6.4, clarity: 0.9, level: -55)]
        func at(_ r: BreathRule) -> [Double] { EditPlan.breaths(found, duration: 10, rule: r).map(\.at) }
        check("de fábrica: 80 a 900 ms y claras", at(BreathRule()) == [2, 6])
        var r = BreathRule(); r.minLength = 60; r.maxLength = 1500
        check("rango de duración", at(r) == [1, 2, 3, 6])
        r = BreathRule(); r.minLevel = -40
        check("nivel mínimo", at(r) == [2])
        r = BreathRule(); r.maxLevel = -40
        check("nivel máximo", at(r) == [6])
        r = BreathRule(); r.sensitivity = 80
        check("sensibilidad", at(r) == [2, 5, 6])
        r = BreathRule(); r.before = 100; r.after = 50
        var one = EditPlan.breaths([found[1]], duration: 10, rule: r)[0].shape
        check("margen positivo recorta", abs(one.start - 2.05) < 1e-9 && abs(one.end - 2.4) < 1e-9)
        r.before = -100; r.after = -50; one = EditPlan.breaths([found[1]], duration: 10, rule: r)[0].shape
        check("margen negativo agranda", abs(one.start - 1.95) < 1e-9 && abs(one.end - 2.6) < 1e-9)
        r.before = -200; r.after = -200
        let near = [Breath(id: 0, span: 1...1.3, clarity: 1), Breath(id: 1, span: 1.5...1.8, clarity: 1)]
        check("agrandadas que se pisan se unen", EditPlan.breaths(near, duration: 2, rule: r).map(\.shape.span) == [0.8...2])
        let list = [(at: 1.0, shape: shape(1, 2)), (at: 3.0, shape: shape(3, 4)), (at: 5.0, shape: shape(5, 6))]
        let edits = [Edit(id: 1, kind: .auto, shape: shape(1.9, 1.95), touched: true), Edit(id: 2, kind: .manual, shape: shape(3, 3.7)), Edit(id: 3, kind: .manual, shape: shape(5, 5.1))]
        check("no duplica: fuera lo que pisa una tocada o ya es casi manual", EditPlan.free(list, edits).map(\.at) == [5])
        let old = EditPlan.legacy(cuts: [1...2, 2...2.5], soft: [3...3.2], auto: [(at: 2.4, shape: shape(2.4, 2.8))], rule: .legacy())
        check("cortes viejos a manual y tramos suaves a respiración", old.map { $0.0 } == [.manual, .breath] && old[0].1.span == 1...2.8 && old[0].1.depth == -80 && old[1].1.depth == -12 && old[1].1.fadeIn == 3)
    }

    private static func desk(_ check: (String, Bool) -> Void) {
        let m = DeskModel()
        m.openTool = .silence; m.silenceTab = .silences; m.selected = [0]
        m.tune { $0.silence.below = -30 }
        check("sin analizar no hay propuesta", m.plan(.auto).channels == 0)
        m.analyze(.auto)
        let first = m.plan(.auto)
        check("analizar propone y no toca nada", first.new > 2 && first.replaced == 0 && m.tracks[0].edits.isEmpty)
        check("la propuesta no suena sin «Oír propuesta»", m.heard(m.tracks[0]).isEmpty)
        m.audition = true; check("con «Oír propuesta» suena", m.heard(m.tracks[0]).count == first.new && m.tracks[0].edits.isEmpty); m.audition = false
        let key = m.proposals(m.tracks[0], .auto)[0].key
        m.skip(key); check("descartar una propuesta", m.plan(.auto).new == first.new - 1)
        m.skip(key); check("y recuperarla", m.plan(.auto).new == first.new)
        // Tres veces con parámetros distintos.
        var counts: [Int] = [], exact = true
        for (below, longer) in [(-30.0, 250.0), (-24, 100), (-36, 400)] {
            m.tune { $0.silence.below = below; $0.silence.longerThan = longer }
            let p = m.plan(.auto)
            exact = exact && p.replaced == (counts.last ?? 0)
            m.apply(.auto)
            exact = exact && m.tracks[0].edits.count == p.new && m.plan(.auto).channels == 0
            counts.append(p.new)
        }
        check("aplicar tres veces reemplaza sin acumular", exact && Set(counts).count > 1)
        let third = m.tracks[0].edits
        m.undo(); check("deshacer vuelve a las anteriores y a ver la propuesta", m.tracks[0].edits.count == counts[1] && m.plan(.auto).channels == 1)
        m.redo(); check("rehacer", m.tracks[0].edits == third && m.plan(.auto).channels == 0)

        // Tocadas y manuales se respetan.
        m.tune { $0.silence.below = -30; $0.silence.longerThan = 250 }; m.apply(.auto)
        let hand = m.listed(m.tracks[0])[1]
        m.reshape([hand.id]) { $0.end -= 0.05 }
        m.range = TimeSelection(track: 0, span: 0.1...0.2); m.silenceRange(in: [0])
        let manual = m.tracks[0].edits.first { $0.kind == .manual }!
        m.tune { $0.silence.depth = -20 }
        m.apply(.auto)
        let after = m.tracks[0].edits
        check("respeta la tocada y la manual", after.contains { $0.id == hand.id && $0.shape.depth == -80 && $0.touched } && after.contains { $0 == manual })
        check("sin duplicar sobre ellas", after.filter { $0.id != hand.id && $0.id != manual.id && $0.span.overlaps(hand.span) }.isEmpty
              && after.filter { $0.kind == .auto && !$0.touched }.allSatisfy { $0.shape.depth == -20 } && Set(after.map(\.id)).count == after.count)
        m.restoreEdits([hand.id])
        let back = m.tracks[0].edits.first { $0.id == hand.id }!
        check("restaurar lo propuesto", back.shape == back.origin && !back.touched)
        m.toggleEdits([hand.id]); check("desactivar la marca y no suena", m.tracks[0].edits.first { $0.id == hand.id }!.touched && !m.heard(m.tracks[0]).contains { $0.id == hand.id })
        m.makeManual([hand.id]); check("convertir en manual", m.tracks[0].edits.first { $0.id == hand.id }!.kind == .manual)
        let src = m.tracks[0].edits.first { $0.kind == .auto }!
        m.reshape([src.id]) { $0.fadeIn = 77; $0.depth = -33 }
        m.copyToKind(m.tracks[0].edits.first { $0.id == src.id }!)
        check("copiar a todas las de este tipo", m.tracks[0].edits.filter { $0.kind == .auto }.allSatisfy { $0.shape.fadeIn == 77 && $0.shape.depth == -33 })
        m.chosenEdits = []; m.step(1); let a = m.picked.first; m.step(1); let b = m.picked.first; m.step(-1)
        check("flechas: siguiente y anterior", a != nil && b != nil && a!.shape.start < b!.shape.start && m.picked.first?.id == a!.id)
        let order = m.listed(m.tracks[0])
        m.choose(order[0].id, in: 0); m.choose(order[2].id, in: 0, shift: true); m.choose(order[1].id, in: 0, command: true)
        check("Shift y ⌘ en la lista", Set(m.picked.map(\.id)) == [order[0].id, order[2].id])
        m.editFilter = .manual; check("filtro por tipo", m.listed(m.tracks[0]).allSatisfy { $0.kind == .manual }); m.editFilter = nil
        let n = m.tracks[0].edits.count, autos = m.tracks[0].edits.filter { $0.kind == .auto }.count
        m.deleteKind(.auto); let left = m.tracks[0].edits.count; m.undo()
        check("borrar las de un tipo, con Deshacer", left == n - autos && m.tracks[0].edits.count == n)
        m.openTool = .dynamics
        check("con Silencio cerrado, lo aplicado sigue y se ve tenue", m.style(m.tracks[0]).dim && m.style(m.tracks[0]).marks.count == n && !m.style(m.tracks[0]).editable)

        // Respiraciones del ejemplo, en varios canales.
        m.openTool = .silence; m.silenceTab = .breaths; m.pickAll(); if m.selected.count < 2 { m.pickAll() }
        m.analyze(.breath)
        let p = m.plan(.breath); m.apply(.breath)
        check("varios canales en un solo paso", p.channels == m.count && p.new > 20 && m.tracks.reduce(0) { $0 + $1.edits.filter { $0.kind == .breath }.count } == p.new && { m.undo(); return m.tracks.allSatisfy { $0.edits.allSatisfy { $0.kind != .breath } } }())
    }

    /// El ratón sobre una onda suelta, sin ventana: 1000 × 200 puntos para 10 s.
    private static func mouse(_ check: (String, Bool) -> Void) {
        let m = DeskModel(); m.openTool = .silence; m.showTools = true; m.selected = [0]
        m.range = TimeSelection(track: 0, span: 2...4); m.silenceRange(in: [0])
        let v = WaveView(m); v.frame = NSRect(x: 0, y: 0, width: 1000, height: 200)
        func refresh() {
            let t = m.tracks[0]
            v.show(WaveSurface(model: m, track: t, data: m.rendered(t), visible: 0...10, selection: nil, color: 0xFFFFFF, processed: true, detailed: false, style: m.style(t), aligned: false, tall: 1, classic: nil))
        }
        /// Un punto de la onda (y desde arriba) en coordenadas de ventana.
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: v.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ a: (Double, Double), _ b: (Double, Double), _ flags: NSEvent.ModifierFlags = []) {
            refresh(); v.mouseDown(with: event(.leftMouseDown, a.0, a.1, flags))
            if a != b { v.mouseDragged(with: event(.leftMouseDragged, b.0, b.1, flags)) }
            v.mouseUp(with: event(.leftMouseUp, b.0, b.1, flags))
        }
        var e: Edit { m.tracks[0].edits[0] }
        drag((300, 100), (300, 100)); check("ratón: clic elige la edición", m.chosenEdits == [e.id] && !e.touched)
        drag((400, 100), (450, 100)); check("ratón: borde", abs(e.shape.end - 4.5) < 0.02 && abs(e.shape.start - 2) < 1e-9 && e.touched)
        drag((300, 100), (350, 100)); check("ratón: cuerpo", abs(e.shape.start - 2.5) < 0.02 && abs(e.shape.end - 5) < 0.03)
        let fade = (e.shape.start * 100 + e.shape.fadeOut / 10, WavePaint.lane + 2)
        drag(fade, (e.shape.start * 100 + 50, fade.1)); check("ratón: fundido de esa edición", abs(e.shape.fadeOut - 500) < 15 && m.tracks[0].chain.silence.fadeOut == 10)
        drag((390, WavePaint.gainY(0, height: 200)), (390, WavePaint.gainY(0, height: 200) - 100)); check("ratón: línea de profundidad", abs(e.shape.depth + 30) < 2)
        drag((300, 100), (600, 100), .option); check("ratón: ⌥ selecciona encima", m.range?.span.lowerBound ?? 0 > 2.9 && m.range?.span.upperBound ?? 0 > 5.9)
        m.range = nil
        drag((800, 100), (800, 100)); check("ratón: clic afuera suelta", m.chosenEdits.isEmpty)
        m.analyze(.auto)
        if let p = m.proposals(m.tracks[0], .auto).first(where: { !$0.shape.span.overlaps(e.span) && $0.shape.end - $0.shape.start > 0.15 }) {
            let x = (p.shape.start + p.shape.end) * 50, before = m.plan(.auto).new
            drag((x, 100), (x, 100)); let off = m.plan(.auto).new
            drag((x, 100), (x, 100)); check("ratón: clic en una propuesta la descarta y la recupera", off == before - 1 && m.plan(.auto).new == before)
        } else { check("ratón: hay una propuesta para probar", false) }
    }

    private static func around(_ check: (String, Bool) -> Void) async {
        let m = DeskModel()
        m.range = TimeSelection(track: 0, span: 2...2.2); m.silenceRange(in: [0])
        m.audit(m.tracks[0].edits[0])
        let from = m.head.time
        for _ in 0..<200 where m.head.playing { try? await Task.sleep(for: .milliseconds(30)) }
        check("oír antes y después: de 1 s antes a 1 s después", abs(from - 1) < 1e-9 && !m.head.playing && abs(m.head.time - 3.2) < 0.1)
    }

    private static func many(_ check: (String, Bool) -> Void) {
        let m = DeskModel(); m.openTool = .silence; m.selected = [0]
        let step = m.tracks[0].peaks.duration / 2000
        m.change { $0[0].edits = (0..<2000).map { Edit(id: 1000 + $0, kind: .auto, shape: shape(Double($0) * step, Double($0) * step + step * 0.7, fade: 2)) } }
        m.nextEdit = 4000
        var t = Date()
        for i in 0..<20 { m.reshape([1500], "arrastre") { $0.depth = -Double(i) - 1 }; _ = m.style(m.tracks[0]); _ = m.listed(m.tracks[0]); _ = m.heard(m.tracks[0]) }
        let ms = Date().timeIntervalSince(t) * 1000 / 20
        t = Date(); for _ in 0..<50 { m.step(1) }
        let nav = Date().timeIntervalSince(t) * 1000 / 50
        print(String(format: "2000 ediciones: %.1f ms por paso de arrastre (con la vista previa), %.1f ms por flecha", ms, nav))
        check("2000 ediciones: arrastrar y recorrer sin trabarse", ms < 50 && nav < 50 && m.tracks[0].edits.count == 2000)
    }

    /// Con el motor: exportar, sesiones nuevas y viejas, presets.
    private static func audio(_ check: (String, Bool) -> Void) async {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: "pipobox-edicion-\(getpid())", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let u = root.appending(path: "Voz.wav"), voice = breathing()
        do { try fm.createDirectory(at: root, withIntermediateDirectories: true); try write(u, voice) } catch { check("escribe WAV: \(error)", false); return }
        let m = DeskModel(demo: false); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        await m.add([u]).value
        guard m.count == 1, let engine = m.engine else { check("carga: \(m.message ?? "")", false); return }
        m.edit { $0.on = [.silence] }
        func exported(_ model: DeskModel, _ name: String) async -> [Float] {
            model.startExport()
            guard let e = model.export else { return [] }
            e.bits = 32; e.setFolder(root.appending(path: name, directoryHint: .isDirectory))
            await e.start(keepBoth: true)?.value; model.export = nil
            return e.written.first.map { read($0).samples } ?? []
        }
        do { // tono constante: en el hueco entre silencio y respiración el volumen no puede subir
            let tone = root.appending(path: "Tono.wav"), t = DeskModel(demo: false); t.monitorTrim = -120; t.ask = { .discard }
            defer { t.shutdown() }
            try? write(tone, (0..<Int(3 * 48000)).map { 0.5 * sin(Float($0) * 0.2) })
            await t.add([tone]).value
            if let id = t.tracks.first?.id {
                t.edit { $0.on = [.silence] }
                func top(_ x: [Float], _ a: Double, _ b: Double) -> Float { x.count < 140000 ? 9 : x[Int(a * 48000)..<Int(b * 48000)].map(abs).max()! }
                t.update(id) { $0.edits = [Edit(id: 1, kind: .auto, shape: shape(1, 1.4, -80, fade: 40)), Edit(id: 2, kind: .breath, shape: shape(1.43, 1.6, -12, fade: 40))] }
                let x = await exported(t, "puente"), gap = top(x, 1.38, 1.5), silent = top(x, 1.1, 1.3), voice = top(x, 1.7, 1.9)
                check(String(format: "puente en el audio: hueco %.1f dB, silencio %.0f, voz %.1f", Preview.dB(Double(gap / 0.5)), Preview.dB(Double(silent / 0.5)), Preview.dB(Double(voice / 0.5))), gap < 0.5 * 0.26 && silent < 1e-4 && abs(voice - 0.5) < 0.002)
            } else { check("puente: carga el tono", false) }
        }
        m.openTool = .silence; m.silenceTab = .silences; m.tune { $0.silence.below = -40; $0.silence.longerThan = 200 }; m.analyze(.auto)
        let proposed = m.plan(.auto).new
        m.audition = true
        check("hay propuesta pendiente y se avisa", proposed > 3 && m.pendingCount == proposed && m.pendingNote.contains("sin aplicar"))
        var out = await exported(m, "pendiente")
        check("exportar con propuesta pendiente: sale sin ella", out == voice && !m.audition)
        m.audition = true; m.startDaw()
        for _ in 0..<300 where m.daw?.progress != nil { try? await Task.sleep(for: .milliseconds(20)) }
        check("para el DAW tampoco sale", !m.audition && m.daw?.current?.first.map { read($0).samples.count == voice.count && zip(read($0).samples, voice).allSatisfy { abs($0 - $1) < 1e-4 } } == true)
        m.daw = nil
        m.apply(.auto); out = await exported(m, "aplicado")
        check("aplicado sí sale", out.count == voice.count && out != voice && m.pendingCount == 0)
        m.silenceTab = .breaths; await m.analyze(.breath)?.value; m.tune { $0.breath.depth = -18 }; m.apply(.breath)
        let id = m.tracks[0].edits.last!.id
        m.reshape([id]) { $0.fadeOut = 33 }
        out = await exported(m, "todo")
        let file = root.appending(path: "Nueva.pipobox")
        let saved = m.save(to: file)
        let n = DeskModel(demo: false); n.monitorTrim = -120; n.ask = { .discard }
        defer { n.shutdown() }
        var opened = await n.open(file)
        var again = await exported(n, "nueva")
        check("sesión nueva: mismas ediciones, perillas y sonido", saved && opened && !n.dirty && n.tracks[0].edits == m.tracks[0].edits && n.tracks[0].chain.breath.depth == -18
              && n.tracks[0].chain.silence.below == -40 && again == out)
        n.silenceRange(in: []); n.range = TimeSelection(track: n.tracks[0].id, span: 0.01...0.05); n.silenceRange(in: [n.tracks[0].id])
        check("los ids siguen sin repetirse", Set(n.tracks[0].edits.map(\.id)).count == n.tracks[0].edits.count)

        // Una sesión versión 2: cortes, tramos suaves y silencio automático. Se compara con lo que hacía el motor.
        var rule = SilenceRule(below: -40, longerThan: 200, fadeIn: 40, fadeOut: 60, before: 30, after: 50, depth: -80)
        for (name, depth, cuts, soft) in [("total", -80.0, [0.35...0.5, 6.8...7.0], [10.0...10.2]), ("parcial", -20.0, [6.8...7.0, 9.0...9.06], [] as [ClosedRange<Double>])] {
            rule.depth = depth
            var chain = Chain(on: [.silence]); chain.autoSilence = true; chain.silence = rule
            let track = SessionTrack(path: u.path, relative: nil, name: "Voz", group: -1, chain: chain, mute: false, solo: false, edits: nil, cuts: cuts, soft: soft)
            var doc = SessionFile(SessionContent(tracks: [track], groups: []), at: root.appending(path: "x"), zoom: 1, offset: 0, rowHeight: 70, layout: "", workspace: "")
            doc.version = 2
            let v2 = root.appending(path: "Vieja \(name).pipobox")
            try? doc.write(to: v2)
            // Referencia: el motor como antes, con sus rangos y su automático.
            let ref = root.appending(path: "ref \(name).wav")
            var p = AudioEngine.convert(chain)
            let e = m.tracks[0].engineID!
            await m.renderer.delivered()
            engine.setEdits(e, []); engine.setRanges(e, cuts: cuts, soft: soft)
            engine.setRaw(e, &p)
            _ = try? engine.export(e, to: ref, bits: 32, Work())
            engine.setRanges(e, cuts: [], soft: [])
            opened = await n.open(v2); again = await exported(n, "vieja \(name)")
            let before = read(ref).samples
            let worst = zip(before, again).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
            print(String(format: "sesión vieja (%@): diferencia máxima %.1f dBFS en %d ediciones", name, 20 * log10(Double(max(worst, 1e-9))), n.tracks.first?.edits.count ?? 0))
            check("sesión vieja (\(name)): suena igual", opened && before.count == again.count && before != voice && worst < 1e-4)
            let t = n.tracks[0]
            check("sesión vieja (\(name)): quedan como ediciones", !t.chain.autoSilence && !n.dirty && t.edits.contains { $0.kind == .auto } && t.edits.contains { $0.kind == .manual }
                  && (soft.isEmpty || t.edits.contains { $0.kind == .breath && $0.shape.depth == -12 }) && n.plan(.auto).channels == 0)
        }

        // Presets de antes: se abren y traen perillas, no ediciones.
        let text = #"{"silence":[{"name":"Vieja","value":{"below":-44,"longerThan":300}}],"general":[{"name":"Auto","value":{"on":["silence"],"autoSilence":true,"silence":{"below":-44,"longerThan":300}}}]}"#
        let lib = try? JSONDecoder().decode(PresetLibrary.self, from: Data(text.utf8))
        check("presets viejos se abren", lib?.silence.first?.value == .legacy(below: -44, longerThan: 300) && lib?.general.first?.value.breath == BreathRule() && lib?.breath.count == 1)
        check("un preset con automático no crea ediciones", { var c = lib!.general[0].value; c.autoSilence = false; return c.heard.silence == SilenceRule() && c.silence.below == -44 }())
    }
}
