import SwiftUI

/// Onda de un canal del motor. Objeto aparte para que al llegar un cálculo solo se redibuje ese canal.
@MainActor @Observable final class Wave {
    var data: Rendered
    var slow = false // lleva más de 200 ms pendiente: se muestra el indicador
    var sent = 0 // Clásica: último cambio que ya suena y puede no estar dibujado
    @ObservationIgnored var drawn = 0 // cambio al que corresponde `data`
    @ObservationIgnored var version = 0
    @ObservationIgnored var applied = 0 // última versión que ya tiene el motor
    @ObservationIgnored var since: Date?
    @ObservationIgnored var tries = 0
    init(_ p: Peaks) {
        let r = Rendered(p); r.sourcePeak = max(p.up.max() ?? 0, p.down.max() ?? 0); r.peak = r.sourcePeak; data = r
    }
}

/// Texto de avance. Va aparte para que contar no redibuje las ondas.
@MainActor @Observable final class Activity {
    var text: String?
    var busy = false
}

/// Lleva los ajustes al motor fuera del hilo principal (con 40 canales largos tarda). De cada canal va solo lo último.
private final class Outbox: @unchecked Sendable {
    struct Change { var chain: Chain?, edits: [Edit]?, version = 0 }
    private let lock = NSLock(), queue = DispatchQueue(label: "PipoBox ajustes", qos: .userInteractive)
    private var todo: [Int32: Change] = [:]
    func put(_ e: Int32, _ c: Change, to engine: AudioEngine, then: @escaping @Sendable (Int) -> Void) {
        let queued = lock.withLock {
            let old = todo[e]
            todo[e] = Change(chain: c.chain ?? old?.chain, edits: c.edits ?? old?.edits, version: c.version)
            return old != nil
        }
        if queued { return }
        queue.async { [self] in
            guard let c = lock.withLock({ todo.removeValue(forKey: e) }) else { return }
            if let chain = c.chain { engine.setChain(e, chain) }
            if let v = c.edits { engine.setEdits(e, v) }
            then(c.version)
        }
    }
    /// Espera a que todo lo pedido esté en el motor.
    func flush() { queue.sync {} }
}

/// Calcula las ondas del motor en segundo plano: agrupa cambios, descarta lo viejo y atiende primero lo que se ve.
@MainActor final class Renderer {
    static let wait = 0.15, late = 0.2
    let limit = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    let activity = Activity()
    var engine: AudioEngine?
    var present: Set<Int32> = [] // canales que están en la mesa
    var onScreen: Set<Int32> = []
    /// Clásica: el canal abierto no espera a que se suelte el control.
    var eager = false
    var front: Int32? // el canal abierto en «Un canal»: va primero
    var aligned: Set<Int32> = [] // suenan alineados
    /// La herramienta abierta de la que se pinta lo que quita.
    var removedTool: Tool? { didSet { if removedTool != oldValue { for e in present { refresh(e) } } } }
    var aligning: Set<Int32> = [] { didSet { if aligning != oldValue { watch() } } } // falta alinearlos
    private(set) var waves: [Int32: Wave] = [:]
    private let outbox = Outbox()
    private var jobs: [Int32: (Peaks, Chain)] = [:]
    private var dirty: Set<Int32> = []
    private(set) var running: Set<Int32> = []
    private var debounce: Task<Void, Never>?, ticker: Task<Void, Never>?
    private var batch: Set<Int32> = [], batchStart: Date?, shown = false, clearAt: Date?
    private var opened = 0, opening = 0

    var idle: Bool { running.isEmpty && aligning.isDisjoint(with: present) && dirty.isDisjoint(with: present) && !present.contains { sending($0) || engine?.isBusy($0) == true } }
    private func sending(_ e: Int32) -> Bool { waves[e].map { $0.applied != $0.version } ?? false }

