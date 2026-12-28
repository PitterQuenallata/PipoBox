import SwiftUI

/// Hoja de exportar: opciones, avance y resultado. Mientras está abierta no se puede editar.
struct ExportSheet: View {
    @Environment(DeskModel.self) var model
    let export: Export
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3.weight(.semibold))
            switch export.phase {
            case .setup: setup
            case .running: running
            case .finished: finished
            }
        }
        .padding(22).frame(width: 480).buttonStyle(QuietButtonStyle())
        .interactiveDismissDisabled(export.phase == .running)
        .confirmationDialog(export.clash == 1 ? "1 archivo ya existe en la carpeta" : "\(export.clash) archivos ya existen en la carpeta",
                            isPresented: Binding { export.clash > 0 } set: { if !$0 { export.clash = 0 } }) {
            Button("Reemplazar", role: .destructive) { export.start(keepBoth: false) }
            Button("Conservar ambos") { export.start(keepBoth: true) }
            Button("Cancelar", role: .cancel) {}
        }
    }
    private var title: String {
        switch export.phase {
        case .setup: "Exportar"
        case .running: "Exportando"
        case .finished: export.cancelled ? "Exportación cancelada" : "Exportación terminada"
        }
    }

    @ViewBuilder private var setup: some View {
        @Bindable var e = export
        let n = export.chosen.count
        row("Canales") {
            Segments(label: "Canales", items: Export.Which.allCases, title: \.rawValue, value: $e.which)
            note(n == 0 ? "No hay canales para exportar así." : n == 1 ? "Sale 1 canal en WAV." : "Salen \(n) canales en WAV.")
        }
        row("Bits") {
            Segments(label: "Bits", items: [16, 24, 32], title: { $0 == 32 ? "32 flotante" : "\($0)" }, value: $e.bits)
        }
        row("Carpeta") {
            HStack(spacing: 10) {
                Text(export.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Sin elegir")
                    .foregroundStyle(export.folder == nil ? Color.soft : .primary).lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).help(export.folder?.path ?? "")
                Button("Elegir carpeta…") { export.chooseFolder() }.fixedSize()
            }
            if export.proposed { note("Es la carpeta de los originales: salen en la subcarpeta PipoBox.") }
        }
        if model.pendingCount > 0 { note(model.pendingNote).foregroundStyle(Color.goldInk) }
        HStack {
            Spacer()
            Button("Cancelar") { model.export = nil }.keyboardShortcut(.cancelAction)
            Button("Exportar") { export.request() }.buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction).disabled(export.folder == nil || n == 0)
        }
    }

    @ViewBuilder private var running: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: export.total).accessibilityLabel("Avance total")
            note("\(export.items.filter { $0.state != .waiting }.count) de \(export.items.count)")
        }
        list(Double(export.items.count) * 28 + 12) {
            ForEach(export.items) { i in
                HStack(spacing: 10) {
                    Text(i.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(i.name)
                    ProgressView(value: i.done).frame(width: 110).accessibilityLabel(i.name)
                }
            }
        }
        HStack { Spacer(); Button("Cancelar") { export.cancel() }.keyboardShortcut(.cancelAction).disabled(export.cancelled) }
    }

    @ViewBuilder private var finished: some View {
        let ok = export.written.count, total = export.items.count
        let failed = export.items.compactMap { i in if case .failed(let why) = i.state { (name: i.name, why: why) } else { nil } }
        Text(export.cancelled ? "Quedaron \(ok) de \(total) archivos completos; ninguno a medias." : ok == 1 ? "Salió 1 de \(total)." : "Salieron \(ok) de \(total).")
        if !failed.isEmpty || !export.clipped.isEmpty {
            list(Double(failed.count * 42 + export.clipped.count * 25) + (failed.isEmpty ? 0 : 30) + (export.clipped.isEmpty ? 0 : 60)) {
                if !failed.isEmpty {
                    Text("Fallaron \(failed.count)").fontWeight(.semibold).foregroundStyle(Color.alert)
                    ForEach(failed, id: \.name) { f in VStack(alignment: .leading) { Text(f.name); note(f.why) } }
                }
                if !export.clipped.isEmpty {
                    Text(export.clipped.count == 1 ? "1 saturó" : "\(export.clipped.count) saturaron").fontWeight(.semibold).foregroundStyle(Color.alert)
                    note("Bajá la ganancia esos dB o exportá en 32 flotante.")
                    ForEach(export.clipped, id: \.name) { c in
                        HStack { Text(c.name).lineLimit(1).truncationMode(.middle); Spacer(); Text("+\(c.db.text(c.db < 0.1 ? 2 : 1)) dB").monospacedDigit() }
                    }
                }
            }
        }
        HStack {
            Spacer()
            if ok > 0 { Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting(export.written) } }
            Button("Cerrar") { model.export = nil }.buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }

    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) { Text(t).fontWeight(.medium); c() }
    }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
    /// Alto justo para lo que tiene, con tope.
    private func list<C: View>(_ height: Double, @ViewBuilder _ c: () -> C) -> some View {
        ScrollView { VStack(alignment: .leading, spacing: 8) { c() }.padding(10) }
            .frame(height: min(220, height)).background(Color.inset(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
