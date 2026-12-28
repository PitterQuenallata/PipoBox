import AppKit

/// Cuentas de tiempo, zoom, tramos y atajos. Todo puro, para probarlo.
enum TimeMap {
    static let minZoom = 0.25, minSpan = 0.002 // 2 ms: unas 100 muestras
    static func maxZoom(_ duration: Double) -> Double { max(16, duration / minSpan) }
    static func clampOffset(_ offset: Double, zoom: Double, duration: Double) -> Double { offset.clamped(0, max(0, duration - duration / zoom)) }
    static func time(x: Double, width: Double, offset: Double, span: Double) -> Double { offset + x / max(1, width) * span }
    static func x(_ time: Double, width: Double, offset: Double, span: Double) -> Double { (time - offset) / span * width }
    /// Zoom dejando quieto el instante `at` bajo el puntero.
    static func zoom(_ zoom: Double, offset: Double, duration: Double, by k: Double, at t: Double) -> (zoom: Double, offset: Double) {
        let f = ((t - offset) / (duration / zoom)).clamped(0, 1)
        let z = (zoom * k).clamped(minZoom, maxZoom(duration))
        return (z, clampOffset(t - f * duration / z, zoom: z, duration: duration))
    }
    /// Zoom para que se vea justo ese tramo.
    static func fit(_ r: ClosedRange<Double>, duration: Double) -> (zoom: Double, offset: Double) {
        let z = (duration / max(minSpan, r.upperBound - r.lowerBound)).clamped(minZoom, maxZoom(duration))
        let span = duration / z, mid = (r.lowerBound + r.upperBound) / 2
        return (z, clampOffset(mid - span / 2, zoom: z, duration: duration))
    }

    // MARK: Regla

    static let steps: [Double] = [0.0001, 0.0002, 0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
    /// El paso "redondo" más chico que deja al menos `gap` puntos entre marcas.
    static func step(span: Double, width: Double, gap: Double = 90) -> Double { steps.first { $0 / span * width >= gap } ?? 900 }
    static func label(_ t: Double, step: Double) -> String {
        let digits = step >= 1 ? 0 : step >= 0.1 ? 1 : step >= 0.01 ? 2 : step >= 0.001 ? 3 : 4
        let unit = pow(10.0, Double(digits)), v = (t * unit).rounded() / unit, m = Int(v) / 60, s = v - Double(m * 60)
        return m > 0 ? String(format: "%d:%0*.*f", m, digits > 0 ? digits + 3 : 2, digits, s) : String(format: "%.*f s", digits, s)
    }
}

/// Lo que se va a silenciar y cómo entra y sale.
enum SilencePlan {
    /// Tramos del silencio automático: lo que queda bajo el umbral el tiempo mínimo, respetando los márgenes junto a la voz.
    static func regions(up: [Float], down: [Float], rate: Double, rule: SilenceRule) -> [ClosedRange<Double>] {
        let n = min(up.count, down.count), t = Float(Preview.lin(rule.below)), need = max(1, Int(rule.longerThan / 1000 * rate))
        var out: [ClosedRange<Double>] = [], i = 0
        while i < n {
            var j = i; while j < n, up[j] < t, down[j] < t { j += 1 }
            if j - i >= need {
                // Al principio y al final del audio no hay voz que respetar.
                let a = Double(i) / rate + (i == 0 ? 0 : rule.after / 1000), b = Double(j) / rate - (j == n ? 0 : rule.before / 1000)
                if b > a { out.append(a...b) }
            }
            i = max(j, i + 1)
        }
        return out
    }
    /// Ganancia (lineal) en `t` de un tramo silenciado: baja con `out` al irse la voz y sube con `in` al volver.
    static func gain(_ t: Double, _ r: ClosedRange<Double>, fadeIn: Double, fadeOut: Double, depth: Double) -> Double {
        guard r.contains(t) else { return 1 }
        let floor = depth <= -80 ? 0 : Preview.lin(depth), len = r.upperBound - r.lowerBound
        let k = min(1, len / max(1e-9, fadeIn + fadeOut)), a = fadeOut * k, b = fadeIn * k
        var x = 0.0 // 0: a fondo; 1: sin tocar
        if a > 0, t < r.lowerBound + a { x = 1 - (t - r.lowerBound) / a }
        else if b > 0, t > r.upperBound - b { x = 1 - (r.upperBound - t) / b }
        return floor + (1 - floor) * (0.5 - 0.5 * cos(.pi * x))
    }
    /// Los tramos de `list` que se pisan o tocan, unidos.
    static func merged(_ list: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for r in list.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = out.last, r.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound...max(l.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }
}

enum Events {
    /// Tramos donde `v` llega a `floor`; los separados por `join` columnas o menos cuentan como uno.
    static func find(_ v: [Float], rate: Double, floor: Float, join: Int = 5) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Int>] = []
        for (k, x) in v.enumerated() where x >= floor {
            if let l = out.last, k - l.upperBound <= join { out[out.count - 1] = l.lowerBound...k } else { out.append(k...k) }
        }
        return out.map { Double($0.lowerBound) / rate...Double($0.upperBound + 1) / rate }
    }
    /// Ataques: la señal salta por encima de lo que venía.
    static func onsets(up: [Float], down: [Float], rate: Double) -> [Double] {
        let n = min(up.count, down.count), back = max(1, Int(0.08 * rate)), rest = Int(0.12 * rate)
        var e = [Float](repeating: 0, count: n)
        for i in 0..<n { e[i] = max(up[i], down[i]) }
        let top = e.max() ?? 0, floor = max(0.005, top * 0.08)
        var out: [Double] = [], sum: Float = 0, last = -rest
        for i in 0..<n {
            let mean = sum / Float(back)
            if e[i] >= floor, e[i] > 3 * mean, i - last >= rest { out.append(Double(i) / rate); last = i }
            sum += e[i]; if i >= back { sum -= e[i - back] }
        }
        return out
    }
}

