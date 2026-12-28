// Ajustes de un canal, presets y su JSON (el mismo formato que la app de Mac).
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace PipoBox;

public enum Tool { Silence, Amplify, Dynamics, Equalizer, Levels, Ess, Pops, Declick, Bleed, Align }

public static class ToolInfo
{
    public static readonly Tool[] Classic = [Tool.Silence, Tool.Amplify, Tool.Dynamics, Tool.Equalizer];
    public static readonly Tool[] Voices = [Tool.Levels, Tool.Ess, Tool.Pops, Tool.Declick, Tool.Bleed, Tool.Align];
    public static readonly Tool[] Removable = [Tool.Ess, Tool.Pops, Tool.Declick, Tool.Bleed];
    public static string Title(this Tool t) => t switch
    {
        Tool.Silence => "Silencio", Tool.Amplify => "Volumen", Tool.Dynamics => "Compresión", Tool.Equalizer => "Ecualizador", Tool.Levels => "Igualar niveles",
        Tool.Ess => "Eses", Tool.Pops => "Golpes de P", Tool.Declick => "Quitar clics", Tool.Bleed => "Quitar filtración", _ => "Alinear tiempos"
    };
    public static string English(this Tool t) => t switch
    {
        Tool.Silence => "Silence", Tool.Amplify => "Amplify", Tool.Dynamics => "Dynamics", Tool.Equalizer => "Equalizer", Tool.Levels => "Leveling",
        Tool.Ess => "De-esser", Tool.Pops => "De-plosive", Tool.Declick => "De-click", Tool.Bleed => "De-bleed", _ => "Time align"
    };
}

/// Lista que se compara por contenido.
public sealed class EqList<T> : List<T>, IEquatable<EqList<T>>
{
    public EqList() { }
    public EqList(IEnumerable<T> v) : base(v) { }
    public bool Equals(EqList<T>? o) => o != null && this.SequenceEqual(o);
    public override bool Equals(object? o) => Equals(o as EqList<T>);
    public override int GetHashCode() => Count;
}
public sealed class ToolSet : HashSet<Tool>, IEquatable<ToolSet>
{
    public ToolSet() { }
    public ToolSet(IEnumerable<Tool> v) : base(v) { }
    public bool Equals(ToolSet? o) => o != null && SetEquals(o);
    public override bool Equals(object? o) => Equals(o as ToolSet);
    public override int GetHashCode() => Count;
}

[JsonConverter(typeof(ModelConverter))]
public enum DynamicsModel { Curve, Optical, Color, Fet, Off }
public static class Models
{
    /// En el orden del comparador y de las teclas 0 a 4.
    public static readonly DynamicsModel[] Compared = [DynamicsModel.Off, DynamicsModel.Curve, DynamicsModel.Optical, DynamicsModel.Color, DynamicsModel.Fet];
    public static string Raw(this DynamicsModel m) => m switch { DynamicsModel.Curve => "Curva", DynamicsModel.Optical => "Óptico", DynamicsModel.Color => "Color", DynamicsModel.Fet => "FET", _ => "Ninguno" };
    public static string Title(this DynamicsModel m) => m == DynamicsModel.Off ? "Sin compresor" : m.Raw();
}
sealed class ModelConverter : JsonConverter<DynamicsModel>
{
    public override DynamicsModel Read(ref Utf8JsonReader r, Type t, JsonSerializerOptions o)
    {
        var s = r.GetString();
        foreach (var m in Enum.GetValues<DynamicsModel>()) if (m.Raw() == s) return m;
        return DynamicsModel.Curve;
    }
    public override void Write(Utf8JsonWriter w, DynamicsModel v, JsonSerializerOptions o) => w.WriteStringValue(v.Raw());
}

