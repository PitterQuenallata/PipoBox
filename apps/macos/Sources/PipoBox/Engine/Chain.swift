import Foundation

enum Tool: String, Codable, CaseIterable, Identifiable {
    case silence, amplify, dynamics, equalizer, levels, ess, pops, declick, bleed, align
    var id: Self { self }
    static let classic: [Tool] = [.silence, .amplify, .dynamics, .equalizer], voices: [Tool] = [.levels, .ess, .pops, .declick, .bleed, .align]
    var title: String {
        switch self {
        case .silence: "Silencio"; case .amplify: "Volumen"; case .dynamics: "Compresión"; case .equalizer: "Ecualizador"
        case .levels: "Igualar niveles"; case .ess: "Eses"; case .pops: "Golpes de P"; case .declick: "Quitar clics"; case .bleed: "Quitar filtración"; case .align: "Alinear tiempos"
        }
    }
    /// Como se llama en otros programas; se muestra chico, al lado.
    var english: String {
        switch self {
        case .silence: "Silence"; case .amplify: "Amplify"; case .dynamics: "Dynamics"; case .equalizer: "Equalizer"
        case .levels: "Leveling"; case .ess: "De-esser"; case .pops: "De-plosive"; case .declick: "De-click"; case .bleed: "De-bleed"; case .align: "Time align"
        }
    }
    /// Las que dejan oír y ver solo lo que quitan.
    static let removable: [Tool] = [.ess, .pops, .declick, .bleed]
}
enum DynamicsModel: String, Codable, CaseIterable {
    case curve = "Curva", optical = "Óptico", color = "Color", fet = "FET", off = "Ninguno"
    /// En el orden del comparador y de las teclas 0 a 4.
    static let compared: [DynamicsModel] = [.off, .curve, .optical, .color, .fet]
    var title: String { self == .off ? "Sin compresor" : rawValue }
    /// Un modelo que no se conoce no impide abrir el archivo.
    init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .curve }
}

struct SilenceRule: Codable, Equatable {
    var below = -36.0, longerThan = 250.0
    var fadeIn = 10.0, fadeOut = 10.0, before = 20.0, after = 60.0, depth = -80.0 // ms y dB; −80 es silencio absoluto
    /// Lo que hacía la app antes de estos controles: así suenan las sesiones viejas.
    static func legacy(below: Double = -36, longerThan: Double = 250) -> SilenceRule { SilenceRule(below: below, longerThan: longerThan, fadeIn: 3, fadeOut: 3, before: 0, after: 0, depth: -80) }
    static let quick: [(name: String, rule: SilenceRule)] = [("Seco", SilenceRule(fadeIn: 3, fadeOut: 3, before: 5, after: 10)), ("Natural", SilenceRule()),
                                                            ("Suave", SilenceRule(fadeIn: 40, fadeOut: 80, before: 40, after: 120, depth: -24))]
    /// Los tiempos y la profundidad de un ajuste rápido; el umbral y la duración quedan.
    mutating func apply(_ q: SilenceRule) { fadeIn = q.fadeIn; fadeOut = q.fadeOut; before = q.before; after = q.after; depth = q.depth }
    func matches(_ q: SilenceRule) -> Bool { fadeIn == q.fadeIn && fadeOut == q.fadeOut && before == q.before && after == q.after && depth == q.depth }
}
struct CurvePoint: Codable, Equatable { var x: Double, y: Double } // dB, −100…0
struct CurveDynamics: Codable, Equatable {
    var points = [CurvePoint(x: -100, y: -100), CurvePoint(x: 0, y: 0)]
    var attack = 1.0, release = 500.0, joint = true, rms = false, detAttack = 0.5, detRelease = 300.0
    var lookahead = 3.0, inGain = 0.0, outGain = 0.0, low = 0.0, high = 24000.0, splines = false
}
/// Los valores de arranque de cada compresor no hacen nada; `factory` son los de los presets de fábrica y de los archivos de antes.
struct Optical: Codable, Equatable {
    var type = "2A", reduction = 0.0, gain = 0.0, limit = false
    static let factory = Optical(type: "2A", reduction: 30, gain: 3, limit: false)
}
struct FET: Codable, Equatable {
    static let ratios = ["4", "8", "12", "20", "Todos"]
    var ratio = "4", input = -30.0, output = 30.0, attack = 40.0, release = 65.0, mix = 100.0 // ataque y relajación: 0 lento, 100 rápido
    static let factory = FET(ratio: "4", input: -12, output: 20, attack: 40, release: 65, mix: 100)
}
struct ColorComp: Codable, Equatable {
    var character = "Válvula", threshold = 0.0, ratio = 1.0, attack = 8.0, release = 160.0, saturation = 0.0, mix = 100.0, gain = 0.0
    static let factory = ColorComp(character: "Válvula", threshold: -16, ratio: 3, attack: 8, release: 160, saturation: 38, mix: 100, gain: 2)
}
struct Equalizer: Codable, Equatable { var bands = [Double](repeating: 0, count: 8), master = 100.0 } // de agudos a graves
struct Voices: Codable, Equatable { var level = -16.0, ess = 40.0, essFrom = 6500.0, pops = 50.0, align = 100.0, declick = 50.0, bleed = 80.0, ride = 0.0, alignStretch = 1.35, alignSearch = 1000.0, alignStrict = 50.0 }

