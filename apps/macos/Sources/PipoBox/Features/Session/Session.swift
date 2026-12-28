import AppKit
import UniformTypeIdentifiers

/// Un canal en el archivo de sesión. Solo referencia el audio: nunca lo copia ni lo toca.
struct SessionTrack: Codable, Equatable {
    var path: String, relative: String?
    var name: String, group: Int, chain: Chain, mute: Bool, solo: Bool
    var edits: [Edit]?
    var phrasing: Phrasing?, oldAlign: Bool? // desde la versión 4; oldAlign: suena alineado a la manera de antes
    var cuts: [ClosedRange<Double>]?, soft: [ClosedRange<Double>]? // hasta la versión 2
    /// Lo que la sesión trae a la manera de antes.
    var old: Bool { edits == nil && (!(cuts ?? []).isEmpty || !(soft ?? []).isEmpty) || chain.autoSilence }

    /// Primero junto a la sesión (la carpeta pudo moverse entera); si no, la ruta completa. nil: falta.
    func url(from session: URL) -> URL? {
        let near = relative.map { URL(filePath: $0, relativeTo: session.deletingLastPathComponent()).standardizedFileURL }
        return [near, URL(filePath: path)].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
/// Lo que cuenta como cambio sin guardar.
struct SessionContent: Equatable { var tracks: [SessionTrack] = [], groups: [ChannelGroup] = [], guide: Int?, bleed: Int?, alignGuides: Bool? }
/// Canal cuyo audio no apareció; se conserva en su lugar.
struct Missing { let id: Int, position: Int, track: SessionTrack; var old = false }
struct SessionError: Error { let text: String }
enum SaveChoice { case save, discard, cancel }

/// Archivo .pipobox: JSON con número de versión.
struct SessionFile: Codable {
    static let version = 5, ext = "pipobox"
    static let type = UTType(filenameExtension: ext) ?? .json
    var version = SessionFile.version
    var tracks: [SessionTrack], groups: [ChannelGroup], guide: Int?, bleed: Int? // bleed: desde la versión 2
    var alignGuides: Bool? // desde la versión 5, con las guías de cada grupo en `groups`
    var zoom, offset, rowHeight: Double
    var layout, workspace: String

    init(_ c: SessionContent, at url: URL, zoom: Double, offset: Double, rowHeight: Double, layout: String, workspace: String) {
        tracks = c.tracks.map { var t = $0; t.relative = Self.relative(t.path, to: url.deletingLastPathComponent()); return t }
        groups = c.groups; guide = c.guide; bleed = c.bleed; alignGuides = c.alignGuides; self.zoom = zoom; self.offset = offset; self.rowHeight = rowHeight; self.layout = layout; self.workspace = workspace
    }
    static func relative(_ path: String, to folder: URL) -> String {
        let a = folder.standardizedFileURL.pathComponents, b = URL(filePath: path).standardizedFileURL.pathComponents
        let same = zip(a, b).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: a.count - same) + b.dropFirst(same)).joined(separator: "/")
    }
    func write(to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(self).write(to: url, options: .atomic)
    }
    static func read(_ url: URL) throws -> SessionFile {
        let data = try Data(contentsOf: url)
        struct Head: Decodable { let version: Int }
        let damaged = SessionError(text: "No se pudo abrir \(url.lastPathComponent): está dañado o no es una sesión de PipoBox. El archivo quedó como estaba.")
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else { throw damaged }
        guard head.version <= version else { throw SessionError(text: "\(url.lastPathComponent) se guardó con una versión más nueva de PipoBox. Actualizá la app para abrirlo. El archivo quedó como estaba.") }
        guard let f = try? JSONDecoder().decode(SessionFile.self, from: data),
              f.tracks.allSatisfy({ $0.chain.curve.points.count >= 2 && $0.chain.eq.bands.count == 8 && $0.path.hasPrefix("/")
                  && ($0.phrasing?.phrases ?? []).allSatisfy { [$0.src.lowerBound, $0.src.upperBound, $0.at.start, $0.at.end].allSatisfy(\.isFinite) && $0.src.lowerBound >= 0 && $0.at.end >= $0.at.start }
                  && ($0.edits ?? []).allSatisfy { $0.shape.end.isFinite && $0.shape.start.isFinite && $0.shape.end > $0.shape.start && $0.shape.start >= 0 } }) else { throw damaged }
        return f
    }
}

// MARK: Menú Archivo y preguntas

extension DeskModel {
    static func askUser() -> SaveChoice {
        let a = NSAlert()
        a.messageText = "¿Guardar los cambios de la sesión?"; a.informativeText = "Si no los guardás, se pierden."
        a.addButton(withTitle: "Guardar"); a.addButton(withTitle: "No guardar"); a.addButton(withTitle: "Cancelar")
        return switch a.runModal() { case .alertFirstButtonReturn: .save; case .alertSecondButtonReturn: .discard; default: .cancel }
    }
    /// true si se puede dejar la sesión actual.
    func proceed() -> Bool {
        guard dirty else { return true }
        return switch ask() { case .save: saveChecked(); case .discard: true; case .cancel: false }
    }
    @discardableResult func saveChecked() -> Bool { file.map { save(to: $0) } ?? saveAs() }
    @discardableResult func saveAs() -> Bool {
        guard canSave, !locked else { return false }
        let p = NSSavePanel()
        p.allowedContentTypes = [SessionFile.type]; p.nameFieldStringValue = file?.lastPathComponent ?? "Sesión.pipobox"
        return p.runModal() == .OK && p.url.map { save(to: $0) } ?? false
    }
    func newSession() { if free, proceed() { reset() } }
    func openChecked(_ url: URL) { if free, proceed() { Task { await open(url) } } }
    func chooseSession() {
        guard free, proceed() else { return }
        let p = NSOpenPanel(); p.allowedContentTypes = [SessionFile.type]
        if p.runModal() == .OK, let u = p.url { Task { await open(u) } }
    }
    func chooseMissingFolder() {
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.prompt = "Buscar"; p.message = "Carpeta donde están los audios que faltan"
        if p.runModal() == .OK, let u = p.url { Task { await locate(in: u) } }
    }
}
