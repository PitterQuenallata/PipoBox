import SwiftUI

@main struct PipoBoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = DeskModel()

    var body: some Scene {
        Window("PipoBox", id: "mesa") {
            ChannelDeskView().environment(model).frame(minWidth: 1180, minHeight: 640).tint(.tintGold)
                .onAppear { delegate.start(model) }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) { FileButtons(model: model) }
            CommandGroup(replacing: .undoRedo) {
                UndoButtons(model: model)
            }
            CommandMenu("Visualización") { ViewCommands(model: model) }
            CommandMenu("Canales") {
                Button("Todos los canales") { model.show(.all) }.keyboardShortcut("1").disabled(model.count == 0)
                Button("Un canal") { model.show(.one) }.keyboardShortcut("2").disabled(model.count == 0)
                Divider()
                Button("Silenciar la selección") { if let r = model.range { model.silenceRange(in: [r.track]) } }.disabled(model.count == 0)
                Button("Mostrar u ocultar herramientas") { model.showTools.toggle() }.keyboardShortcut("t")
                Button("Minimizar o mostrar la barra de canales") { model.railMini.toggle() }.keyboardShortcut("l")
                Button("Arrastrar al DAW") { model.startDaw() }.disabled(!model.canExport)
                Divider()
                Button("Atajos de teclado (?)") { model.showHelp = true }
            }
            CommandMenu("Transporte") {
                Button("Reproducir o pausar (Espacio)") { model.togglePlay() }.disabled(model.count == 0)
                Button("Al inicio (Retorno)") { model.rewind() }.disabled(model.count == 0)
                Divider()
                Button("Original o procesado") { model.listen = model.listen == .original ? .processed : .original }.keyboardShortcut("b").disabled(model.count == 0)
                Button("Acercar") { model.zoom(by: 2) }.keyboardShortcut("+").disabled(model.count == 0)
                Button("Alejar") { model.zoom(by: 0.5) }.keyboardShortcut("-").disabled(model.count == 0)
            }
        }
        Settings { SettingsView().environment(model) }
    }
}