public sealed record SilenceRule
{
    public double Below { get; set; } = -36;
    public double LongerThan { get; set; } = 250;
    public double FadeIn { get; set; } = 10;
    public double FadeOut { get; set; } = 10;
    public double Before { get; set; } = 20;
    public double After { get; set; } = 60;
    public double Depth { get; set; } = -80;
    public static SilenceRule Legacy() => new() { FadeIn = 3, FadeOut = 3, Before = 0, After = 0 };
    public static (string Name, SilenceRule Rule)[] Quick => [("Seco", new() { FadeIn = 3, FadeOut = 3, Before = 5, After = 10 }), ("Natural", new()), ("Suave", new() { FadeIn = 40, FadeOut = 80, Before = 40, After = 120, Depth = -24 })];
    public void Apply(SilenceRule q) { FadeIn = q.FadeIn; FadeOut = q.FadeOut; Before = q.Before; After = q.After; Depth = q.Depth; }
    public bool Matches(SilenceRule q) => FadeIn == q.FadeIn && FadeOut == q.FadeOut && Before == q.Before && After == q.After && Depth == q.Depth;
}
public sealed record BreathRule
{
    public double Sensitivity { get; set; } = 60;
    public double MinLength { get; set; } = 80;
    public double MaxLength { get; set; } = 900;
    public double MinLevel { get; set; } = -80;
    public double MaxLevel { get; set; }
    public double Depth { get; set; } = -12;
    public double FadeIn { get; set; } = 20;
    public double FadeOut { get; set; } = 20;
    public double Before { get; set; }
    public double After { get; set; }
    public static (string Name, BreathRule Rule)[] Quick => [("Suave", new() { Depth = -8, FadeIn = 40, FadeOut = 40, Before = 10, After = 10 }), ("Natural", new()), ("Fuerte", new() { Depth = -30, FadeIn = 10, FadeOut = 10 })];
    public void Apply(BreathRule q) { Depth = q.Depth; FadeIn = q.FadeIn; FadeOut = q.FadeOut; Before = q.Before; After = q.After; }
    public bool Matches(BreathRule q) => Depth == q.Depth && FadeIn == q.FadeIn && FadeOut == q.FadeOut && Before == q.Before && After == q.After;
}
public sealed record CurvePoint { public double X { get; init; } public double Y { get; init; } public CurvePoint() { } public CurvePoint(double x, double y) { X = x; Y = y; } }
public sealed record CurveDynamics
{
    public EqList<CurvePoint> Points { get; set; } = new([new(-100, -100), new(0, 0)]);
    public double Attack { get; set; } = 1;
    public double Release { get; set; } = 500;
    public bool Joint { get; set; } = true;
    public bool Rms { get; set; }
    public double DetAttack { get; set; } = 0.5;
    public double DetRelease { get; set; } = 300;
    public double Lookahead { get; set; } = 3;
    public double InGain { get; set; }
    public double OutGain { get; set; }
    public double Low { get; set; }
    public double High { get; set; } = 24000;
    public bool Splines { get; set; }
    public CurveDynamics Copy() => this with { Points = new(Points) };
}
public sealed record Optical
{
    public string Type { get; set; } = "2A";
    public double Reduction { get; set; }
    public double Gain { get; set; }
    public bool Limit { get; set; }
    public static Optical Factory => new() { Reduction = 30, Gain = 3 };
}
public sealed record Fet
{
    public static readonly string[] Ratios = ["4", "8", "12", "20", "Todos"];
    public string Ratio { get; set; } = "4";
    public double Input { get; set; } = -30;
    public double Output { get; set; } = 30;
    public double Attack { get; set; } = 40;
    public double Release { get; set; } = 65;
    public double Mix { get; set; } = 100;
    public static Fet Factory => new() { Input = -12, Output = 20 };
}
public sealed record ColorComp
{
    public string Character { get; set; } = "Válvula";
    public double Threshold { get; set; }
    public double Ratio { get; set; } = 1;
    public double Attack { get; set; } = 8;
    public double Release { get; set; } = 160;
    public double Saturation { get; set; }
    public double Mix { get; set; } = 100;
    public double Gain { get; set; }
    public static ColorComp Factory => new() { Threshold = -16, Ratio = 3, Saturation = 38, Gain = 2 };
}
public sealed record Equalizer
{
    public EqList<double> Bands { get; set; } = new(new double[8]); // de agudos a graves
    public double Master { get; set; } = 100;
    public Equalizer Copy() => this with { Bands = new(Bands) };
}
public sealed record Voices
{
    public double Level { get; set; } = -16;
    public double Ess { get; set; } = 40;
    public double EssFrom { get; set; } = 6500;
    public double Pops { get; set; } = 50;
    public double Align { get; set; } = 100;
    public double Declick { get; set; } = 50;
    public double Bleed { get; set; } = 80;
    public double Ride { get; set; }
    public double AlignStretch { get; set; } = 1.35;
    public double AlignSearch { get; set; } = 1000;
    public double AlignStrict { get; set; } = 50;
}

