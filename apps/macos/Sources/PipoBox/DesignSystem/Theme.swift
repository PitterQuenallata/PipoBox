import SwiftUI

/// Tema de la app. Se aplica a toda la app: menús y hojas lo siguen.
enum ThemeChoice: String, CaseIterable {
    case dark = "Oscuro", light = "Claro", system = "Sistema"
    var appearance: NSAppearance? { self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

extension NSColor {
    convenience init(hex: UInt32, _ alpha: Double = 1) {
        self.init(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
    }
    /// Un color que cambia con la apariencia de quien lo dibuja.
    static func dynamic(_ dark: NSColor, _ light: NSColor) -> NSColor { NSColor(name: nil) { $0.isDark ? dark : light } }
}

/// Único lugar donde se definen los colores (para AppKit y, abajo, para SwiftUI). El dorado se reserva para la acción principal y la curva.
enum Palette {
    private static func pair(_ d: UInt32, _ l: UInt32) -> NSColor { .dynamic(NSColor(hex: d), NSColor(hex: l)) }
    static let gold = NSColor(hex: 0xE9BF62), onGold = NSColor(hex: 0x1B1608) // relleno: igual en los dos temas
    static let goldInk = pair(0xE9BF62, 0x765607)   // dorado como texto o línea
    static let tintGold = pair(0xE9BF62, 0xA87C14)  // controles del sistema
    static let well = pair(0x0B0B0D, 0xF8F6F1)      // fondo de las ondas
    static let surface = pair(0x1B1B1E, 0xEDEAE3)   // cabeceras y reglas
    static let raised = pair(0x2B2B2F, 0xDDD9CF)    // canal elegido
    static let soft = pair(0xB4B8BC, 0x54524B)      // texto secundario
    static let text = pair(0xFFFFFF, 0x1B1B1E)
    static let alert = pair(0xFF6A4D, 0xB3261E)     // avisos como texto
    static let meter = pair(0x3FE3A8, 0x14946A)
    static let proposal = pair(0x6FE6FF, 0x006479)  // lo propuesto y todavía sin aplicar
    /// Velo sobre el fondo: blanco en oscuro, negro (más suave) en claro.
    static func wash(_ a: Double) -> NSColor { .dynamic(NSColor(hex: 0xFFFFFF, a), NSColor(hex: 0x000000, a * 0.7)) }
    /// Versión de un color de grupo que se lee sobre fondo claro.
    static func readable(_ hex: UInt32) -> UInt32 {
        var c = [Double(hex >> 16 & 255), Double(hex >> 8 & 255), Double(hex & 255)]
        while luminance(c) > 0.2 { c = c.map { $0 * 0.95 } }
        return UInt32(c[0]) << 16 | UInt32(c[1]) << 8 | UInt32(c[2])
    }
    /// Luminancia relativa (WCAG) de componentes de 0 a 255.
    static func luminance(_ c: [Double]) -> Double {
        let l = c.map { v -> Double in let x = v / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
    static func group(_ hex: UInt32) -> NSColor { pair(hex, readable(hex)) }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let gold = Color(nsColor: Palette.gold), onGold = Color(nsColor: Palette.onGold)
    static let goldInk = Color(nsColor: Palette.goldInk), tintGold = Color(nsColor: Palette.tintGold)
    static let well = Color(nsColor: Palette.well), surface = Color(nsColor: Palette.surface), raised = Color(nsColor: Palette.raised)
    static let soft = Color(nsColor: Palette.soft), text = Color(nsColor: Palette.text), alert = Color(nsColor: Palette.alert)
    static let hair = wash(0.1)
    static let mute = Color(hex: 0xFF6A4D), solo = Color(hex: 0xFFD84D) // rellenos con texto negro
    static let meter = Color(nsColor: Palette.meter), proposal = Color(nsColor: Palette.proposal)
    static func wash(_ a: Double) -> Color { Color(nsColor: Palette.wash(a)) }
    /// Fondo hundido (listas y selectores).
    static func inset(_ a: Double = 0.28) -> Color { Color(nsColor: .dynamic(NSColor(hex: 0, a), NSColor(hex: 0, a * 0.22))) }
    static func shade(_ a: Double = 0.5) -> Color { Color(nsColor: .dynamic(NSColor(hex: 0, a), NSColor(hex: 0, a * 0.4))) }
    /// Texto aún más tenue, solo en oscuro: en claro dejaría de leerse.
    static func faint(_ a: Double) -> Color { Color(nsColor: .dynamic(NSColor(hex: 0xB4B8BC, a), Palette.soft)) }
}

extension View {
    /// Vidrio solo en lo que flota sobre las ondas. Antes de macOS 26, material estándar.
    @ViewBuilder func glassPanel(_ radius: CGFloat) -> some View {
        let s = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *) { glassEffect(.regular, in: s) }
        else { background(.regularMaterial, in: s).overlay(s.strokeBorder(Color.hair)) }
    }
}

/// Acciones secundarias, sin dorado.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.fontWeight(.medium).lineLimit(1).padding(.horizontal, 13).frame(minHeight: 28)
            .foregroundStyle(.primary).opacity(enabled ? 1 : 0.4)
            .background(Color.wash(c.isPressed ? 0.24 : 0.12), in: Capsule()).contentShape(Capsule())
    }
}

/// Acción principal: una por zona.
struct GoldButtonStyle: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.fontWeight(.semibold).lineLimit(1)
            .padding(.horizontal, 16).frame(maxWidth: wide ? .infinity : nil, minHeight: 32)
            .foregroundStyle(enabled ? Color.onGold : .secondary)
            .background(enabled ? Color.gold : Color.wash(0.08), in: Capsule())
            .brightness(c.isPressed ? -0.12 : 0)
            .contentShape(Capsule())
    }
}