    func wave(_ e: Int32, _ p: Peaks) -> Wave {
        if let w = waves[e] { return w }
        let w = Wave(p); waves[e] = w; return w
    }
    /// Manda al motor lo que cambió del canal (nil: igual que antes) y pide su onda.
    func request(_ e: Int32, _ p: Peaks, _ c: Chain, chain: Bool, edits: [Edit]?) {
        guard let engine else { return }
        let w = wave(e, p); w.version += 1; w.tries = 0
        outbox.put(e, .init(chain: chain ? c : nil, edits: edits, version: w.version), to: engine) { version in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                waves[e]?.applied = version; if eager { waves[e]?.sent = version }
                pump(); tick()
            }
        }
        jobs[e] = (p, c); dirty.insert(e)
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.wait))
            guard !Task.isCancelled, let self else { return }
            debounce = nil; pump()
        }
        watch()
    }
    /// Cambió el audio del canal: hay que dibujarlo de nuevo.
    /// El canal abierto no espera a que se suelte: va primero y ya.
    func refresh(_ e: Int32) {
        guard let (p, c) = jobs[e] else { return }
        request(e, p, c, chain: false, edits: nil)
        if e == front { debounce?.cancel(); debounce = nil; pump() }
    }
    /// Espera a que los ajustes pendientes hayan llegado al motor.
    func delivered() async { let o = outbox; await Task.detached { o.flush() }.value }
    func forget(_ e: Int32) { waves[e] = nil; jobs[e] = nil; dirty.remove(e); onScreen.remove(e) }
    /// Después de esto nada más toca el motor, salvo las ondas en `running`.
    func stop() { debounce?.cancel(); ticker?.cancel(); ticker = nil; dirty = []; outbox.flush() }
    /// Avance de los audios que se están abriendo.
    func opening(add n: Int) { opening += n; show() }
    func openedOne() { opened += 1; show() }
    func openingDone(_ n: Int) { opening -= n; opened = max(0, opened - n); if opening == 0 { activity.text = nil; tick() } }

    private func pump() {
        let waiting = debounce != nil // mientras se siguen pidiendo cambios, solo pasa el canal abierto
        guard !waiting || eager, let engine else { return }
        while running.count < limit {
            let ready = dirty.filter { present.contains($0) && !running.contains($0) && !sending($0) && (!waiting || $0 == front) }
            guard let e = ready.min(by: { (rank($0), $0) < (rank($1), $1) }), let (p, c) = jobs[e], let w = waves[e] else { return }
            dirty.remove(e); running.insert(e)
            let version = w.version, moved = aligned.contains(e), tool = removedTool
            DispatchQueue.global(qos: .userInitiated).async {
                let out = engine.render(e, p, c, aligned: moved)
                if let tool { out?.removed = engine.removed(e, tool, p, c) }
                DispatchQueue.main.async { [weak self] in self?.done(e, version, out) }
            }
        }
    }
    private func rank(_ e: Int32) -> Int { e == front ? 0 : onScreen.contains(e) ? 1 : 2 }
    private func done(_ e: Int32, _ version: Int, _ out: Rendered?) {
        running.remove(e)
        // Sin resultado el canal cambió: ya está pedido de nuevo. Si no, se reintenta poco y queda la última onda.
        if let w = waves[e], w.version == version {
            if let out { w.drawn = version; w.data = out } else if w.tries < 2 { w.tries += 1; dirty.insert(e) }
        } else if eager, let out, let w = waves[e] { w.drawn = version; w.data = out } // arrastrando, lo último calculado ya se ve
        pump(); tick()
    }

    private func watch() {
        tick()
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                tick()
                if batchStart == nil, clearAt == nil { ticker = nil; return }
            }
        }
    }
    /// Marca los canales lentos y arma el texto de avance.
    private func tick() {
        let now = Date()
        var pending: Set<Int32> = []
        for e in present {
            guard let w = waves[e] else { continue }
            if running.contains(e) || dirty.contains(e) || aligning.contains(e) || sending(e) || engine?.isBusy(e) == true {
                pending.insert(e)
                if w.since == nil { w.since = now }
                let slow = now.timeIntervalSince(w.since!) >= Self.late
                if w.slow != slow { w.slow = slow }
            } else { w.since = nil; if w.slow { w.slow = false } }
        }
        if !pending.isEmpty {
            if batchStart == nil { batchStart = now; batch = []; shown = false }
            batch.formUnion(pending); batch.formIntersection(present)
            clearAt = nil
            if now.timeIntervalSince(batchStart!) >= Self.late {
                if !shown { shown = true; announce("Aplicando cambios") }
            }
        } else if batchStart != nil {
            batchStart = nil
            if shown { clearAt = now.addingTimeInterval(2); announce("Cambios aplicados") }
        }
        if let c = clearAt, now >= c { clearAt = nil; shown = false }
        show(pending.count)
    }
    private var left = 0
    private func show(_ pending: Int? = nil) {
        if let pending { left = pending }
        let text: String? = opening > 0 ? "Abriendo \(min(opened + 1, opening)) de \(opening)"
            : batchStart != nil && shown ? "Aplicando cambios, \(batch.count - left) de \(batch.count)"
            : clearAt != nil ? "Cambios aplicados" : nil
        if activity.text != text { activity.text = text }
        let busy = opening > 0 || batchStart != nil && shown
        if activity.busy != busy { activity.busy = busy }
    }
    private func announce(_ t: String) { AccessibilityNotification.Announcement(t).post() }
}