/// Todo lo que un canal aplica a su audio. El original nunca se toca.
public sealed record Chain
{
    public ToolSet On { get; set; } = new([Tool.Silence, Tool.Amplify, Tool.Dynamics]);
    public bool AutoSilence { get; set; }
    public SilenceRule Silence { get; set; } = new();
    public double Gain { get; set; } = -3;
    public DynamicsModel Model { get; set; } = DynamicsModel.Curve;
    public CurveDynamics Curve { get; set; } = new();
    public Optical Optical { get; set; } = new();
    public ColorComp Color { get; set; } = new();
    public Fet Fet { get; set; } = new();
    public Equalizer Eq { get; set; } = new();
    public Voices Voices { get; set; } = new();
    public BreathRule Breath { get; set; } = new();

    public Chain Copy() => this with
    {
        On = new(On), Silence = Silence with { }, Curve = Curve.Copy(), Optical = Optical with { }, Color = Color with { }, Fet = Fet with { },
        Eq = Eq.Copy(), Voices = Voices with { }, Breath = Breath with { }
    };
    [JsonIgnore] public bool CompressorActive => HasSettings(Model);
    public bool HasSettings(DynamicsModel m) => m switch
    {
        DynamicsModel.Off => false,
        DynamicsModel.Curve => !Curve.Equals(new CurveDynamics()),
        DynamicsModel.Optical => Optical != new Optical(),
        DynamicsModel.Color => Color != new ColorComp(),
        _ => Fet != new Fet()
    };
    /// Las herramientas cuyos ajustes difieren de `o`.
    public HashSet<Tool> ToolsChangedFrom(Chain o)
    {
        var r = new HashSet<Tool>();
        if (AutoSilence != o.AutoSilence || Silence != o.Silence || Breath != o.Breath) r.Add(Tool.Silence);
        if (Gain != o.Gain) r.Add(Tool.Amplify);
        if (Model != o.Model || !Curve.Equals(o.Curve) || Optical != o.Optical || Color != o.Color || Fet != o.Fet) r.Add(Tool.Dynamics);
        if (!Eq.Equals(o.Eq)) r.Add(Tool.Equalizer);
        Voices v = Voices, w = o.Voices;
        if (v.Level != w.Level || v.Ride != w.Ride) r.Add(Tool.Levels);
        if (v.Ess != w.Ess || v.EssFrom != w.EssFrom) r.Add(Tool.Ess);
        if (v.Pops != w.Pops) r.Add(Tool.Pops);
        if (v.Declick != w.Declick) r.Add(Tool.Declick);
        if (v.Bleed != w.Bleed) r.Add(Tool.Bleed);
        if (v.Align != w.Align) r.Add(Tool.Align);
        return r;
    }
    /// Sin lo que no cambia el sonido.
    public Chain Heard()
    {
        var c = Copy(); c.Breath = new();
        if (!c.AutoSilence) c.Silence = new();
        return c;
    }
}

public sealed class Preset<T> { public string Name { get; set; } = ""; public T Value { get; set; } = default!; public Preset() { } public Preset(string n, T v) { Name = n; Value = v; } }

public static class Json
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, PropertyNameCaseInsensitive = true, WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new SpanConverter(), new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) }
    };
    /// Completa lo que no traen los archivos de versiones anteriores, para que suenen igual.
    public static void Upgrade(JsonNode? chain)
    {
        if (chain is not JsonObject c) return;
        var model = c["model"]?.GetValue<string>() ?? "Curva";
        void Fill<T>(string key, T ifMissing, T ifPartial)
        {
            if (c[key] is not JsonObject o) { c[key] = JsonSerializer.SerializeToNode(ifMissing, Options); return; }
            foreach (var p in (JsonObject)JsonSerializer.SerializeToNode(ifPartial, Options)!)
                if (!o.ContainsKey(p.Key)) o[p.Key] = p.Value?.DeepClone();
        }
        Fill("silence", SilenceRule.Legacy(), SilenceRule.Legacy());
        Fill("optical", model == "Óptico" ? Optical.Factory : new Optical(), Optical.Factory);
        Fill("color", model == "Color" ? ColorComp.Factory : new ColorComp(), ColorComp.Factory);
        Fill("fet", model == "FET" ? Fet.Factory : new Fet(), Fet.Factory);
    }
}

