import AppKit
import SwiftUI

/// Carpetas propias. Las pruebas cambian la raíz para no tocar ~/Music.
enum PipoFolders {
    nonisolated(unsafe) static var root = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appending(path: "PipoBox", directoryHint: .isDirectory)
    static var forDaw: URL { root.appending(path: "Para el DAW", directoryHint: .isDirectory) }
    static var received: URL { root.appending(path: "Recibidos", directoryHint: .isDirectory) }
}

/// Audios preparados para arrastrar al DAW. Muchos enlazan el archivo en vez de copiarlo:
/// lo entregado nunca se borra ni se reescribe; si cambió, sale con nombre nuevo.
@MainActor @Observable final class Daw {
    static let bits = 24
    var card = true
    private(set) var progress: (done: Double, total: Int)?
    private(set) var ready: (files: [URL], ids: [Int], stamp: String)?
    private(set) var error: String?
    @ObservationIgnored private var works: [Work] = []
    @ObservationIgnored private let model: DeskModel
    init(_ m: DeskModel) { model = m }

    var chosen: [Track] { model.tracks.filter { model.selected.contains($0.id) && $0.engineID != nil } }
    /// Todo lo que cambia el audio o el nombre de lo entregado.
    func stamp(_ tracks: [Track]) -> String {
        tracks.map { t in
            let v = t.chain.voices, on = t.chain.on
            let repair = "\(on.contains(.declick) ? v.declick : -1),\(on.contains(.bleed) ? "\(v.bleed) \(model.bleedFrom)" : "-"),\(on.contains(.align) ? "\(v.align) \(model.target(t)?.id ?? -1)" : "-")"
            return "\(t.id)|\(t.name)|\(t.url?.path ?? "")|\(AudioEngine.signature(t.chain.heard))|\(repair)|\(Matcher.mark(t.edits.filter(\.on)))"
        }.joined(separator: "\n")
    }
    /// Sirve lo preparado: mismos canales, mismos ajustes y los archivos siguen ahí.
    var current: [URL]? {
        guard let r = ready else { return nil }
        let t = r.ids == chosen.map(\.id) ? chosen : model.tracks.filter { r.ids.contains($0.id) }
        guard t.count == r.ids.count, r.ids.count == 1 || r.ids == chosen.map(\.id), stamp(t) == r.stamp, r.files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return r.files
    }
    var folder: URL {
        let name = model.file?.deletingPathExtension().lastPathComponent ?? Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        return PipoFolders.forDaw.appending(path: ExportNames.clean(name), directoryHint: .isDirectory)
    }
    func cancel() { works.forEach { $0.cancel() } }

    @discardableResult func prepare(_ only: Int? = nil) -> Task<Void, Never>? {
        let tracks = only.map { id in model.tracks.filter { $0.id == id && $0.engineID != nil } } ?? chosen
        guard progress == nil, !tracks.isEmpty, let engine = model.engine, !model.locked else { return nil }
        model.audition = false // lo no aplicado nunca sale
        error = nil; ready = nil; progress = (0, tracks.count); model.locked = true
        works = tracks.map { _ in Work() }
        return Task { await run(engine, tracks) }
    }
    private func run(_ engine: AudioEngine, _ tracks: [Track]) async {
        defer { progress = nil; model.locked = false }
        let stamp = stamp(tracks), folder = folder, fm = FileManager.default, works = works
        await model.settled { works.contains { $0.cancelled } }
        if works.contains(where: \.cancelled) { return }
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { self.error = "No se pudo crear la carpeta: \(error.localizedDescription)"; return }
        let parts = tracks.map { _ in folder.appending(path: ".parcial-\(UUID().uuidString).wav") }
        defer { parts.forEach { try? fm.removeItem(at: $0) } } // solo lo que quedó sin entregar
        var finished = 0, failed: [String] = []
        await Export.render(engine, Array(zip(tracks.compactMap(\.engineID), parts)), bits: Self.bits, works: works) { i, r in
            if case .failure(let e) = r { failed.append("\(tracks[i].name): \(e.text)") } else { finished += 1 }
        } progress: { progress = (works.reduce(0) { $0 + $1.done } / Double(works.count), tracks.count) }
        if works.contains(where: \.cancelled) { return }
        guard failed.isEmpty, finished == tracks.count else { error = failed.first ?? "No se pudo preparar."; return }
        var used: Set<String> = [], files: [URL] = []
        do { for (t, part) in zip(tracks, parts) { files.append(try Self.deliver(part, name: t.name, into: folder, used: &used)) } }
        catch { self.error = "No se pudo guardar: \(error.localizedDescription)"; return }
        ready = (files, tracks.map(\.id), stamp)
        AccessibilityNotification.Announcement("\(files.count) audios listos para arrastrar").post()
    }
    /// "Voz.wav", "Voz 2.wav"…: usa el que ya tenga exactamente ese contenido o el primero libre. Nunca pisa.
    static func deliver(_ part: URL, name: String, into folder: URL, used: inout Set<String>) throws -> URL {
        let fm = FileManager.default, base = ExportNames.clean(name)
        var n = 1
        while true {
            let candidate = n == 1 ? base : "\(base) \(n)", url = folder.appending(path: candidate + ".wav")
            n += 1
            if used.contains(ExportNames.key(candidate)) { continue }
            if !fm.fileExists(atPath: url.path) { try fm.moveItem(at: part, to: url) }
            else if !fm.contentsEqual(atPath: part.path, andPath: url.path) { continue }
            used.insert(ExportNames.key(candidate))
            return url
        }
    }
}

