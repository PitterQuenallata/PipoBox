import SwiftUI

/// «Mismo volumen»: cuánto compensar en la escucha cada canal para que su compresor no gane por sonar más fuerte.
/// Compara el volumen medio sin compresor y con él, en un motor aparte y sin salida, para no tocar lo que suena.
@MainActor @Observable final class Matcher {
    struct Item { let id: Int32, url: URL, peaks: Peaks, chain: Chain, edits: [Edit], chosen: Bool }
    /// Lo aplicado a cada canal, en dB.
    private(set) var trim: [Int32: Double] = [:]
    private(set) var busy = false // falta calcular algo de lo que suena
    static let wait = 0.25
    private struct Job { let key: String, item: Item, chain: Chain, now: Bool }
    @ObservationIgnored private var cache: [String: Double] = [:] // por canal y combinación de ajustes
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var running: String?
    @ObservationIgnored private var items: [Item] = []
    @ObservationIgnored private var engine: AudioEngine?
    @ObservationIgnored private var on = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private let shadow = Shadow()

    func update(_ all: [Item], on: Bool, engine: AudioEngine?) {
        items = all; self.on = on; self.engine = engine
        var want: [Job] = []
        for i in all {
            let active = on && i.chain.on.contains(.dynamics) && i.chain.compressorActive
            var db: Double? = active ? nil : 0 // sin compresor no hay nada que compensar
            if active {
                let k = Self.key(i, i.chain)
                if let v = cache[k] { db = v } else { want.append(Job(key: k, item: i, chain: i.chain, now: true)) } // mientras, queda la última
            }
            if let db, db != trim[i.id] ?? 0 { trim[i.id] = db; engine?.setTrim(i.id, db) }
        }
        if on {
            for i in all where i.chosen { // por adelantado, los otros que tienen ajustes
                for m in DynamicsModel.compared where m != .off && i.chain.hasSettings(m) {
                    var c = i.chain; c.model = m; c.on.insert(.dynamics)
                    let k = Self.key(i, c)
                    if cache[k] == nil, !want.contains(where: { $0.key == k }) { want.append(Job(key: k, item: i, chain: c, now: false)) }
                }
            }
        }
        queue = want.filter { $0.now } + want.filter { !$0.now }
        flag()
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.wait))
            guard !Task.isCancelled, let self else { return }
            debounce = nil; pump()
        }
    }
    private func flag() {
        let b = on && items.contains { $0.chain.on.contains(.dynamics) && $0.chain.compressorActive && cache[Self.key($0, $0.chain)] == nil }
        if b != busy { busy = b }
    }
    private func pump() {
        guard running == nil, debounce == nil, !queue.isEmpty else { return }
        let j = queue.removeFirst(); running = j.key
        let shadow = shadow, key = j.key, item = j.item, chain = j.chain
        shadow.queue.async {
            let db = shadow.measure(item, chain)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                running = nil; cache[key] = db ?? 0
                update(items, on: on, engine: engine); debounce?.cancel(); debounce = nil; pump(); flag()
            }
        }
    }
    /// Lo que cambia el sonido: los compresores que no están elegidos no cuentan.
    private static func key(_ i: Item, _ chain: Chain) -> String {
        var c = chain
        if c.model != .curve { c.curve = CurveDynamics() }
        if c.model != .optical { c.optical = Optical() }
        if c.model != .color { c.color = ColorComp() }
        if c.model != .fet { c.fet = FET() }
        let tools = c.on.map(\.rawValue).sorted().joined(separator: ",")
        c.on = []
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return "\(i.id)|\(tools)|\(Self.mark(i.edits))|" + String(decoding: (try? e.encode(c)) ?? Data(), as: UTF8.self)
    }
    nonisolated static func mark(_ edits: [Edit]) -> Int {
        var h = Hasher()
        for e in edits { h.combine(e.shape.start); h.combine(e.shape.end); h.combine(e.shape.fadeIn); h.combine(e.shape.fadeOut); h.combine(e.shape.depth) }
        return h.finalize()
    }
    /// Al salir.
    func stop() { debounce?.cancel(); queue = []; on = false; shadow.close() }

    /// Volumen medio (picos de cada columna) sin compresor menos con él, donde hay señal.
    nonisolated static func difference(_ without: [Float], _ with: [Float]) -> Double {
        var a = 0.0, b = 0.0
        for (x, y) in zip(without, with) where x > 0.01 { a += Double(x) * Double(x); b += Double(y) * Double(y) }
        return a > 0 && b > 0 ? (10 * log10(a / b)).clamped(-24, 24) : 0
    }
}

/// El motor aparte: un canal cargado por vez, todo en su cola. Trabaja sobre el archivo, sin los arreglos.
private final class Shadow: @unchecked Sendable {
    let queue = DispatchQueue(label: "PipoBox mismo volumen", qos: .userInitiated)
    private var engine: AudioEngine?, loaded: (url: URL, id: Int32)?, plain: (key: String, peaks: [Float])?
    func measure(_ i: Matcher.Item, _ chain: Chain) -> Double? {
        if engine == nil { engine = AudioEngine() }
        guard let engine else { return nil }
        if loaded?.url != i.url {
            if let l = loaded { engine.remove(l.id); loaded = nil }
            guard let id = try? engine.add(i.url) else { return nil }
            loaded = (i.url, id); plain = nil
        }
        let id = loaded!.id
        engine.setEdits(id, i.edits)
        func peaks(_ c: Chain) -> [Float]? {
            engine.setChain(id, c)
            return engine.render(id, i.peaks, c).map { zip($0.up, $0.down).map { max($0, $1) } }
        }
        var off = chain; off.model = .off
        let key = "\(AudioEngine.signature(off))|\(Matcher.mark(i.edits))"
        if plain?.key != key { plain = peaks(off).map { (key, $0) } }
        guard let without = plain?.peaks, let with = peaks(chain) else { return nil }
        return Matcher.difference(without, with)
    }
    @MainActor func close() { queue.sync {}; engine?.destroy(); engine = nil; loaded = nil; plain = nil }
}