public sealed class PresetLibrary
{
    public List<Preset<SilenceRule>> Silence { get; set; } = [new("Voz", new()), new("Solo pausas largas", new() { Below = -45, LongerThan = 800 })];
    public List<Preset<double>> Amplify { get; set; } = new[] { -3.0, 3, -6, 6, -10, 10 }.Select(v => new Preset<double>($"{Math.Abs(v)}dB {(v < 0 ? "Cut" : "Boost")}", v)).ToList();
    public List<Preset<CurveDynamics>> Curve { get; set; } = [NineOne];
    public List<Preset<Optical>> Optical { get; set; } = [new("Voz principal", PipoBox.Optical.Factory), new("Coros", new() { Reduction = 46, Gain = 5 }),
        new("Guitarra", new() { Type = "3A", Reduction = 24, Gain = 2 }), new("Voz firme, Limit", new() { Reduction = 62, Gain = 7, Limit = true })];
    public List<Preset<ColorComp>> Color { get; set; } = [new("Voz cálida", ColorComp.Factory),
        new("Cinta suave", new() { Character = "Cinta", Threshold = -12, Ratio = 2, Attack = 15, Release = 220, Saturation = 24, Gain = 1 }),
        new("Con carácter", new() { Character = "Transformador", Threshold = -22, Ratio = 5, Attack = 4, Release = 110, Saturation = 62, Mix = 70, Gain = 3 })];
    public List<Preset<Fet>> Fet { get; set; } = [new("Voz al frente", PipoBox.Fet.Factory),
        new("Coro parejo", new() { Ratio = "8", Input = -12, Output = 18, Attack = 30, Release = 55 }),
        new("Todos, en paralelo", new() { Ratio = "Todos", Input = 0, Output = 14, Attack = 60, Release = 80, Mix = 35 })];
    public List<Preset<BreathRule>> Breath { get; set; } = [new("Voz natural", new())];
    public List<Preset<Equalizer>> Eq { get; set; } = [];
    public List<Preset<Chain>> General { get; set; } = DefaultGeneral();
    public int Factory { get; set; } = 3;

    /// El del cliente en Cool Edit.
    public static Preset<CurveDynamics> NineOne => new("9.1", new() { Points = new([new(-100, -100), new(-11.1, -9.5), new(0, -8.4)]) });
    static Chain Flow() => new() { Optical = PipoBox.Optical.Factory, Color = ColorComp.Factory, Fet = PipoBox.Fet.Factory };
    static List<Preset<Chain>> DefaultGeneral()
    {
        var choir = Flow(); choir.Model = DynamicsModel.Optical; choir.Optical = new() { Reduction = 46, Gain = 5 };
        var tinted = Flow(); tinted.Model = DynamicsModel.Color;
        var pressed = Flow(); pressed.Model = DynamicsModel.Fet;
        return [new("Base curva", Flow()), new("Coros, óptico", choir), new("Voz con color", tinted), new("Voz con FET", pressed)];
    }
    public static string Path => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PipoBox", "presets.json");
    public static PresetLibrary Load(string path)
    {
        if (!File.Exists(path)) return new();
        var node = JsonNode.Parse(File.ReadAllText(path))!.AsObject();
        if (node["general"] is JsonArray g) foreach (var p in g) Json.Upgrade(p?["value"]);
        var batch = node["factory"]?.GetValue<int>() ?? 1;
        var lib = node.Deserialize<PresetLibrary>(Json.Options)!;
        if (batch < 3 && !lib.Curve.Any(p => p.Name == NineOne.Name)) lib.Curve.Insert(0, NineOne);
        lib.Factory = 3;
        return lib;
    }
    public void Save(string path)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
        var tmp = path + ".nuevo";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this, Json.Options));
        File.Move(tmp, path, true);
    }
}