extension DeskModel {
    func startDaw() {
        guard canExport, export == nil else { return }
        let d = daw ?? Daw(self)
        daw = d; d.card = true
        if d.current == nil || d.ready?.ids != d.chosen.map(\.id) { d.prepare() }
    }
}

/// La tarjeta: avance, o los audios listos para arrastrar.
struct DawCard: View {
    @Environment(DeskModel.self) var model
    let daw: Daw
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Para el DAW").font(.headline); Spacer()
                Button { daw.cancel(); daw.card = false } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Color.soft).accessibilityLabel("Cerrar")
            }
            if model.pendingCount > 0 { note(model.pendingNote).foregroundStyle(Color.goldInk) }
            if let p = daw.progress {
                ProgressView(value: p.done).accessibilityLabel("Avance")
                HStack { note("Preparando \(p.total == 1 ? "1 audio" : "\(p.total) audios") en WAV de \(Daw.bits) bits"); Spacer(); Button("Cancelar") { daw.cancel() } }
            } else if let files = daw.current {
                let n = files.count
                VStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 26)).foregroundStyle(Color.goldInk)
                    Text(n == 1 ? "1 audio listo, arrastralo a tu DAW" : "\(n) audios listos, arrastralos a tu DAW").font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
                    note(n == 1 ? files[0].lastPathComponent : "Van en el orden de la mesa.")
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14).padding(.horizontal, 8)
                .background(Color.gold.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.goldInk.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                .overlay { FileDrag(files: files) }
                HStack { Spacer(); Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) } }
            } else {
                if let e = daw.error { note(e).foregroundStyle(Color.alert) }
                else { note(daw.ready == nil ? "Los canales elegidos se preparan como WAV." : "Cambiaron los ajustes o los canales elegidos. Lo ya entregado queda como estaba.") }
                let n = daw.chosen.count
                Button(n == 1 ? "Preparar 1 canal" : "Preparar \(n) canales") { daw.prepare() }.buttonStyle(GoldButtonStyle(wide: true)).disabled(n == 0 || model.locked)
            }
        }
        .padding(14).frame(width: 300).buttonStyle(QuietButtonStyle())
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.wash(0.18)))
        .shadow(color: .shade(), radius: 16, y: 6)
    }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
}

// MARK: Arrastre hacia afuera