/// Atajos de la mesa (los de Pro Tools), fuera de los campos de texto.
enum Shortcut: Equatable {
    case zoomOut, zoomIn, zoomToggle, all, fit, left, right, nextAttack, previousAttack, start, end, help, rail, zoomer, taller, shorter
    static func from(key: UInt16, chars: String, command: Bool, option: Bool, control: Bool) -> Shortcut? {
        let c = chars.lowercased()
        if control { return nil }
        if command {
            if option { return key == 30 ? .taller : key == 33 ? .shorter : nil } // zoom de audio en Pro Tools
            if c == "[" || key == 33 { return .zoomOut }
            if c == "]" || key == 30 { return .zoomIn }
            return c == "l" ? .rail : nil
        }
        if option { return key == 0 ? .all : key == 3 ? .fit : key == 48 ? .previousAttack : nil } // por tecla: con ⌥ la letra cambia
        switch key {
        case 123: return .left
        case 124: return .right
        case 48: return .nextAttack
        case 115: return .start
        case 119: return .end
        default: break
        }
        return switch c { case "r": .zoomOut; case "t": .zoomIn; case "e": .zoomToggle; case "z": .zoomer; case "?": .help; default: nil }
    }
    static let table: [(String, [(String, String)])] = [
        ("Zoom", [("Control, ⌘ + rueda o pellizco", "Acercar y alejar en el puntero"), ("R  y  T", "Alejar y acercar"), ("⌘[  y  ⌘]", "Alejar y acercar"), ("⌘⌥]  y  ⌘⌥[", "Agrandar y achicar la onda"), ("E", "Acercar a la selección, y volver"),
                  ("⌥A", "Toda la sesión"), ("⌥F", "La selección"), ("Z", "Lupa: arrastrar acerca a ese tramo"), ("Arrastrar en la regla", "Acercar a ese tramo"), ("Doble clic en la regla", "Todo")]),
        ("Moverse", [("← →", "Mover la vista"), ("Shift + rueda o deslizar", "Izquierda y derecha"), ("Tab  y  ⌥Tab", "Siguiente y anterior ataque"), ("Inicio  y  Fin", "Principio y final"), ("Clic en una marca roja", "Ir a lo que se quitó")]),
        ("Mesa", [("Espacio", "Reproducir o pausar"), ("Retorno", "Al inicio"), ("A (mantener)", "Clásica: ver y oír el original"), ("Suprimir", "Silenciar la selección, o borrar la edición"), ("↑ ↓", "Edición anterior y siguiente"), ("Escape", "Salir o soltar la selección"), ("0 a 4", "Comparar compresores"), ("N  y  ⇧N", "Alinear: revisar la siguiente o anterior"), ("⌥ ← →", "Alinear: correr la frase 5 ms (con ⇧, 1 ms)"), ("B", "Alinear: dividir en el cursor"),
                  ("⌘B", "Original o procesado"), ("⌘3  y  ⌘,", "Vista clásica y Ajustes"), ("⌘1  y  ⌘2", "Todos o un canal"), ("⌘L", "Minimizar la barra de canales"), ("⌘T", "Herramientas"), ("⌥ + rueda", "Alto de los canales"),
                  ("⌥ + arrastrar un nombre", "Llevar ese canal al DAW"), ("?", "Esta ayuda")])
    ]
}