private struct ViewCommands: View {
    @Bindable var model: DeskModel
    var body: some View {
        Toggle("Vista clásica", isOn: $model.classic).keyboardShortcut("3")
        Picker("Tema", selection: $model.theme) { ForEach(ThemeChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
    }
}

private struct FileButtons: View {
    let model: DeskModel
    var body: some View {
        Button("Nueva sesión") { model.newSession() }.keyboardShortcut("n")
        Button("Abrir…") { model.chooseSession() }.keyboardShortcut("o", modifiers: [.command, .shift])
        Button("Agregar audios…") { model.importing = true }.keyboardShortcut("o")
        Divider()
        Button("Guardar") { model.saveChecked() }.keyboardShortcut("s").disabled(!model.canSave)
        Button("Guardar como…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!model.canSave)
        if !model.missing.isEmpty { Button("Buscar audios que faltan…") { model.chooseMissingFolder() } }
        Divider()
        Button("Exportar…") { model.startExport() }.keyboardShortcut("e").disabled(!model.canExport)
    }
}

/// Pregunta antes de cerrar la ventana; el resto lo sigue atendiendo SwiftUI.
private final class CloseGuard: NSObject, NSWindowDelegate {
    private let original: (any NSObjectProtocol)?, allow: @MainActor () -> Bool
    init(_ original: NSWindowDelegate?, allow: @escaping @MainActor () -> Bool) { self.original = original; self.allow = allow }
    override func responds(to s: Selector!) -> Bool { super.responds(to: s) || original?.responds(to: s) == true }
    override func forwardingTarget(for s: Selector!) -> Any? { original?.responds(to: s) == true ? original : super.forwardingTarget(for: s) }
    @MainActor func windowShouldClose(_ w: NSWindow) -> Bool { allow() && (original as? NSWindowDelegate)?.windowShouldClose?(w) ?? true }
}

private struct UndoButtons: View {
    let model: DeskModel
    var body: some View {
        Button("Deshacer") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
        Button("Rehacer") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: Any?
    private weak var model: DeskModel?
    private var closeGuard: CloseGuard?, pending: URL?
    /// Pruebas y capturas: la app no se activa, no toma el foco ni recibe teclas, y no pregunta nada.
    private let quiet = ["--prueba", "--sesion", "--captura", "--medir"].contains(where: CommandLine.arguments.contains)
    func application(_ app: NSApplication, open urls: [URL]) {
        guard let u = urls.first(where: { $0.pathExtension.lowercased() == SessionFile.ext }) else { return }
        if let model { DispatchQueue.main.async { model.openChecked(u) } } else { pending = u }
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !model.proceed() else { model?.discard(); return .terminateNow }
        return .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { model?.shutdown() }
    func applicationWillFinishLaunching(_ n: Notification) {
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"]) // los argumentos de desarrollo no son archivos
        NSApp.setActivationPolicy(quiet ? .accessory : .regular)
        NSApp.appearance = DeskModel.savedTheme.appearance // antes de la primera ventana
    }
    func applicationDidResignActive(_ n: Notification) { model?.holdBefore(false) } // la tecla se pudo soltar en otra app
    func applicationDidFinishLaunching(_ n: Notification) { if !quiet { NSApp.activate(ignoringOtherApps: true) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }

    func start(_ model: DeskModel) {
        guard monitor == nil else { return }
        self.model = model
        // Pruebas, capturas y mediciones nunca escriben en ~/Music.
        if quiet { PipoFolders.root = FileManager.default.temporaryDirectory.appending(path: "pipobox-musica-\(getpid())", directoryHint: .isDirectory) }
        if quiet {
            model.ask = { .discard }
            _ = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "pruebas") // que no la duerman por estar atrás
            // Apariencia para capturas y mediciones; no se guarda.
            let a = CommandLine.arguments
            func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
            if let t = value("--tema").flatMap(ThemeChoice.init(rawValue:)) { model.theme = t }
            if a.contains("--clasica") { model.classic = true }
            if value("--regla") == "%" { model.rulerUnit = .percent }
        }
        model.applyTheme()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .scrollWheel]) { e in MainActor.assumeIsolated { Self.handle(e, model) } ? nil : e }
        // Sin esto el primer nombre arranca en edición y la barra espaciadora no reproduce.
        DispatchQueue.main.async { [self] in
            NSApp.windows.forEach { $0.makeFirstResponder(nil) }
            if let w = NSApp.windows.first(where: { $0.styleMask.contains(.titled) }) {
                if quiet { w.ignoresMouseEvents = true; w.orderBack(nil) }
                closeGuard = CloseGuard(w.delegate) { model.proceed() ? { model.discard(); return true }() : false }
                w.delegate = closeGuard
            }
            if let u = pending { pending = nil; model.openChecked(u) }
        }
        if CommandLine.arguments.contains("--prueba") { Task { await SelfTest.run(model) } }
        else if let i = CommandLine.arguments.firstIndex(of: "--sesion") { Task { await SelfTest.session(model, CommandLine.arguments.dropFirst(i + 1).first) } }
        if CommandLine.arguments.contains("--medir") { Benchmark.run(model) }
        Snapshot.runIfAsked(model)
    }
    /// Con Alinear abierto: revisar, correr la frase elegida, dividirla y quitar puntos.
    static func alignKey(_ e: NSEvent, _ m: DeskModel) -> Bool {
        let f = e.modifierFlags
        guard f.intersection([.command, .control]).isEmpty else { return false }
        if f.contains(.option) {
            guard e.keyCode == 123 || e.keyCode == 124, m.pickedPhrase != nil else { return false }
            m.nudge((e.keyCode == 123 ? -1 : 1) * (f.contains(.shift) ? 1 : 5)); return true
        }
        switch e.keyCode {
        case 45: m.reviewStep(f.contains(.shift) ? -1 : 1) // N
        case 11 where m.layout == .one: m.splitAtCursor() // B
        case 51, 117: return m.removePickedPoint()
        case 53: if m.align_.review != nil { m.endReview() } else { return false }
        default: return false
        }
        return true
    }
    /// Los atajos, fuera de los campos de texto, y la rueda (ver `Shortcut.table`).
    private static func handle(_ e: NSEvent, _ m: DeskModel) -> Bool {
        if e.type == .keyUp { if e.keyCode == 0, m.holding { m.holdBefore(false); return true }; return false }
        guard let w = e.window, w === NSApp.mainWindow, w.delegate is CloseGuard, w.attachedSheet == nil else { return false }
        if e.type == .scrollWheel {
            let k = e.hasPreciseScrollingDeltas ? 1.0 : 8, dx = e.scrollingDeltaX * k, dy = e.scrollingDeltaY * k, f = e.modifierFlags
            // Control o ⌘: zoom en el puntero. ⌥: alto. Shift o de lado: izquierda y derecha.
            if f.contains(.command) || f.contains(.control) { m.zoom(by: exp((dy != 0 ? dy : dx) * 0.01), at: TimeSpaces.time(e)); return true }
            if f.contains(.option) { m.rowHeight = (m.rowHeight + dy * 0.3).clamped(DeskModel.heights.lowerBound, DeskModel.heights.upperBound); return true }
            let shift = f.contains(.shift)
            guard shift || abs(dx) > abs(dy) else { return false }
            m.setOffset(m.offset - (shift && dx == 0 ? dy : dx) * m.span / 900); return true
        }
        guard !(w.firstResponder is NSTextView) else { return false }
        let f = e.modifierFlags
        if m.alignOpen, Self.alignKey(e, m) { return true }
        if let s = Shortcut.from(key: e.keyCode, chars: e.charactersIgnoringModifiers ?? "", command: f.contains(.command), option: f.contains(.option), control: f.contains(.control)) { return m.perform(s) }
        guard f.intersection([.command, .control, .option]).isEmpty else { return false }
        switch e.keyCode {
        case 0 where m.classic: if !e.isARepeat { m.holdBefore(true) } // A: antes
        case 49: if !e.isARepeat { m.togglePlay() }
        case 36, 76: m.rewind()
        case 51, 117: // Suprimir: silencia la selección y, sin selección, borra lo elegido
            if let r = m.range { m.silenceRange(in: [r.track]) } else if m.silenceOpen, !m.chosenEdits.isEmpty { m.deleteEdits(m.chosenEdits) } else { return false }
        case 125, 126: guard m.silenceOpen, !(m.editTrack?.edits.isEmpty ?? true) else { return false }; m.step(e.keyCode == 125 ? 1 : -1)
        case 53: if m.zoomTool { m.zoomTool = false } else if m.hearing != nil { m.hearing = nil } else if m.range != nil { m.range = nil } else { guard m.silenceOpen, !m.chosenEdits.isEmpty else { return false }; m.chosenEdits = [] }
        default:
            // 0 a 4 comparan compresores, con Compresión abierta.
            guard m.openTool == .dynamics, m.workspace == .classic, m.showTools, m.count > 0,
                  let n = e.charactersIgnoringModifiers.flatMap({ Int($0) }), DynamicsModel.compared.indices.contains(n) else { return false }
            m.compare(DynamicsModel.compared[n])
        }
        return true
    }
}
