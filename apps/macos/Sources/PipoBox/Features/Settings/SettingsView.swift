import SwiftUI

/// Ajustes (⌘,): todo cambia al instante y se recuerda.
struct SettingsView: View {
    @Environment(DeskModel.self) var model
    var body: some View {
        TabView {
            Form {
                Picker("Tema", selection: model.two(\.theme)) { ForEach(ThemeChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Picker("Vista de onda", selection: model.two(\.classic)) { Text("Detallada").tag(false); Text("Clásica").tag(true) }.pickerStyle(.segmented)
                Picker("Unidad de la regla Clásica", selection: model.two(\.rulerUnit)) { ForEach(RulerUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            }
            .formStyle(.grouped).scrollDisabled(true)
            .tabItem { Label("Apariencia", systemImage: "paintpalette") }
        }
        .frame(width: 480, height: 220).tint(.tintGold)
    }
}
