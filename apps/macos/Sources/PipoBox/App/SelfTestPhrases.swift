import Foundation

/// Alinear por frases: las cuentas puras y el recorrido completo con audio cantado fabricado.
@MainActor extension SelfTest {
    static func phrases(_ check: (String, Bool) -> Void) async {
        pure(check)
        await whole(check)
        await guides(check)
    }

    private static func pure(_ check: (String, Bool) -> Void) {
        func q(_ id: Int, _ a: Double, _ b: Double) -> Phrase { Phrase(id: id, src: a...b, at: .init(start: a, end: b), state: .moved) }
        var p = Phrasing(phrases: [q(0, 1, 2), q(1, 2.5, 3.5), q(2, 4, 5)], guide: "g")
        PhrasePlan.move(&p, 0, by: 3, push: false, duration: 10)
        check("frase: tope contra la vecina", abs(p.phrases[0].at.end - 2.5) < 1e-9 && p.phrases[1].at.start == 2.5 && p.phrases[0].touched)
        PhrasePlan.move(&p, 0, by: 1, push: true, duration: 10)
        check("frase: con Shift empuja en cadena sin pisarse", abs(p.phrases[0].at.end - 3.5) < 1e-9 && abs(p.phrases[1].at.start - 3.5) < 1e-9 && abs(p.phrases[2].at.start - 4.5) < 1e-9)
        PhrasePlan.move(&p, 0, by: 100, push: true, duration: 10)
        check("frase: empujando no se sale del final", p.phrases[2].at.end <= 10 + 1e-9 && p.own.map(\.at.end).last! > 9.99)
        var r = Phrasing(phrases: [q(0, 1, 2), q(1, 2.5, 3.5)], guide: "g"); r.phrases[1].pinned = true
        PhrasePlan.move(&r, 0, by: 5, push: true, duration: 10)
        check("frase: la que no se mueve nunca frena el empuje", abs(r.phrases[0].at.end - 2.5) < 1e-9 && r.phrases[1].at.start == 2.5)
        var s = Phrasing(phrases: [q(0, 1, 3)], guide: "g")
        PhrasePlan.addPoint(&s, 0, at: 2, duration: 10); PhrasePlan.movePoint(&s, 0, 0, to: 2.4)
        let w = Warp(s, duration: 10)
        check("punto: acomoda la sílaba y el mapa va y vuelve", abs(w.out(2) - 2.4) < 1e-9 && abs(w.source(2.4) - 2) < 1e-9 && abs(w.out(1.5) - 1.7) < 1e-9)
        PhrasePlan.stretch(&s, 0, end: true, to: 3.6, duration: 10)
        check("borde: estira", s.phrases[0].at.end == 3.6)
        check("dividir", PhrasePlan.split(&s, 0, at: 3, new: 7, duration: 10) && s.phrases.count == 2 && s.phrases[0].at.end == 3 && s.own[1].at.start == 3 && s.own[0].src.upperBound == s.own[1].src.lowerBound)
        PhrasePlan.join(&s, 0)
        check("unir: vuelve a una, mismo mapa en los extremos", s.phrases.count == 1 && s.phrases[0].src == 1...3 && s.phrases[0].at.start == 1 && s.phrases[0].at.end == 3.6 && s.phrases[0].at.points.contains { abs($0.dst - 3) < 1e-9 })
        var old = [q(0, 1, 2), q(1, 3, 4)]; old[1].touched = true; old[1].at = .init(start: 3.3, end: 4.3)
        var a = q(10, 1, 2); a.at = .init(start: 1.2, end: 2.2)
        var b = q(11, 3, 4); b.at = .init(start: 2.8, end: 3.8)
        var c = q(12, 4.5, 5); c.at = .init(start: 4.1, end: 4.6)
        let out = PhrasePlan.merge(old, [a, b, c], duration: 10)
        check("reanalizar: lo tocado queda y lo demás se reemplaza", out.map(\.id).sorted() == [1, 10, 12] && out.first { $0.id == 1 }!.at.start == 3.3 && out.first { $0.id == 10 }!.at.start == 1.2)
        check("reanalizar: lo nuevo no pisa lo tocado", out.first { $0.id == 12 }!.at.start >= 4.3 - 1e-9)
    }