/// Todo lo que un canal aplica a su audio. El original nunca se toca.
struct Chain: Codable, Equatable {
    var on: Set<Tool> = [.silence, .amplify, .dynamics]
    var autoSilence = false, silence = SilenceRule(), gain = -3.0 // gain en dB
    var model = DynamicsModel.curve, curve = CurveDynamics(), optical = Optical(), color = ColorComp(), fet = FET()
    var eq = Equalizer(), voices = Voices()
    var breath = BreathRule()

    /// El compresor elegido tiene algo distinto de su estado neutro. Si no, el audio sale idéntico y ni se procesa.
    var compressorActive: Bool { hasSettings(model) }
    func hasSettings(_ m: DynamicsModel) -> Bool {
        switch m {
        case .off: false
        case .curve: curve != CurveDynamics()
        case .optical: optical != Optical()
        case .color: color != ColorComp()
        case .fet: fet != FET()
        }
    }
    /// Las herramientas cuyos ajustes difieren de `o`.
    func tools(changedFrom o: Chain) -> Set<Tool> {
        var out: Set<Tool> = []
        if autoSilence != o.autoSilence || silence != o.silence || breath != o.breath { out.insert(.silence) }
        if gain != o.gain { out.insert(.amplify) }
        if model != o.model || curve != o.curve || optical != o.optical || color != o.color || fet != o.fet { out.insert(.dynamics) }
        if eq != o.eq { out.insert(.equalizer) }
        let v = voices, w = o.voices
        if v.level != w.level || v.ride != w.ride { out.insert(.levels) }
        if v.ess != w.ess || v.essFrom != w.essFrom { out.insert(.ess) }
        if v.pops != w.pops { out.insert(.pops) }
        if v.declick != w.declick { out.insert(.declick) }
        if v.bleed != w.bleed { out.insert(.bleed) }
        if v.align != w.align { out.insert(.align) }
        return out
    }
    /// Sin lo que no cambia el sonido: las reglas de la herramienta Silencio solo dicen qué se va a proponer.
    var heard: Chain {
        var c = self; c.breath = BreathRule()
        if !c.autoSilence { c.silence = SilenceRule() }
        return c
    }
}

// MARK: Lectura tolerante

