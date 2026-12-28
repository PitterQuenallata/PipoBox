// Exportar y preparar audios para arrastrar a un DAW.
using System.Globalization;
using System.Text;

namespace PipoBox;

public static class ExportNames
{
    static readonly string[] Reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"];
    /// Nombre de archivo válido en Windows.
    public static string Clean(string name)
    {
        var s = new string(name.Trim().Select(c => "<>:\"/\\|?*".Contains(c) || char.IsControl(c) ? '-' : c).ToArray()).TrimStart('.').TrimEnd('.', ' ');
        if (s.Length > 150) s = s[..150].TrimEnd('.', ' ');
        if (Reserved.Contains(s.Split('.')[0].ToUpperInvariant())) s = "_" + s;
        return s.Length == 0 ? "Canal" : s;
    }
    public static string Key(string s) => s.Normalize(NormalizationForm.FormC).ToLower(CultureInfo.InvariantCulture);
    public static List<string> Unique(IEnumerable<string> names, IEnumerable<string>? taken = null)
    {
        var used = (taken ?? []).Select(Key).ToHashSet();
        return names.Select(raw =>
        {
            var b = Clean(raw); var name = b; var n = 2;
            while (used.Contains(Key(name))) name = $"{b} {n++}";
            used.Add(Key(name));
            return name;
        }).ToList();
    }
}

public enum ExportWhich { All, Chosen, Audible }
public enum ExportPhase { Setup, Running, Finished }
public sealed class ExportItem { public string Name = ""; public double Done; public string State = "waiting", Why = ""; }

public sealed class Export(DeskModel model)
{
    public ExportWhich Which = ExportWhich.All;
    public int Bits = 24;
    public string? Folder { get; private set; }
    public bool Proposed { get; private set; }
    public ExportPhase Phase { get; private set; }
    public List<ExportItem> Items = [];
    public readonly List<(string Name, double Db)> Clipped = [];
    public readonly List<string> Written = [];
    public bool Cancelled { get; private set; }
    List<Work> works = [];
    public List<Track> Chosen => model.Tracks.Where(t => t.EngineId != null && (Which == ExportWhich.All
        || (Which == ExportWhich.Chosen && model.Selected.Contains(t.Id)) || (Which == ExportWhich.Audible && model.Audible(t)))).ToList();
    public double Total => Items.Count == 0 ? 0 : Items.Sum(i => i.Done) / Items.Count;
    static string Full(string p) => Path.TrimEndingDirectorySeparator(Path.GetFullPath(p));
    public void SetFolder(string u)
    {
        Proposed = model.Tracks.Any(t => t.Path != null && string.Equals(Full(Path.GetDirectoryName(t.Path)!), Full(u), StringComparison.OrdinalIgnoreCase));
        Folder = Proposed ? Path.Combine(u, "PipoBox") : u;
    }
    List<string> Existing() => Folder != null && Directory.Exists(Folder)
        ? Directory.GetFiles(Folder, "*.wav").Select(f => Path.GetFileNameWithoutExtension(f)!).ToList() : [];
    /// Cuántos archivos ya existen con esos nombres.
    public int Clash()
    {
        var there = Existing().Select(ExportNames.Key).ToHashSet();
        return ExportNames.Unique(Chosen.Select(t => t.Name)).Count(n => there.Contains(ExportNames.Key(n)));
    }
    public Task? Start(bool keepBoth)
    {
        var tracks = Chosen;
        if (Phase != ExportPhase.Setup || Folder == null || tracks.Count == 0 || model.Engine is not AudioEngine engine) return null;
        model.Audition = false;
        Phase = ExportPhase.Running; model.Locked = true;
        var names = ExportNames.Unique(tracks.Select(t => t.Name), keepBoth ? Existing() : null);
        Items = names.Select(n => new ExportItem { Name = n }).ToList();
        works = names.Select(_ => new Work()).ToList();
        model.Notify();
        return Run(engine, tracks.Select(t => t.EngineId!.Value).ToList(), Folder);
    }
    public void Cancel() { if (Phase != ExportPhase.Running) return; Cancelled = true; foreach (var w in works) w.Cancel(); }
    async Task Run(AudioEngine engine, List<int> ids, string folder)
    {
        try
        {
            await model.Settled(() => Cancelled);
            if (Cancelled) { foreach (var i in Items) i.State = "cancelled"; return; }
            var made = !Directory.Exists(folder);
            try { Directory.CreateDirectory(folder); }
            catch (Exception e) { foreach (var i in Items) { i.State = "failed"; i.Why = "No se pudo crear la carpeta: " + e.Message; } return; }
            var urls = Items.Select(i => Path.Combine(folder, i.Name + ".wav")).ToList();
            await Render(engine, ids.Zip(urls).ToList(), Bits, works, (i, peak, error) =>
            {
                if (error == null)
                {
                    Items[i].State = "ok"; Items[i].Done = 1; Written.Add(urls[i]);
                    if (Bits < 32 && peak > 1) Clipped.Add((Items[i].Name, 20 * Math.Log10(peak)));
                }
                else { Items[i].State = works[i].Cancelled ? "cancelled" : "failed"; Items[i].Why = error; }
            }, () => { for (var i = 0; i < Items.Count; i++) if (Items[i].State == "waiting") Items[i].Done = works[i].Done; model.Notify(); });
            var order = Items.Select(i => i.Name).ToList();
            Clipped.Sort((a, b) => order.IndexOf(a.Name).CompareTo(order.IndexOf(b.Name)));
            if (made && Written.Count == 0 && Directory.Exists(folder) && !Directory.EnumerateFileSystemEntries(folder).Any()) Directory.Delete(folder);
        }
        finally { Phase = ExportPhase.Finished; model.Locked = false; model.Notify(); }
    }
    /// Exporta varios canales a la vez.
    public static async Task Render(AudioEngine engine, List<(int, string)> jobs, int bits, List<Work> works, Action<int, float, string?> done, Action progress)
    {
        var gate = new SemaphoreSlim(Math.Max(1, Environment.ProcessorCount / 2));
        var tasks = jobs.Select(async (j, i) =>
        {
            await gate.WaitAsync().ConfigureAwait(false);
            try
            {
                return await Task.Run(() =>
                {
                    if (works[i].Cancelled) return (i, 0f, (string?)"Cancelado");
                    try { return (i, engine.Export(j.Item1, j.Item2, bits, works[i]), null); }
                    catch (EngineError e) { return (i, 0f, e.Message); }
                }).ConfigureAwait(false);
            }
            finally { gate.Release(); }
        }).ToList();
        while (tasks.Count > 0)
        {
            await Task.Delay(60);
            foreach (var t in tasks.Where(t => t.IsCompleted).ToList()) { tasks.Remove(t); var (i, peak, error) = t.Result; done(i, peak, error); }
            progress();
        }
    }
}