/// Varios archivos reales a la vez, en orden y solo como copia (muchos DAW no aceptan promesas).
class FileDragView: NSView, NSDraggingSource {
    var files: [URL] = []
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    let operations: NSDragOperation = .copy
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { operations }
    static func items(_ files: [URL], at p: NSPoint) -> [NSDraggingItem] {
        files.enumerated().map { i, u in
            let item = NSDraggingItem(pasteboardWriter: u as NSURL), step = Double(min(i, 4)) * 4
            item.setDraggingFrame(NSRect(x: p.x - 16 + step, y: p.y - 16 - step, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: u.path))
            return item
        }
    }
    func drag(_ e: NSEvent) {
        guard !files.isEmpty else { return }
        beginDraggingSession(with: Self.items(files, at: convert(e.locationInWindow, from: nil)), event: e, source: self)
    }
    override func mouseDown(with e: NSEvent) {}
    override func mouseDragged(with e: NSEvent) { drag(e) }
}
struct FileDrag: NSViewRepresentable {
    let files: [URL]
    func makeNSView(context: Context) -> FileDragView { FileDragView() }
    func updateNSView(_ v: FileDragView, context: Context) { v.files = files }
}

/// Sobre el nombre de un canal: solo con ⌥ se queda con el ratón.
struct NameDrag: NSViewRepresentable {
    let model: DeskModel, id: Int
    func makeNSView(context: Context) -> NameDragView { NameDragView() }
    func updateNSView(_ v: NameDragView, context: Context) { v.model = model; v.id = id }
}
final class NameDragView: FileDragView {
    var model: DeskModel?, id = 0
    private var began = false
    override func hitTest(_ p: NSPoint) -> NSView? { NSEvent.modifierFlags.contains(.option) ? super.hitTest(p) : nil }
    override func mouseDown(with e: NSEvent) { began = false }
    /// Si ya está preparado se arrastra; si no, se prepara y queda en la tarjeta.
    override func mouseDragged(with e: NSEvent) {
        guard !began, let model, model.canExport, model.export == nil else { return }
        began = true
        let d = model.daw ?? Daw(model); model.daw = d
        if d.ready?.ids == [id], let f = d.current { files = f; drag(e) } else { d.card = true; d.prepare(id) }
    }
}

// MARK: Lo que llega

/// Recibe archivos y también «promesas» de archivo, como entregan algunos DAW.
struct IncomingDrop: NSViewRepresentable {
    let model: DeskModel
    func makeNSView(context: Context) -> IncomingView { IncomingView(model) }
    func updateNSView(_ v: IncomingView, context: Context) {}
}
final class IncomingView: NSView {
    private let model: DeskModel
    private let queue = OperationQueue()
    init(_ m: DeskModel) {
        model = m; super.init(frame: .zero)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil } // los clics pasan; el arrastre no los usa
    override func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { s.draggingSource is FileDragView ? [] : .copy }
    override func draggingUpdated(_ s: any NSDraggingInfo) -> NSDragOperation { draggingEntered(s) }
    override func performDragOperation(_ s: any NSDraggingInfo) -> Bool {
        guard !(s.draggingSource is FileDragView) else { return false }
        let board = s.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { take(urls); return true }
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty else { return false }
        // Cada entrega en su carpeta: nada se pisa.
        let folder = PipoFolders.received.appending(path: "\(Int(Date().timeIntervalSince1970 * 1000))", directoryHint: .isDirectory)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { model.message = "No se pudo recibir: \(error.localizedDescription)"; return false }
        let box = Received(promises.reduce(0) { $0 + max(1, $1.fileTypes.count) })
        for p in promises {
            p.receivePromisedFiles(atDestination: folder, operationQueue: queue) { [weak self] url, error in
                guard let all = box.add(error == nil ? url : nil) else { return }
                DispatchQueue.main.async { self?.take(all.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) }
            }
        }
        return true
    }
    private func take(_ urls: [URL]) {
        if urls.isEmpty { model.message = "No llegó ningún archivo." }
        else if let s = urls.first(where: { $0.pathExtension.lowercased() == SessionFile.ext }) { model.openChecked(s) }
        else { model.add(urls) }
    }
}
private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int, urls: [URL] = []
    init(_ n: Int) { left = n }
    /// La lista completa cuando llega el último.
    func add(_ u: URL?) -> [URL]? { lock.withLock { if let u { urls.append(u) }; left -= 1; return left == 0 ? urls : nil } }
}
