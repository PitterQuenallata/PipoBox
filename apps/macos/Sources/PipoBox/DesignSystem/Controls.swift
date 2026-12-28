import SwiftUI

extension Double {
    /// Número con signo menos tipográfico.
    func text(_ digits: Int = 1) -> String {
        let s = String(format: "%.\(digits)f", abs(self))
        return (self < 0 && Double(s) != 0 ? "−" : "") + s
    }
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(hi, Swift.max(lo, self)) }
    var clock: String { let ms = Int((self * 1000).rounded()); return String(format: "%d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000) }
}

struct SliderRow: View {
    let label: String, range: ClosedRange<Double>, step: Double, unit: String
    @Binding var value: Double
    var digits: Int { step.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1 }
    var body: some View {
        VStack(spacing: 2) {
            HStack { Text(label); Spacer(); Text(value.text(digits) + unit).fontWeight(.semibold).monospacedDigit() }
            Slider(value: Binding { value } set: { value = ($0 / step).rounded() * step }, in: range).labelsHidden()
                .accessibilityLabel(label).accessibilityValue(value.text(digits) + unit)
        }
    }
}

struct NumberRow: View {
    let label: String
    var english = ""
    let range: ClosedRange<Double>, unit: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 8) {
            Text(label).lineLimit(1)
            if !english.isEmpty { Text(english).font(.system(size: 10)).foregroundStyle(Color.faint(0.7)).lineLimit(1) }
            Spacer()
            NumberField(label: label, range: range, value: $value)
            Text(unit).foregroundStyle(Color.soft).frame(width: 20, alignment: .leading)
        }
    }
}

struct NumberField: View {
    let label: String, range: ClosedRange<Double>
    @Binding var value: Double
    var body: some View {
        TextField(label, value: Binding { value } set: { value = $0.clamped(range.lowerBound, range.upperBound) },
                  format: .number.precision(.fractionLength(0...2)).grouping(.never))
            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 74)
    }
}

/// Selector segmentado del sistema, sin etiqueta visible.
struct Segments<T: Hashable>: View {
    let label: String, items: [T], title: (T) -> String
    @Binding var value: T
    var body: some View { Fixed(label: label, items: items, title: title, now: value, value: $value).equatable() }
    /// El control nativo es caro de actualizar: solo se rehace si cambia lo elegido.
    private struct Fixed: View, @MainActor Equatable {
        let label: String, items: [T], title: (T) -> String, now: T, value: Binding<T>
        static func == (a: Self, b: Self) -> Bool { a.now == b.now && a.items == b.items }
        var body: some View {
            Picker(label, selection: value) { ForEach(items, id: \.self) { Text(title($0)).tag($0) } }.pickerStyle(.segmented).labelsHidden()
        }
    }
}
