// Archivo .pipobox: JSON con número de versión, compatible con el de Mac. Solo referencia el audio.
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PipoBox;

public sealed record ChannelGroup
{
    public int Id { get; set; }
    public string Name { get; set; } = "";
    public uint Hex { get; set; }
    public int? Guide { get; set; }
    public const int None = -1;
    public const uint NoneHex = 0x9AA0A6;
    public static ChannelGroup[] Initial => new (string, uint)[] { ("Principal", 0x3FE3A8), ("Sopranos", 0xBD8CFF), ("Contraltos", 0xFFA143), ("Tenores", 0x5BB8FF), ("Bajos", 0xFF86B0), ("Coro", 0xE2D24C) }
        .Select((g, i) => new ChannelGroup { Id = i, Name = g.Item1, Hex = g.Item2 }).ToArray();
    public static readonly (string Name, uint Hex)[] Palette = [("Verde", 0x3FE3A8), ("Violeta", 0xBD8CFF), ("Naranja", 0xFFA143), ("Celeste", 0x5BB8FF), ("Rosa", 0xFF86B0),
        ("Amarillo", 0xE2D24C), ("Rojo", 0xFF7A70), ("Turquesa", 0x4DD8E6), ("Lima", 0xA8DE5A), ("Gris", 0xC7CBD1)];
}

public sealed record SessionTrack
{
    public string Path { get; set; } = "";
    public string? Relative { get; set; }
    public string Name { get; set; } = "";
    public int Group { get; set; }
    public Chain Chain { get; set; } = new();
    public bool Mute { get; set; }
    public bool Solo { get; set; }
    public List<Edit>? Edits { get; set; }
    public Phrasing? Phrasing { get; set; }
    public bool? OldAlign { get; set; }
    public List<Span>? Cuts { get; set; }
    public List<Span>? Soft { get; set; }
    public SessionTrack Copy() => this with { Chain = Chain.Copy(), Edits = Edits?.Select(e => e.Copy()).ToList(), Phrasing = Phrasing?.Copy() };
    /// Primero junto a la sesión; si no, la ruta completa. null: falta.
    public string? Resolve(string session)
    {
        if (Relative != null)
        {
            var near = System.IO.Path.GetFullPath(System.IO.Path.Combine(System.IO.Path.GetDirectoryName(session)!, Relative.Replace('/', System.IO.Path.DirectorySeparatorChar)));
            if (File.Exists(near)) return near;
        }
        return File.Exists(Path) ? Path : null;
    }
}
/// Lo que cuenta como cambio sin guardar.
public sealed record SessionContent(List<SessionTrack> Tracks, List<ChannelGroup> Groups, int? Guide, int? Bleed, bool? AlignGuides)
{
    public string Signature() => JsonSerializer.Serialize(this, Json.Options);
}
public sealed record Missing(int Id, int Position, SessionTrack Track, bool Old);

public sealed class SessionFile
{
    public const int Current = 5;
    public const string Ext = ".pipobox";
    public int Version { get; set; } = Current;
    public List<SessionTrack> Tracks { get; set; } = [];
    public List<ChannelGroup> Groups { get; set; } = [];
    public int? Guide { get; set; }
    public int? Bleed { get; set; }
    public bool? AlignGuides { get; set; }
    public double Zoom { get; set; } = 1;
    public double Offset { get; set; }
    public double RowHeight { get; set; } = 70;
    public string Layout { get; set; } = "Todos los canales";
    public string Workspace { get; set; } = "Clásico";

    public static string RelativeTo(string path, string folder) => System.IO.Path.GetRelativePath(folder, path).Replace('\\', '/');
    public void Write(string path)
    {
        var folder = System.IO.Path.GetDirectoryName(path)!;
        foreach (var t in Tracks) t.Relative = System.IO.Path.IsPathRooted(t.Path) ? RelativeTo(t.Path, folder) : null;
        var tmp = path + ".nuevo";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this, Json.Options), new UTF8Encoding(false));
        File.Move(tmp, path, true);
    }
    public static SessionFile Read(string path)
    {
        var name = System.IO.Path.GetFileName(path);
        var damaged = new EngineError($"No se pudo abrir {name}: está dañado o no es una sesión de PipoBox. El archivo quedó como estaba.");
        var text = File.ReadAllText(path);
        JsonObject node; int version;
        try { node = JsonNode.Parse(text)!.AsObject(); version = node["version"]!.GetValue<int>(); }
        catch (Exception) { throw damaged; }
        if (version > Current) throw new EngineError($"{name} se guardó con una versión más nueva de PipoBox. Actualizá la app para abrirlo. El archivo quedó como estaba.");
        try
        {
            foreach (var t in node["tracks"]!.AsArray()) Json.Upgrade(t!["chain"]);
            var f = node.Deserialize<SessionFile>(Json.Options)!;
            var ok = f.Tracks.All(t => t.Chain.Curve.Points.Count >= 2 && t.Chain.Eq.Bands.Count == 8 && t.Path.Length > 0
                && (t.Phrasing?.Phrases ?? []).All(p => double.IsFinite(p.Src.Lo) && double.IsFinite(p.Src.Hi) && p.Src.Lo >= 0 && p.At.End >= p.At.Start)
                && (t.Edits ?? []).All(e => double.IsFinite(e.Shape.Start) && double.IsFinite(e.Shape.End) && e.Shape.End > e.Shape.Start && e.Shape.Start >= 0));
            return ok ? f : throw damaged;
        }
        catch (Exception) { throw damaged; }
    }
}