    /// Notas cantadas: armónicos sobre `hz`, con entrada y salida suaves.
    private static func sung(_ notes: [(at: Double, len: Double, hz: Double)], _ seconds: Double) -> [Float] {
        let rate = 48000.0
        var v = [Float](repeating: 0, count: Int(seconds * rate)), seed: UInt32 = 5
        for i in v.indices { seed = seed &* 1664525 &+ 1013904223; v[i] = Float(Double(seed) / 2147483648 - 1) * 0.0002 }
        for n in notes {
            let from = Int(n.at * rate), len = Int(n.len * rate)
            for i in 0..<len where from + i < v.count {
                let t = Double(i) / rate, env = min(1, t / 0.015) * min(1, (n.len - t) / 0.05)
                var x = 0.0
                for h in 1...6 { x += sin(2 * .pi * n.hz * Double(h) * t) / Double(h) }
                v[from + i] += Float(0.22 * env * x)
            }
        }
        return v
    }

    private static func x0(_ ok: Bool, _ t: String, _ check: (String, Bool) -> Void) { check(t, ok) }

    private static func whole(_ check: (String, Bool) -> Void) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "pipobox-frases-\(getpid())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Cinco frases de tres notas; la tercera se repite al final (para rellenar).
        let scale = [220.0, 246.9, 261.6, 293.7, 329.6, 349.2, 392.0]
        var notes: [(at: Double, len: Double, hz: Double)] = [], starts: [Double] = []
        for k in 0..<6 {
            let base = 1.0 + Double(k) * 3.2, tune = k == 5 ? 2 : k
            starts.append(base)
            for j in 0..<3 { notes.append((base + Double(j) * 0.6, j == 2 ? 0.9 : 0.55, scale[(tune * 2 + j * (tune % 2 == 0 ? 1 : 2)) % 7])) }
        }
        let seconds = 21.0
        // El canal: la segunda entra 300 ms tarde y la tercera no la canta.
        let weak = notes.enumerated().compactMap { i, n -> (at: Double, len: Double, hz: Double)? in i / 3 == 2 ? nil : (n.at + (i / 3 == 1 ? 0.3 : 0), n.len, n.hz) }
        func write(_ name: String, _ x: [Float]) -> URL { let u = root.appending(path: name + ".wav"); try? Self.write(u, x); return u }
        let m = DeskModel(demo: false); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        check("sin canales no hay nada que analizar", m.analyzeAlign() == nil && m.alignable.isEmpty && m.pendingList(m.selected).isEmpty)
        m.startReview(); check("revisar sin canales no hace nada", m.align_.review == nil)
        await m.add([write("Guia", sung(notes, seconds))]).value
        check("un solo canal: nada que alinear", m.count == 1 && m.alignable.isEmpty && m.analyzeAlign() == nil)
        await m.add([write("Floja", sung(weak, seconds))]).value
        guard m.count == 2 else { check("abre los dos", false); return }
        let lead = m.tracks[0].id, id = m.tracks[1].id, e = m.tracks[1].engineID!, engine = m.engine!
        m.selected = [id]; m.setGuide(lead); m.workspace = .voices; m.openTool = .align; m.layout = .one
        func now() async -> [Float] {
            await m.settled(); let u = root.appending(path: "ahora.wav")
            _ = try? engine.export(e, to: u, bits: 32, Work())
            return Self.read(u).samples
        }
        let original = await now()
        m.edit { $0.on.insert(.align) }
        x0(await now() == original && m.tracks[1].phrasing == nil, "encender Alinear sin analizar no toca nada", check)
        await m.analyzeAlign()?.value
        var aligned = await now()
        func p() -> Phrasing { m.tracks[1].phrasing ?? Phrasing(guide: "") }
        let late = p().own.first { abs($0.src.lowerBound - (starts[1] + 0.3)) < 0.15 }
        check("analizar: la que entra tarde vuelve a su sitio", late.map { abs($0.at.start - $0.src.lowerBound + 0.3) < 0.04 } ?? false)
        let gone = p().phrases.first { $0.state == .missing }
        check("analizar: avisa la que falta", gone.map { $0.at.start < starts[2] + 0.2 && $0.at.end > starts[2] + 1.5 } ?? false)
        check("analizar: suena acomodado y del mismo largo", aligned.count == original.count && aligned != original && m.renderer.aligned.contains(e))
        let at = Int((starts[3]) * 48000)
        check("donde no hay cambio, copia exacta", Array(aligned[at..<at + 48000]) == Array(original[at..<at + 48000]))
        m.undo(); var x = await now(); check("deshacer el análisis vuelve al original exacto", x == original && m.tracks[1].phrasing == nil)
        m.redo(); x = await now(); check("rehacer deja igual", x == aligned)
        // Una edición de Silencio queda pegada a su sonido.
        m.update(id) { $0.edits = [Edit(id: 90, kind: .manual, shape: .init(start: starts[0] + 0.6, end: starts[0] + 0.9, fadeOut: 5, fadeIn: 5, depth: -80))] }
        let first = p().own[0]
        m.movePhrase(.init(track: id, phrase: first.id), by: 0.1, push: false)
        check("el silencio se corre con la frase", abs(m.tracks[1].edits[0].shape.start - (starts[0] + 0.7)) < 0.02 && abs(m.tracks[1].edits[0].shape.end - (starts[0] + 1.0)) < 0.02)
        check("si sigue pegado no avisa", m.message == nil)
        m.undo(); check("y deshacer lo devuelve", abs(m.tracks[1].edits[0].shape.start - (starts[0] + 0.6)) < 1e-6)
        m.update(id) { $0.edits = [] }
        // Lo corregido a mano sobrevive a otro análisis.
        m.movePhrase(.init(track: id, phrase: first.id), by: 0.05, push: false)
        let hand = p().phrases.first { $0.id == first.id }!.at
        m.tune { $0.voices.alignStrict = 70 }
        await m.analyzeAlign()?.value
        check("reanalizar respeta lo tocado", p().phrases.first { $0.id == first.id }?.at == hand)
        check("y no duplica frases", p().own.count == Set(p().own.map(\.id)).count && zip(p().own, p().own.dropFirst()).allSatisfy { $0.at.end <= $1.at.start + 1e-6 && $0.src.upperBound <= $1.src.lowerBound + 1e-6 })
        // Cancelar no cambia nada.
        let before = p(), task = m.analyzeAlign(); m.cancelAnalysis(); await task?.value
        check("cancelar el análisis no cambia nada", p() == before && m.align_.job == nil)
        // Revisar y rellenar.
        m.selected = [id]; m.startReview()
        let falta = p().phrases.first { $0.state == .missing }!
        while let r = m.align_.review, m.phrase(r)?.state != .missing { m.decide(.good) }
        check("revisar llega a la que falta y la repite en bucle", m.align_.review?.phrase == falta.id && m.align_.loop != nil && m.head.playing && m.align_.monitor == .sides)
        await m.findFill(.init(track: id, phrase: falta.id))?.value
        let cand = m.align_.candidates ?? []
        check("relleno: propone la misma voz en la repetición", cand.first.map { $0.same && abs($0.span.lowerBound - starts[5]) < 0.3 } ?? false)
        check("nunca rellena solo", p().phrases.first { $0.id == falta.id }?.fill == nil)
        if let c = cand.first {
            m.tryFill(c); let heard = await now(); let h = Int((starts[2] + 0.2) * 48000)
            check("probar el candidato se oye y no entra en la mesa", heard[h..<h + 24000].contains { abs($0) > 0.05 } && p().phrases.first { $0.id == falta.id }?.fill == nil)
            m.chooseFill(c)
        }
        x = await now()
        let h = Int((starts[2] + 0.2) * 48000)
        check("elegirlo rellena", x[h..<h + 24000].contains { abs($0) > 0.05 } && p().phrases.first { $0.id == falta.id }?.fill != nil)
        m.endReview()
        check("terminar la revisión para el bucle", m.align_.review == nil && m.align_.loop == nil && !m.head.playing && m.align_.monitor == .mix)
        aligned = x
        // Silenciar, restaurar, dejar como estaba, dividir, unir y puntos.
        let s = AlignState.Pick(track: id, phrase: first.id)
        m.toggleMute(s); x = await now()
        let mid = Int((starts[0] + 0.3) * 48000)
        check("silenciar una frase", x[mid..<mid + 4800].allSatisfy { $0 == 0 })
        m.toggleMute(s); m.keepOriginal(s)
        check("dejar como estaba", p().phrases.first { $0.id == first.id }!.still)
        m.restoreProposed(s)
        check("restaurar lo propuesto", p().phrases.first { $0.id == first.id }?.at.start == p().phrases.first { $0.id == first.id }?.proposed?.start)
        m.seek(starts[0] + 1); let n = p().own.count; m.splitAtCursor()
        check("B divide en el cursor", p().own.count == n + 1)
        m.joinNext(s); check("y unir las junta", p().own.count == n)
        // Sesión.
        let file = root.appending(path: "frases.pipobox")
        x = await now()
        check("guardar con frases", m.save(to: file) && (try? SessionFile.read(file))?.version == 5 && (try? SessionFile.read(file))?.tracks[1].phrasing == p())
        let o = DeskModel(demo: false); o.monitorTrim = -120; o.ask = { .discard }
        defer { o.shutdown() }
        let opened = await o.open(file); await o.settled()
        let u = root.appending(path: "otra-vez.wav")
        if opened, let oe = o.tracks.last?.engineID { _ = try? o.engine?.export(oe, to: u, bits: 32, Work()) }
        check("abrir la sesión suena igual, muestra por muestra", opened && o.tracks[1].phrasing == p() && !o.dirty && Self.read(u).samples == x)
        // Sesión vieja (versión 3) con alineación: sigue como antes.
        if var old = try? SessionFile.read(file) {
            old.version = 3; for i in old.tracks.indices { old.tracks[i].phrasing = nil; old.tracks[i].oldAlign = nil }
            let v3 = root.appending(path: "vieja.pipobox"); try? old.write(to: v3)
            _ = await o.open(v3); await o.settled()
            check("sesión vieja: alinea como antes hasta reanalizar", o.tracks[1].oldAlign && o.aligner.applied[o.tracks[1].engineID!]?.guide != nil)
            o.selected = [o.tracks[1].id]; o.workspace = .voices; o.openTool = .align
            await o.analyzeAlign()?.value; await o.settled()
            check("al reanalizar pasa a frases", !o.tracks[1].oldAlign && o.tracks[1].phrasing != nil && o.aligner.applied[o.tracks[1].engineID!]?.guide == nil)
        }
        // Guía borrada: lo acomodado queda; no se puede analizar.
        m.remove(lead); let after = await now()
        check("guía borrada: las frases quedan y no hay análisis", after == x && m.alignable.isEmpty && m.analyzeAlign() == nil)
        m.undo()
        m.selected = [id]; m.toggle(.align); x = await now()
        check("apagar Alinear vuelve al original exacto", x == original)
    }

    /// Guía por grupo, sugerencia, y lo que «Revisar» junta o deja afuera.
    private static func guides(_ check: (String, Bool) -> Void) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "pipobox-guias-\(getpid())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Dos cuerdas con notas distintas; en cada una, dos sanas y una floja.
        func line(_ base: Double, late: Double = 0, skip: Int = -1) -> [Float] {
            var notes: [(at: Double, len: Double, hz: Double)] = []
            for k in 0..<5 where k != skip { for j in 0..<3 { notes.append((1 + Double(k) * 3.2 + Double(j) * 0.6 + (k == 1 ? late : 0), j == 2 ? 0.9 : 0.55, base * pow(2, Double((k * 3 + j * (k % 2 == 0 ? 2 : 3)) % 7) / 12))) } }
            return sung(notes, 18)
        }
        let voices: [(String, [Float])] = [("SOPR 1", line(330)), ("SOPR 2", line(330, skip: 4)), ("SOPR 3", line(330, late: 0.3)), ("BAJO 1", line(131)), ("BAJO 2", line(131)), ("BAJO 3", line(131, late: 0.25))]
        let urls = voices.map { v in let u = root.appending(path: v.0 + ".wav"); try? Self.write(u, v.1); return u }
        let m = DeskModel(demo: false); m.monitorTrim = -120; m.ask = { .discard }
        defer { m.shutdown() }
        await m.add(urls).value
        guard m.count == 6 else { check("abre las seis", false); return }
        func id(_ name: String) -> Int { m.tracks.first { $0.name == name }!.id }
        func t(_ name: String) -> Track { m.tracks.first { $0.name == name }! }
        let s1 = id("SOPR 1"), s2 = id("SOPR 2"), s3 = id("SOPR 3"), b1 = id("BAJO 1"), b2 = id("BAJO 2"), b3 = id("BAJO 3")
        let sopr = t("SOPR 1").group, bajo = t("BAJO 1").group
        check("dos grupos", sopr != bajo && t("SOPR 3").group == sopr && t("BAJO 3").group == bajo)
        m.setGuide(s1); m.selected = Set(m.tracks.map(\.id)); m.workspace = .voices; m.openTool = .align
        check("sin guías de grupo, todos siguen a la general", m.guideSet == [s1] && m.target(t("BAJO 3"))?.id == s1 && m.target(t("SOPR 1")) == nil)
        await m.suggestGuides().value
        let proposed = m.align_.suggestion ?? [:]
        check("sugiere sin cambiar nada: la que no saltea ni llega tarde", proposed[sopr] == s1 && [b1, b2].contains(proposed[bajo] ?? -1) && m.group(bajo)?.guide == nil)
        m.setGroupGuide(bajo, b1)
        check("el grupo usa su guía y el resto la general", m.target(t("BAJO 3"))?.id == b1 && m.target(t("SOPR 3"))?.id == s1 && m.guideSet == [s1, b1] && m.target(t("BAJO 1")) == nil)
        await m.analyzeAlign()?.value; await m.settled()
        check("cada cual se analiza contra la suya y las guías quedan como están", t("BAJO 3").phrasing?.guide.hasSuffix("BAJO 1.wav") == true && t("SOPR 3").phrasing?.guide.hasSuffix("SOPR 1.wav") == true
              && t("BAJO 1").phrasing == nil && t("SOPR 1").phrasing == nil && !m.guideChanged)
        let late = t("BAJO 3").phrasing?.own.first { abs($0.src.lowerBound - 4.45) < 0.2 }
        check("el bajo tardío vuelve con la guía de bajos", late.map { abs($0.at.start - $0.src.lowerBound + 0.25) < 0.05 } ?? false)
        m.selected = [b3]; m.listen(.sides)
        check("«Con la guía» y el dibujo usan la del grupo", m.current.flatMap { m.shownGuide($0) }?.id == b1)
        m.listen(.mix)
        m.setGroupGuide(bajo, b2); check("cambiar la guía del grupo avisa", m.guideChanged)
        m.undo(); check("y deshacer la devuelve", m.group(bajo)?.guide == b1 && !m.guideChanged)
        m.assign([b3], to: sopr); check("cambiar de grupo cambia de guía y avisa", m.target(t("BAJO 3"))?.id == s1 && m.guideChanged)
        m.undo()
        m.removeGroup(bajo); check("borrar el grupo: a la general", m.target(t("BAJO 3"))?.id == s1 && m.guideChanged)
        m.undo(); check("deshacer trae grupo y guía", m.group(bajo)?.guide == b1)
        m.remove(b1); check("guía de grupo quitada: a la general y avisa", m.group(bajo)?.guide == nil && m.target(t("BAJO 3"))?.id == s1 && m.guideChanged)
        m.undo(); check("al volver, sigue siendo la guía", m.group(bajo)?.guide == b1 && m.target(t("BAJO 3"))?.id == b1)
        // Guías entre sí.
        m.setAlignGuides(true)
        check("guías entre sí: la de bajos sigue a la general, la general a nadie", m.target(t("BAJO 1"))?.id == s1 && m.target(t("SOPR 1")) == nil && m.target(t("BAJO 3"))?.id == b1)
        m.selected = [b3]
        await m.analyzeAlign()?.value; await m.settled()
        check("analiza primero la guía del grupo aunque no esté elegida", t("BAJO 1").phrasing?.guide.hasSuffix("SOPR 1.wav") == true && t("BAJO 3").phrasing?.guide.hasSuffix("BAJO 1.wav") == true)
        // Sesión.
        let file = root.appending(path: "guias.pipobox")
        check("guardar con guías por grupo (versión 5)", m.save(to: file) && (try? SessionFile.read(file))?.version == 5 && (try? SessionFile.read(file))?.alignGuides == true)
        let n = DeskModel(demo: false); n.monitorTrim = -120; n.ask = { .discard }
        defer { n.shutdown() }
        let opened = await n.open(file); await n.settled()
        check("abrir las recupera, sin cambios pendientes", opened && n.alignGuides && n.group(bajo)?.guide == n.tracks.first { $0.name == "BAJO 1" }?.id && !n.dirty && !n.guideChanged)
        if var old = try? SessionFile.read(file) {
            old.version = 4; old.alignGuides = nil; for i in old.groups.indices { old.groups[i].guide = nil }
            let v4 = root.appending(path: "v4.pipobox"); try? old.write(to: v4)
            let ok = await n.open(v4)
            check("una versión 4 abre con su única guía como general", ok && !n.alignGuides && n.groups.allSatisfy { $0.guide == nil } && n.generalGuide?.name == "SOPR 1")
        }
        // Revisar: juntar, ordenar y dejar lo menor.
        func q(_ k: Int, _ a: Double, _ b: Double, _ state: Phrase.State, weight: Double, minor: Bool? = nil) -> Phrase {
            var p = Phrase(id: k, src: a...b, at: .init(start: a, end: b), state: state); p.weight = weight; p.minor = minor; return p
        }
        m.update(s2) { $0.phrasing = Phrasing(phrases: [q(1, 1, 2, .doubt, weight: 1), q(2, 2.5, 3.5, .nomatch, weight: 1), q(3, 3.7, 3.9, .doubt, weight: 0.1, minor: true), q(4, 4, 5, .doubt, weight: 1),
                                                       q(5, 7, 12, .missing, weight: 4), q(6, 13, 14, .moved, weight: 1), q(7, 14.5, 15, .doubt, weight: 0.3)], guide: "x") }
        let items = m.pendingList([s2])
        check("las dudosas seguidas son una sola revisión, primero la más larga", items.map(\.phrase) == [5, 1, 7] && m.run(.init(track: s2, phrase: 2)).map(\.id) == [1, 2, 4])
        let n2 = m.alignCounts([t("SOPR 2")])
        check("el total sigue siendo honesto", n2.check == 5 && n2.missing == 1 && n2.minor == 1)
        m.selected = [s2]; m.startReview(); m.decide(.good)
        check("decidir pasa a la siguiente en importancia", m.align_.review?.phrase == 1)
        m.decide(.original)
        check("y vale para las juntas", [1, 2, 4].allSatisfy { k in t("SOPR 2").phrasing!.phrases.first { $0.id == k }!.touched } && m.align_.review?.phrase == 7)
        m.undo(); check("de un solo paso de deshacer", m.pendingList([s2]).map(\.phrase) == [1, 7])
        m.endReview()
        m.align_.allItems = true; check("con las menores incluidas entran en la tanda", m.run(.init(track: s2, phrase: 1)).map(\.id) == [1, 2, 3, 4]); m.align_.allItems = false
        // Menor: falta donde la cuerda tampoco canta, o un resto corto.
        var list = [q(1, 14, 17, .missing, weight: 0), q(2, 1, 3, .missing, weight: 0), q(3, 1, 1.2, .doubt, weight: 0), q(4, 4.2, 6.4, .doubt, weight: 0)]
        m.update(s2) { $0.group = sopr }
        await m.prepareActivity()
        m.weigh(&list, of: t("SOPR 2"), guide: t("SOPR 1"))
        check("menor: el resto corto sí; lo que el grupo canta o dura, no", list[1].minor == nil && list[2].minor == true && list[3].minor == nil && (list[3].weight ?? 0) > (list[2].weight ?? 1))
        _ = s3
    }
}