// Los archivos de versiones anteriores no traen los campos nuevos: toman el valor de fábrica.
private extension KeyedDecodingContainer {
    func get<T: Decodable>(_ k: Key, _ old: T) throws -> T { try decodeIfPresent(T.self, forKey: k) ?? old }
}
extension SilenceRule {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self = .legacy()
        below = try c.get(.below, below); longerThan = try c.get(.longerThan, longerThan); fadeIn = try c.get(.fadeIn, fadeIn); fadeOut = try c.get(.fadeOut, fadeOut)
        before = try c.get(.before, before); after = try c.get(.after, after); depth = try c.get(.depth, depth)
    }
}
extension Optical {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self = .factory
        type = try c.get(.type, type); reduction = try c.get(.reduction, reduction); gain = try c.get(.gain, gain); limit = try c.get(.limit, limit)
    }
}
extension FET {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self = .factory
        ratio = try c.get(.ratio, ratio); input = try c.get(.input, input); output = try c.get(.output, output)
        attack = try c.get(.attack, attack); release = try c.get(.release, release); mix = try c.get(.mix, mix)
    }
}
extension ColorComp {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self = .factory
        character = try c.get(.character, character); threshold = try c.get(.threshold, threshold); ratio = try c.get(.ratio, ratio); attack = try c.get(.attack, attack)
        release = try c.get(.release, release); saturation = try c.get(.saturation, saturation); mix = try c.get(.mix, mix); gain = try c.get(.gain, gain)
    }
}
extension Voices {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        level = try c.get(.level, level); ess = try c.get(.ess, ess); essFrom = try c.get(.essFrom, essFrom); pops = try c.get(.pops, pops)
        align = try c.get(.align, align); declick = try c.get(.declick, declick); bleed = try c.get(.bleed, bleed); ride = try c.get(.ride, ride)
        alignStretch = try c.get(.alignStretch, alignStretch); alignSearch = try c.get(.alignSearch, alignSearch); alignStrict = try c.get(.alignStrict, alignStrict)
    }
}
extension Chain {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        if let names = try c.decodeIfPresent([String].self, forKey: .on) { on = Set(names.compactMap(Tool.init(rawValue:))) }
        autoSilence = try c.get(.autoSilence, autoSilence); silence = try c.get(.silence, .legacy()); gain = try c.get(.gain, gain)
        model = try c.get(.model, model); curve = try c.get(.curve, curve)
        // Un archivo de antes con su modelo pero sin sus ajustes suena como sonaba: con los de fábrica de entonces.
        optical = try c.get(.optical, model == .optical ? .factory : Optical()); color = try c.get(.color, model == .color ? .factory : ColorComp())
        fet = try c.get(.fet, model == .fet ? .factory : FET()); eq = try c.get(.eq, eq); voices = try c.get(.voices, voices); breath = try c.get(.breath, breath)
    }
}

struct Preset<V: Codable & Equatable>: Codable, Equatable { var name: String, value: V }

