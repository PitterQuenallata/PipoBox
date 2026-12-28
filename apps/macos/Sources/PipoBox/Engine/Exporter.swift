import AppKit
import SwiftUI

/// Nombres de archivo a partir de los nombres de canal.
enum ExportNames {
    static func clean(_ name: String) -> String {
        var s = String(name.trimmingCharacters(in: .whitespacesAndNewlines).map { c in c == "/" || c == ":" || c == "\\" || c.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } ? "-" : c })
        while s.hasPrefix(".") { s.removeFirst() }
        while s.utf8.count > 200 { s.removeLast() } // el sistema admite 255 bytes, con ".wav" y número
        return s.isEmpty ? "Canal" : s
    }
    static func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    /// "Voz", "Voz 2", "Voz 3": sin distinguir mayúsculas ni pisar lo que ya está en `taken`.
    static func unique(_ names: [String], taken: Set<String> = []) -> [String] {
        var used = Set(taken.map(key))
        return names.map { raw in
            let base = clean(raw)
            var name = base, n = 2
            while used.contains(key(name)) { name = "\(base) \(n)"; n += 1 }
            used.insert(key(name))
            return name
        }
    }
}

/// Una exportación: lo elegido en la hoja, el avance y el resultado.
@MainActor @Observable final class Export: Identifiable {
    enum Which: String, CaseIterable { case all = "Todos", chosen = "Elegidos", audible = "Los que suenan" }
    enum Phase { case setup, running, finished }
    struct Item: Identifiable { let id: Int, name: String; var done = 0.0, state = State.waiting }
    enum State: Equatable { case waiting, ok, failed(String), cancelled }

    var which = Which.all
    var bits = 24
    private(set) var folder: URL?
    private(set) var proposed = false // se propuso la subcarpeta por no escribir entre los originales
    private(set) var phase = Phase.setup
    private(set) var items: [Item] = []
    private(set) var clipped: [(name: String, db: Double)] = []
    private(set) var written: [URL] = []
    private(set) var cancelled = false
    var clash = 0 // archivos que ya existen: se pregunta una vez
    @ObservationIgnored private let model: DeskModel
    @ObservationIgnored private var works: [Work] = []
    let id = UUID()

    init(_ m: DeskModel) { model = m }

    var chosen: [Track] {
        model.tracks.filter { t in
            t.engineID != nil && (which == .all || which == .chosen && model.selected.contains(t.id) || which == .audible && model.audible(t))
        }
    }
    var total: Double { items.isEmpty ? 0 : items.reduce(0) { $0 + $1.done } / Double(items.count) }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        let id = { (u: URL) in try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        guard let x = id(a), let y = id(b) else { return false }
        return x.isEqual(y)
    }
    func setFolder(_ u: URL) {
        proposed = model.tracks.contains { $0.url.map { Self.same($0.deletingLastPathComponent(), u) } ?? false }
        folder = proposed ? u.appending(path: "PipoBox", directoryHint: .isDirectory) : u
    }
    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.prompt = "Elegir"; p.message = "Carpeta para los audios exportados"
        if p.runModal() == .OK, let u = p.url { setFolder(u) }
    }
    /// Nombres (sin extensión) de lo que ya hay en el destino.
    private func existing() -> Set<String> {
        let all = folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        return Set(all.filter { ($0 as NSString).pathExtension.lowercased() == "wav" }.map { ($0 as NSString).deletingPathExtension })
    }
    /// Botón Exportar: si hay archivos con esos nombres, pregunta antes.
    func request() {
        let there = Set(existing().map(ExportNames.key))
        clash = ExportNames.unique(chosen.map(\.name)).filter { there.contains(ExportNames.key($0)) }.count
        if clash == 0 { start(keepBoth: false) }
    }
    @discardableResult func start(keepBoth: Bool) -> Task<Void, Never>? {
        let tracks = chosen
        guard phase == .setup, let folder, !tracks.isEmpty, let engine = model.engine else { return nil }
        model.audition = false // lo no aplicado nunca sale
        clash = 0; phase = .running; model.locked = true
        let names = ExportNames.unique(tracks.map(\.name), taken: keepBoth ? existing() : [])
        items = names.enumerated().map { Item(id: $0.offset, name: $0.element) }
        works = names.map { _ in Work() }
        return Task { await run(engine, tracks.compactMap(\.engineID), folder) }
    }
    func cancel() {
        guard phase == .running else { return }
        cancelled = true; works.forEach { $0.cancel() }
    }

    private func run(_ engine: AudioEngine, _ ids: [Int32], _ folder: URL) async {
        defer { phase = .finished; model.locked = false }
        await model.settled { cancelled } // que el motor tenga todos los ajustes
        if cancelled { for i in items.indices { items[i].state = .cancelled }; return }
        let fm = FileManager.default, made = !fm.fileExists(atPath: folder.path)
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { for i in items.indices { items[i].state = .failed("No se pudo crear la carpeta: \(error.localizedDescription)") }; return }

        let urls = items.map { folder.appending(path: $0.name + ".wav") }, bits = bits
        await Self.render(engine, Array(zip(ids, urls)), bits: bits, works: works) { i, r in
            switch r {
            case .success(let peak):
                items[i].state = .ok; items[i].done = 1; written.append(urls[i])
                if bits < 32, peak > 1 { clipped.append((items[i].name, 20 * log10(Double(peak)))) }
            case .failure(let e): items[i].state = works[i].cancelled ? .cancelled : .failed(e.text)
            }
        } progress: {
            for i in items.indices where items[i].state == .waiting && items[i].done != works[i].done { items[i].done = works[i].done }
        }
        let order = items.map(\.name) // en el orden de la mesa, no en el que terminaron
        clipped.sort { order.firstIndex(of: $0.name)! < order.firstIndex(of: $1.name)! }
        if made, written.isEmpty, (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
        AccessibilityNotification.Announcement(cancelled ? "Exportación cancelada" : "Exportación terminada").post()
    }
}

extension Export {
    /// Exporta varios canales a la vez. `done` llega por cada uno; `progress`, cada tanto. También lo usa «Arrastrar al DAW».
    static func render(_ engine: AudioEngine, _ jobs: [(Int32, URL)], bits: Int, works: [Work], done: (Int, Result<Float, EngineError>) -> Void, progress: () -> Void) async {
        let queue = OperationQueue(), box = Results()
        queue.maxConcurrentOperationCount = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
        queue.qualityOfService = .userInitiated
        for (i, (e, url)) in jobs.enumerated() {
            let work = works[i]
            queue.addOperation {
                if work.cancelled { return box.put(i, .failure(EngineError(text: "Cancelado"))) }
                do { box.put(i, .success(try engine.export(e, to: url, bits: bits, work))) }
                catch { box.put(i, .failure(error as? EngineError ?? EngineError(text: error.localizedDescription))) }
            }
        }
        var left = jobs.count
        while left > 0 {
            try? await Task.sleep(for: .milliseconds(60))
            for (i, r) in box.take() { left -= 1; done(i, r) }
            progress()
        }
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var new: [(Int, Result<Float, EngineError>)] = []
    func put(_ i: Int, _ r: Result<Float, EngineError>) { lock.withLock { new.append((i, r)) } }
    func take() -> [(Int, Result<Float, EngineError>)] { lock.withLock { defer { new = [] }; return new } }
}
