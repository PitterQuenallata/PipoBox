import Foundation

/// Los arreglos de un canal: clics, filtración y alineación. Sin esto, suena el original.
struct Repair: Equatable, Sendable {
    var declick = 0.0, bleed: Int32?, bleedAmount = 0.0, guide: Int32?, amount = 0.0
}
/// Lo que hizo el motor.
struct Repaired: Equatable, Sendable { var to: Repair, clicks = 0, removed = 0.0 }

/// Lleva el motor al último estado pedido: en segundo plano, uno por canal y cancelando lo viejo.
@MainActor final class Aligner {
    static let wait = 0.4 // mientras se mueve el control no se calcula
    let limit = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    var engine: AudioEngine?
    var changed: (Set<Int32>) -> Void = { _ in } // los que faltan
    var done: (Int32, Repaired?) -> Void = { _, _ in } // cambió su audio; nil: volvió al original
    var report: (String) -> Void = { _ in }
    private var wanted: [Int32: Repair] = [:], failed: [Int32: Repair] = [:]
    private(set) var applied: [Int32: Repair] = [:] // lo que tiene el motor
    private(set) var running: [Int32: (to: Repair?, work: Work)] = [:]
    private var present: Set<Int32> = [], known: Set<Int32> = []
    private var debounce: Task<Void, Never>?
    private var errors: [String] = []

    /// Lo que se busca: lo pedido, o el original si eso ya falló.
    private func goal(_ e: Int32) -> Repair? { wanted[e].flatMap { $0 == failed[e] ? nil : $0 } }
    var pending: Set<Int32> { present.filter { goal($0) != applied[$0] || running[$0] != nil } }

    /// Devuelve los canales cuyo pedido cambió.
    func want(_ all: [Int32: Repair], present p: Set<Int32>, known k: Set<Int32>) -> [Int32] {
        let new = p.filter { all[$0] != wanted[$0] }, back = p.subtracting(present)
        present = p; known = k.union(p)
        for e in new { wanted[e] = all[e]; failed[e] = nil }
        for (e, job) in running where p.contains(e) && job.to != goal(e) { job.work.cancel() }
        if !new.isEmpty || !back.isEmpty {
            debounce?.cancel()
            debounce = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.wait))
                guard !Task.isCancelled, let self else { return }
                debounce = nil; pump()
            }
        }
        changed(pending)
        return Array(new)
    }
    func forget(_ e: Int32) { running[e]?.work.cancel(); wanted[e] = nil; applied[e] = nil; failed[e] = nil; known.remove(e) }
    /// Al salir: nada nuevo y lo que corre se cancela.
    func stop() { debounce?.cancel(); present = []; for job in running.values { job.work.cancel() } }

    private func pump() {
        guard debounce == nil, let engine else { return }
        for e in pending.sorted() where running.count < limit && running[e] == nil {
            let to = goal(e), work = Work()
            running[e] = (to, work)
            DispatchQueue.global(qos: .userInitiated).async {
                var error: String?, out: Repaired?
                do { let r = try engine.repair(e, to, work); out = to.map { Repaired(to: $0, clicks: Int(r.clicks), removed: r.bleed_removed_db) } }
                catch let x { error = (x as? EngineError)?.text ?? "\(x)" }
                DispatchQueue.main.async { [weak self, out, error] in self?.finish(e, to, work, out, error) }
            }
        }
    }
    private func finish(_ e: Int32, _ to: Repair?, _ work: Work, _ out: Repaired?, _ error: String?) {
        running[e] = nil
        if known.contains(e) { // si se quitó mientras tanto, no importa
            if error == nil { applied[e] = to; done(e, out) }
            else if !work.cancelled {
                if let to { failed[e] = to } else { applied[e] = nil } // no se reintenta sin fin
                errors.append(error!)
            }
        }
        pump(); changed(pending)
        if pending.isEmpty, !errors.isEmpty { // un solo aviso
            let n = errors.count, why = Set(errors).sorted().prefix(3).joined(separator: "\n")
            errors = []
            report((n == 1 ? "No se pudo arreglar 1 canal: queda sin arreglar." : "No se pudieron arreglar \(n) canales: quedan sin arreglar.") + "\n" + why)
        }
    }
}