struct PresetLibrary: Codable {
    var silence = [Preset(name: "Voz", value: SilenceRule()), Preset(name: "Solo pausas largas", value: SilenceRule(below: -45, longerThan: 800))]
    var amplify = [-3.0, 3, -6, 6, -10, 10].map { Preset(name: "\(Int(abs($0)))dB \($0 < 0 ? "Cut" : "Boost")", value: $0) }
    var curve = [PresetLibrary.nineOne]
    var optical = [Preset(name: "Voz principal", value: Optical.factory), Preset(name: "Coros", value: Optical(reduction: 46, gain: 5)),
                   Preset(name: "Guitarra", value: Optical(type: "3A", reduction: 24, gain: 2))]
    var color = [Preset(name: "Voz cálida", value: ColorComp.factory),
                 Preset(name: "Cinta suave", value: ColorComp(character: "Cinta", threshold: -12, ratio: 2, attack: 15, release: 220, saturation: 24, gain: 1)),
                 Preset(name: "Con carácter", value: ColorComp(character: "Transformador", threshold: -22, ratio: 5, attack: 4, release: 110, saturation: 62, mix: 70, gain: 3))]
    var fet = [Preset(name: "Voz al frente", value: FET.factory),
               Preset(name: "Coro parejo", value: FET(ratio: "8", input: -12, output: 18, attack: 30, release: 55)),
               Preset(name: "Todos, en paralelo", value: FET(ratio: "Todos", input: 0, output: 14, attack: 60, release: 80, mix: 35))]
    var breath = [Preset(name: "Voz natural", value: BreathRule())]
    var eq: [Preset<Equalizer>] = []
    var general: [Preset<Chain>] = []
    /// Con qué tanda de presets de fábrica se guardó el archivo.
    var factory = PresetLibrary.factory
    static let factory = 3
    /// El del cliente en Cool Edit: 1.02:1 debajo de −11.1 y 10.09:1 arriba, con los tiempos de fábrica de Curva.
    /// Comparado con un audio suyo ya procesado: misma ganancia, con 0.1 dB de diferencia en el 95 % de las muestras.
    static let nineOne = Preset(name: "9.1", value: CurveDynamics(points: [CurvePoint(x: -100, y: -100), CurvePoint(x: -11.1, y: -9.5), CurvePoint(x: 0, y: -8.4)]))

    private static var flow: Chain { var c = Chain(); c.optical = .factory; c.color = .factory; c.fet = .factory; return c }

    init() {
        let flow = Self.flow
        var choir = flow; choir.model = .optical; choir.optical = optical[1].value
        var tinted = flow; tinted.model = .color
        general = [Preset(name: "Base curva", value: flow), Preset(name: "Coros, óptico", value: choir), Preset(name: "Voz con color", value: tinted)]
        addSecondBatch()
    }
    /// Los presets que llegaron con FET y Limit, sin repetir nombres que ya estén.
    private mutating func addSecondBatch() {
        let limit = Preset(name: "Voz firme, Limit", value: Optical(reduction: 62, gain: 7, limit: true))
        if !optical.contains(where: { $0.name == limit.name }) { optical.append(limit) }
        var pressed = Self.flow; pressed.model = .fet
        if !general.contains(where: { $0.name == "Voz con FET" }) { general.append(Preset(name: "Voz con FET", value: pressed)) }
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        silence = try c.decodeIfPresent([Preset<SilenceRule>].self, forKey: .silence) ?? silence
        amplify = try c.decodeIfPresent([Preset<Double>].self, forKey: .amplify) ?? amplify
        curve = try c.decodeIfPresent([Preset<CurveDynamics>].self, forKey: .curve) ?? curve
        optical = try c.decodeIfPresent([Preset<Optical>].self, forKey: .optical) ?? optical
        color = try c.decodeIfPresent([Preset<ColorComp>].self, forKey: .color) ?? color
        fet = try c.decodeIfPresent([Preset<FET>].self, forKey: .fet) ?? fet
        breath = try c.decodeIfPresent([Preset<BreathRule>].self, forKey: .breath) ?? breath
        eq = try c.decodeIfPresent([Preset<Equalizer>].self, forKey: .eq) ?? eq
        general = try c.decodeIfPresent([Preset<Chain>].self, forKey: .general) ?? general
        // Se agregan una sola vez: si después los borrás, no vuelven.
        let batch = try c.decodeIfPresent(Int.self, forKey: .factory) ?? 1
        if batch < 2 { addSecondBatch() }
        if batch < 3, !curve.contains(where: { $0.name == Self.nineOne.name }) { curve.insert(Self.nineOne, at: 0) }
    }

    // MARK: Archivo JSON

    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "PipoBox/presets.json")
    static func load() throws -> PresetLibrary {
        guard FileManager.default.fileExists(atPath: url.path) else { return PresetLibrary() }
        return try JSONDecoder().decode(PresetLibrary.self, from: Data(contentsOf: url))
    }
    func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: Self.url, options: .atomic)
    }
}
