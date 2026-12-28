import SwiftUI

struct AmplifyTool: View {
    @Environment(DeskModel.self) var model
    @State private var peak = 100.0
    @AppStorage("ampEnDB") private var inDB = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PresetBar(store: \.amplify, value: \.gain, tool: .amplify)
            if inDB { SliderRow(label: "Amplification", range: -40...20, step: 0.1, unit: " dB", value: model.bind(\.gain)) }
            else {
                SliderRow(label: "Amplification", range: 1...400, step: 0.1, unit: " %",
                          value: Binding { Preview.lin(model.chain.gain) * 100 } set: { v in model.tune(\Chain.gain) { $0.gain = Preview.dB(v / 100) } })
            }
            Text("Calculate Normalization Values").foregroundStyle(Color.soft)
            HStack { Text("Peak Level"); NumberField(label: "Peak Level", range: 1...100, value: $peak); Text("%"); Spacer(); Button("Calculate Now") { model.normalize(toPercent: peak) } }
            Toggle("View all settings in dB", isOn: $inDB).toggleStyle(.checkbox)
        }
    }
}

struct EqualizerTool: View {
    @Environment(DeskModel.self) var model
    /// Frecuencias del Quick Filter a 48 kHz, de agudos a graves como en el preset.
    private static let hz = ["24K", "8K", "3.3K", "1.5K", "750", "375", "188", "94"]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PresetBar(store: \.eq, value: \.eq, tool: .equalizer)
            HStack(spacing: 0) {
                ForEach((0..<8).reversed(), id: \.self) { i in
                    Fader(label: Self.hz[i], range: -15...15, step: 0.1, unit: "", initial: 0, value: model.bind(\.eq.bands[i]))
                }
                Divider().frame(height: Fader.height)
                Fader(label: "Master", range: 0...200, step: 1, unit: "%", initial: 100, value: model.bind(\.eq.master))
            }
        }
    }
}