public static class PipoFolders
{
    public static string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyMusic), "PipoBox");
    public static string ForDaw => Path.Combine(Root, "Para el DAW");
}

/// Audios preparados para arrastrar al DAW. Lo entregado nunca se borra ni se reescribe: si cambió, sale con nombre nuevo.
public sealed class Daw(DeskModel model)
{
    /// 24 por defecto; 16 para editores viejos como Cool Edit.
    public int Bits = 24;
    public bool Card = true;
    public (double Done, int Total)? Progress;
    public (List<string> Files, List<int> Ids, string Stamp)? Ready;
    public string? Error;
    List<Work> works = [];
    public List<Track> Chosen => model.Tracks.Where(t => model.Selected.Contains(t.Id) && t.EngineId != null).ToList();
    string Stamp(List<Track> tracks) => Bits + "\n" + string.Join("\n", tracks.Select(t =>
    {
        var v = t.Chain.Voices; var on = t.Chain.On;
        var repair = $"{(on.Contains(Tool.Declick) ? v.Declick : -1)},{(on.Contains(Tool.Bleed) ? $"{v.Bleed} {model.BleedFrom}" : "-")},{(on.Contains(Tool.Align) ? $"{v.Align} {model.TargetOf(t)?.Id ?? -1}" : "-")}";
        return $"{t.Id}|{t.Name}|{t.Path}|{AudioEngine.Signature(t.Chain.Heard())}|{repair}|{Matcher.Mark(t.Edits.Where(e => e.On))}|{string.Join(";", t.Phrasing?.Phrases.Select(p => p.ToString() + string.Join(",", p.At.Points)) ?? [])}";
    }));
    /// Sirve lo preparado: mismos canales, mismos ajustes y los archivos siguen ahí.
    public List<string>? Current
    {
        get
        {
            if (Ready is not { } r) return null;
            var chosen = Chosen;
            var same = r.Ids.SequenceEqual(chosen.Select(t => t.Id));
            var t = same ? chosen : model.Tracks.Where(x => r.Ids.Contains(x.Id)).ToList();
            return t.Count == r.Ids.Count && (r.Ids.Count == 1 || same) && Stamp(t) == r.Stamp && r.Files.All(File.Exists) ? r.Files : null;
        }
    }
    public string Folder => Path.Combine(PipoFolders.ForDaw, ExportNames.Clean(model.File != null ? Path.GetFileNameWithoutExtension(model.File) : DateTime.Now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)));
    public void Cancel() { foreach (var w in works) w.Cancel(); }
    public Task? Prepare(int? only = null)
    {
        var tracks = only is int id ? model.Tracks.Where(t => t.Id == id && t.EngineId != null).ToList() : Chosen;
        if (Progress != null || tracks.Count == 0 || model.Engine is not AudioEngine engine || model.Locked) return null;
        model.Audition = false;
        Error = null; Ready = null; Progress = (0, tracks.Count); model.Locked = true;
        works = tracks.Select(_ => new Work()).ToList();
        model.Notify();
        return Run(engine, tracks);
    }
    async Task Run(AudioEngine engine, List<Track> tracks)
    {
        var parts = new List<string>();
        try
        {
            var stamp = Stamp(tracks); var folder = Folder;
            await model.Settled(() => works.Any(w => w.Cancelled));
            if (works.Any(w => w.Cancelled)) return;
            try { Directory.CreateDirectory(folder); }
            catch (Exception e) { Error = "No se pudo crear la carpeta: " + e.Message; return; }
            parts = tracks.Select(_ => Path.Combine(folder, $".parcial-{Guid.NewGuid():N}.wav")).ToList();
            var finished = 0; var failed = new List<string>();
            await Export.Render(engine, tracks.Select(t => t.EngineId!.Value).Zip(parts).ToList(), Bits, works,
                (i, _, error) => { if (error != null) failed.Add($"{tracks[i].Name}: {error}"); else finished++; },
                () => { Progress = (works.Sum(w => w.Done) / works.Count, tracks.Count); model.Notify(); });
            if (works.Any(w => w.Cancelled)) return;
            if (failed.Count > 0 || finished != tracks.Count) { Error = failed.FirstOrDefault() ?? "No se pudo preparar."; return; }
            var used = new HashSet<string>(); var files = new List<string>();
            try { for (var i = 0; i < tracks.Count; i++) files.Add(Deliver(parts[i], tracks[i].Name, folder, used)); }
            catch (Exception e) { Error = "No se pudo guardar: " + e.Message; return; }
            Ready = (files, tracks.Select(t => t.Id).ToList(), stamp);
        }
        finally
        {
            foreach (var p in parts) try { System.IO.File.Delete(p); } catch (Exception) { } // solo lo que quedó sin entregar
            Progress = null; model.Locked = false; model.Notify();
        }
    }
    /// "Voz.wav", "Voz 2.wav"…: usa el que ya tenga exactamente ese contenido o el primero libre. Nunca pisa.
    public static string Deliver(string part, string name, string folder, HashSet<string> used)
    {
        var b = ExportNames.Clean(name); var n = 1;
        while (true)
        {
            var candidate = n == 1 ? b : $"{b} {n}"; var url = Path.Combine(folder, candidate + ".wav");
            n++;
            if (used.Contains(ExportNames.Key(candidate))) continue;
            if (!System.IO.File.Exists(url)) System.IO.File.Move(part, url);
            else if (!SameContent(part, url)) continue;
            used.Add(ExportNames.Key(candidate));
            return url;
        }
    }
    static bool SameContent(string a, string b)
    {
        if (new FileInfo(a).Length != new FileInfo(b).Length) return false;
        using FileStream x = System.IO.File.OpenRead(a), y = System.IO.File.OpenRead(b);
        byte[] p = new byte[65536], q = new byte[65536];
        int n;
        while ((n = x.ReadAtLeast(p, p.Length, false)) > 0) { y.ReadExactly(q, 0, n); if (!p.AsSpan(0, n).SequenceEqual(q.AsSpan(0, n))) return false; }
        return true;
    }
}
