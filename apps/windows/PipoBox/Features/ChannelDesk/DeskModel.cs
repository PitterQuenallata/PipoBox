// El estado de la mesa. No depende de WPF: se puede probar en cualquier sistema.
using System.Text.Json;

namespace PipoBox;

public sealed class Track
{
    public int Id, Group;
    public string Name = "";
    public Peaks Peaks = new();
    public Chain Chain = new();
    public bool Mute, Solo, OldAlign;
    public List<Edit> Edits = [];
    public Phrasing? Phrasing;
    public SilenceRule? AppliedSilence;
    public BreathRule? AppliedBreath;
    public int? EngineId;
    public string? Path;
    public Track Copy()
    {
        var t = (Track)MemberwiseClone();
        t.Chain = Chain.Copy(); t.Edits = Edits.Select(e => e.Copy()).ToList(); t.Phrasing = Phrasing?.Copy();
        return t;
    }
}
public sealed record TimeSelection(int Track, Span Span);
public enum DeskLayout { All, One }
public enum ListenMode { Original, Processed }
public enum Workspace { Classic, Voices }
public enum SilenceTab { Silences, Breaths }
public enum OneView { Wave, Spectrum, Both }
public enum Shown { Wave, Spectrum, Both, Classic }
public enum RulerUnit { Db, Percent }
public enum ThemeChoice { Dark, Light, System }
public enum SaveChoice { Save, Discard, Cancel }

/// Lo que se recuerda entre aperturas.
public sealed class Prefs(string? path)
{
    Dictionary<string, string>? values;
    Dictionary<string, string> Values
    {
        get
        {
            if (values != null) return values;
            try { values = path != null && File.Exists(path) ? JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path)) : null; }
            catch (Exception) { }
            return values ??= [];
        }
    }
    public string Get(string k, string d = "") => Values.GetValueOrDefault(k, d);
    public void Set(string k, string v)
    {
        Values[k] = v;
        if (path == null) return;
        try { Directory.CreateDirectory(Path.GetDirectoryName(path)!); File.WriteAllText(path, JsonSerializer.Serialize(Values)); }
        catch (Exception) { }
    }
    public static string DefaultPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PipoBox", "ajustes.json");
}

public sealed partial class DeskModel
{
    public readonly Prefs Prefs;
    readonly string presetsPath;
    readonly SynchronizationContext context;
    public DeskModel(Prefs prefs, string presetsPath)
    {
        Prefs = prefs; this.presetsPath = presetsPath;
        context = SynchronizationContext.Current ?? new SynchronizationContext();
        try { Library = PresetLibrary.Load(presetsPath); }
        catch (Exception) { libraryReadable = false; Library = new(); message = "No se pudieron leer tus presets. Se usan los de fábrica y tu archivo queda intacto: " + presetsPath; }
        var inv = System.Globalization.CultureInfo.InvariantCulture;
        theme = Enum.TryParse(prefs.Get("tema"), out ThemeChoice th) ? th : ThemeChoice.Dark;
        classic = prefs.Get("vista") == "clasica";
        rulerUnit = prefs.Get("reglaClasica") == "%" ? RulerUnit.Percent : RulerUnit.Db;
        railWidth = double.TryParse(prefs.Get("railWidth"), inv, out var rw) ? Math.Clamp(rw, 170, 360) : 212;
        railMini = prefs.Get("railMini") == "1";
        Renderer.Eager = classic;
        Renderer.Changed += Notify;
        Matcher.Changed += Notify;
        Aligner.Changed = e => Renderer.Aligning = e;
        Aligner.Done = (e, o) =>
        {
            if (o == null) Repaired.Remove(e); else Repaired[e] = o;
            MarkAligned(e); Arranger.Refill(e);
            ForgetBreaths(e); Renderer.Refresh(e); Notify();
        };
        Aligner.Report = m => Message = m;
        Arranger.Report = m => Message = "No se pudo acomodar: " + m;
        Arranger.Done = Arranged;
    }

    // Avisos a la interfaz, juntados.
    public event Action? Changed;
    public event Action<double>? Moved;
    bool notifying;
    public void Notify()
    {
        if (notifying) return;
        notifying = true;
        context.Post(_ => { notifying = false; Changed?.Invoke(); }, null);
    }
    bool Set<T>(ref T field, T value)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value; Notify(); return true;
    }

    public List<Track> Tracks { get; private set; } = [];
    public List<ChannelGroup> Groups { get; private set; } = [];
    public int Count => Tracks.Count;
    public double Duration { get; private set; } = 1;
    public bool CanUndo => past.Count > 0;
    public bool CanRedo => future.Count > 0;

    void SetTracks(List<Track> t)
    {
        Tracks = t;
        Duration = Math.Max(1, t.Count == 0 ? 1 : t.Max(x => x.Peaks.Duration));
        Sync(); Touched(); Notify();
    }

    HashSet<int> selected = [];
    public HashSet<int> Selected
    {
        get => selected;
        set
        {
            if (selected.SetEquals(value)) return;
            selected = new(value); Relisten();
            if (FocusTrack is int f && !selected.Contains(f)) { FocusTrack = null; ChosenEdits = []; }
            if (matchVolume) Match();
            Notify();
        }
    }
    DeskLayout layout = DeskLayout.All;
    public DeskLayout Layout { get => layout; set => Set(ref layout, value); }
    ListenMode listen = ListenMode.Processed;
    public ListenMode Listen { get => listen; set { if (Set(ref listen, value)) Engine?.SetProcessed(value == ListenMode.Processed); } }
    Workspace workspace;
    public Workspace Workspace { get => workspace; set { if (Set(ref workspace, value)) OpenTool = value == Workspace.Classic ? Tool.Dynamics : Tool.Levels; } }
    Tool? openTool = Tool.Dynamics;
    public Tool? OpenTool { get => openTool; set { if (Set(ref openTool, value)) { Retool(); Relisten(); } } }
    Tool? hearing;
    /// Herramienta de la que se oye solo lo que quita.
    public Tool? Hearing { get => hearing; set { if (Set(ref hearing, value)) Engine?.SetRemoved(value); } }
    bool matchVolume;
    public bool MatchVolume { get => matchVolume; set { matchVolume = value; Match(); Notify(); } }
    public readonly Matcher Matcher = new();
    SilenceTab silenceTab;
    public SilenceTab SilenceTab { get => silenceTab; set => Set(ref silenceTab, value); }
    public readonly Dictionary<EditKind, HashSet<int>> Analyzed = [];
    public HashSet<string> Skipped = [];
    bool audition;
    public bool Audition { get => audition; set { if (value == audition) return; audition = value && !Locked; Sync(); Notify(); } }
    public HashSet<int> ChosenEdits = [];
    public int? FocusTrack;
    EditKind? editFilter;
    public EditKind? EditFilter { get => editFilter; set => Set(ref editFilter, value); }
    public int? Anchor;
    int nextEdit = 1;
    double? stopAt;
    TimeSelection? range;
    public TimeSelection? Range { get => range; set => Set(ref range, value); }
    double zoomLevel = 1, offset;
    public double ZoomLevel { get => zoomLevel; set => Set(ref zoomLevel, value); }
    public double Offset { get => offset; private set => Set(ref offset, value); }
    bool zoomTool;
    public bool ZoomTool { get => zoomTool; set => Set(ref zoomTool, value); }
    OneView oneView;
    public Shown Shown
    {
        get => classic ? Shown.Classic : (Shown)(int)oneView;
        set { if (value != Shown.Classic) oneView = (OneView)(int)value; Classic = value == Shown.Classic; Notify(); }
    }
    ThemeChoice theme;
    public ThemeChoice Theme { get => theme; set { if (Set(ref theme, value)) Prefs.Set("tema", value.ToString()); } }
    bool classic;
    public bool Classic
    {
        get => classic;
        set { if (!Set(ref classic, value)) return; Prefs.Set("vista", value ? "clasica" : "detallada"); Renderer.Eager = value; if (!value) HoldBefore(false); }
    }
    RulerUnit rulerUnit;
    public RulerUnit RulerUnit { get => rulerUnit; set { if (Set(ref rulerUnit, value)) Prefs.Set("reglaClasica", value == RulerUnit.Db ? "dB" : "%"); } }
    public bool Holding { get; private set; }
    ListenMode heldFrom = ListenMode.Processed;
    /// «Antes»: mientras se mantiene, suena y se ve el original.
    public void HoldBefore(bool on)
    {
        if (on == Holding || (on && Count == 0)) return;
        Holding = on;
        if (on) { heldFrom = Listen; Listen = ListenMode.Original; } else Listen = heldFrom;
        Notify();
    }
    /// Shift+clic: el extremo de la selección que queda quieto.
    public static double AnchorFor(double t, Span? r, double cursor) => r is Span s ? (Math.Abs(t - s.Lo) < Math.Abs(t - s.Hi) ? s.Hi : s.Lo) : cursor;
    double railWidth;
    public double RailWidth { get => railWidth; set { if (Set(ref railWidth, value)) Prefs.Set("railWidth", value.ToString(System.Globalization.CultureInfo.InvariantCulture)); } }
    public const double MaxTall = 16;
    double tall = 1;
    public double Tall { get => tall; set => Set(ref tall, value); }
    bool railMini;
    public bool RailMini { get => railMini; set { if (Set(ref railMini, value)) Prefs.Set("railMini", value ? "1" : "0"); } }
    public readonly ViewStore Views = new();
    (double Zoom, double Offset, Span Span)? zoomBack;
    public Daw? Daw;
    double rowHeight = 70;
    public static readonly (double Lo, double Hi) Heights = (30, 150);
    public double RowHeight { get => rowHeight; set => Set(ref rowHeight, Math.Clamp(value, Heights.Lo, Heights.Hi)); }
    bool showTools = true;
    public bool ShowTools { get => showTools; set { if (Set(ref showTools, value) && !value) Hearing = null; } }
    public bool Dragging;
    public int Guide { get; private set; }
    public int BleedFrom { get; private set; } = -1;
    public readonly Dictionary<int, Repaired> Repaired = [];
    string? message;
    public string? Message { get => message; set { message = value; Notify(); } }
    public Export? Export;
    /// Mientras se exporta o se abre una sesión no se puede tocar nada.
    public bool Locked;
    public readonly Dictionary<int, List<Breath>> Found = [];
    public (int Done, int Total)? Analysis { get; private set; }
    public bool Stale { get; private set; }
    public readonly Aligner Aligner = new();
    public string? File { get; private set; }
    public bool Dirty { get; private set; }
    public List<Missing> MissingTracks { get; private set; } = [];
    public bool AskMissing;
    string saved = new SessionContent([], [], null, null, null).Signature();
    public PresetLibrary Library { get; private set; }
    bool libraryReadable = true;
    public double? MeterDb = -240;
    public bool MeterOver;
    int meterRun;
    public readonly Renderer Renderer = new();
    int nextGroup = 6;
    double time;
    public double Time { get => time; private set { time = value; Moved?.Invoke(value); } }
    public bool Playing { get; private set; }
    public bool AlignGuides { get; private set; }

    sealed record Desk(List<Track> Tracks, List<ChannelGroup> Groups, int Guide, int Bleed, bool AlignGuides);
    readonly List<Desk> past = [], future = [];
    string? lastKey;
    DateTime lastEdit = DateTime.MinValue;

    public sealed class Sent { public Chain? Chain; public List<Edit>? Edits; public bool? Audible; }
    public AudioEngine? Engine { get; private set; }
    readonly Dictionary<int, Sent> sent = [];
    bool deviceReady;
    public int Loading { get; private set; }
    /// Las pruebas no abren la salida de audio.
    public bool Silent;

    // MARK: Consultas
    public double SpanSeconds => Duration / ZoomLevel;
    public Span Visible => new(Offset, Offset + SpanSeconds);
    public List<Track> Chosen => Tracks.Where(t => Selected.Contains(t.Id)).ToList();
    public Track? CurrentTrack => Tracks.FirstOrDefault(t => Selected.Contains(t.Id)) ?? Tracks.FirstOrDefault();
    static readonly Chain StartChain = new();
    /// La cadena del canal elegido. Solo lectura: cambiar con Tune o EditChain.
    public Chain Chain => CurrentTrack?.Chain ?? StartChain;
    public string Target
    {
        get
        {
            var c = Chosen;
            return Count == 0 ? "ningún canal" : c.Count == Count ? $"Todos los canales ({c.Count})" : c.Count == 1 ? c[0].Name : $"{c.Count} canales elegidos";
        }
    }
    public bool Audible(Track t) => Tracks.Any(x => x.Solo) ? t.Solo : !t.Mute;
    readonly Rendered empty = new(new Peaks { Up = [0], Down = [0] });
    public Wave? WaveOf(Track t) => t.EngineId is int e ? Renderer.Wave(e, t.Peaks) : null;
    public Rendered Rendered(Track t) => WaveOf(t)?.Data ?? empty;
    public double PeakDb(Track t) { var r = Rendered(t); return Db.Of(Listen == ListenMode.Processed ? r.Peak : r.SourcePeak); }
    public bool HasAudio => Tracks.Any(t => t.EngineId != null);
    AudioEngine? Live => HasAudio ? Engine : null;

    // MARK: Motor
    /// Único punto que le cuenta los cambios al motor, y solo lo que cambió.
    void Sync()
    {
        if (Engine is not AudioEngine engine) return;
        WarmPauses();
        var present = new HashSet<int>(); var heardCount = 0;
        var toSend = new List<(int, Track, Chain, Chain?, List<Edit>?)>();
        foreach (var t in Tracks)
        {
            if (t.EngineId is not int e) continue;
            present.Add(e);
            if (!sent.TryGetValue(e, out var s)) sent[e] = s = new Sent();
            var v = Heard(t);
            var c = t.Chain.Heard();
            if (Audition && v.Any(x => x.Id == 0)) c.On.Add(Tool.Silence);
            var chain = s.Chain == null || !s.Chain.Equals(c);
            var edits = s.Edits == null || !s.Edits.SequenceEqual(v);
            var on = Audible(t); if (on) heardCount++;
            if (chain || edits) { toSend.Add((e, t, c, chain ? c : null, edits ? v : null)); s.Chain = c; s.Edits = v.Select(x => x.Copy()).ToList(); }
            if (s.Audible != on) { engine.SetAudible(e, on); s.Audible = on; }
        }
        Renderer.Present = present;
        foreach (var (e, t, c, chain, edits) in toSend) Renderer.Request(e, t.Peaks, c, chain, edits);
        Align();
        Arrange();
        Relisten();
        // Un canal borrado se puede deshacer: queda mudo, y solo se libera cuando ya no está en ningún lado.
        var gone = sent.Keys.Where(e => !present.Contains(e)).ToList();
        if (gone.Count > 0)
        {
            var kept = past.Concat(future).SelectMany(d => d.Tracks).Select(t => t.EngineId).ToHashSet();
            foreach (var e in gone)
            {
                if (!kept.Contains(e)) { engine.Remove(e); sent.Remove(e); Renderer.Forget(e); Aligner.Forget(e); Arranger.Forget(e); Renderer.Aligned.Remove(e); Found.Remove(e); Repaired.Remove(e); }
                else if (sent[e].Audible != false) { engine.SetAudible(e, false); sent[e].Audible = false; }
            }
        }
        engine.SetMonitorGain(-10 * Math.Log10(Math.Max(1, heardCount)));
        if (Hearing is Tool h && !Chosen.Any(t => t.Chain.On.Contains(h))) Hearing = null;
        Match();
    }
    void AuditionChanged() { if (Audition) Sync(); Notify(); }
    void Match()
    {
        var items = Tracks.Where(t => t.EngineId != null && t.Path != null)
            .Select(t => new Matcher.Item(t.EngineId!.Value, t.Path!, t.Peaks, t.Chain.Copy(), Heard(t).Select(x => x.Copy()).ToList(), Selected.Contains(t.Id))).ToList();
        Matcher.Update(items, matchVolume, Engine);
    }
    void Retool()
    {
        if (Hearing != OpenTool) Hearing = null;
        Renderer.RemovedTool = OpenTool is Tool t && ToolInfo.Removable.Contains(t) ? t : null;
    }
    public void Hear(Tool t)
    {
        if (Hearing == t) { Hearing = null; return; }
        if (!HasAudio) return;
        OpenTool = t;
        if (!Chain.On.Contains(t)) EditChain(c => c.On.Add(t));
        Hearing = t;
    }
    /// Cuántas zonas bajó y cuánto como máximo. null: todavía se calcula.
    public (int Zones, double Db)? RemovedSummary(Tool tool)
    {
        var zones = 0; float top = 0;
        foreach (var t in Chosen.Where(t => t.Chain.On.Contains(tool)))
        {
            if (t.EngineId is not int e) continue;
            var r = Renderer.Wave(e, t.Peaks).Data.Removed;
            if (r == null || r.Tool != tool || !r.Chain.Heard().Equals(t.Chain.Heard())) return null;
            var (n, m) = Zones(r.Db); zones += n; top = Math.Max(top, m);
        }
        return (zones, top);
    }
    public static (int, float) Zones(float[] db)
    {
        int n = 0, last = -100; float top = 0;
        for (var k = 0; k < db.Length; k++) if (db[k] >= 1) { if (k - last > 5) n++; last = k; top = Math.Max(top, db[k]); }
        return (n, top);
    }
    AudioEngine? OpenEngine()
    {
        if (Engine != null) return Engine;
        try { Engine = AudioEngine.Create(); }
        catch (DllNotFoundException) { Message = "Falta PipoBoxEngine.dll. Volvé a instalar PipoBox."; return null; }
        if (Engine == null) { Message = "No se pudo iniciar el motor de audio."; return null; }
        Engine.SetProcessed(Listen == ListenMode.Processed);
        if (!Silent)
            try { Engine.OpenDevice(); deviceReady = true; }
            catch (EngineError e) { Message = "No se pudo abrir la salida de audio: " + e.Message; }
        Renderer.Engine = Engine; Aligner.Engine = Engine; Arranger.Engine = Engine;
        return Engine;
    }
    /// Los arreglos que cada canal pide.
    void Align()
    {
        var guides = GuideSet;
        var source = Tracks.FirstOrDefault(t => t.Id == BleedFrom)?.EngineId;
        var want = new Dictionary<int, Repair>();
        foreach (var t in Tracks)
        {
            if (t.EngineId is not int e) continue;
            var r = new Repair();
            if (t.Chain.On.Contains(Tool.Declick)) r = r with { Declick = Math.Max(0, t.Chain.Voices.Declick) };
            if (source is int s && s != e && t.Chain.On.Contains(Tool.Bleed) && t.Chain.Voices.Bleed > 0) r = r with { Bleed = s, BleedAmount = t.Chain.Voices.Bleed };
            if (t.OldAlign && TargetOf(t, guides)?.EngineId is int g && g != e && t.Chain.On.Contains(Tool.Align) && t.Chain.Voices.Align > 0) r = r with { Guide = g, Amount = t.Chain.Voices.Align };
            if (r != new Repair()) want[e] = r;
        }
        foreach (var e in Aligner.Want(want, Renderer.Present, sent.Keys))
        {
            ForgetBreaths(e);
            if (Repaired.TryGetValue(e, out var had) && had.To != want.GetValueOrDefault(e)) Repaired.Remove(e);
        }
    }
    /// Se movieron frases: las pausas se vuelven a buscar y las respiraciones se corren con su sonido.
    void ForgetPauses(Track t, Func<double, double> at)
    {
        pauseCache.Remove(t.Id); proposalCache.Clear();
        if (t.EngineId is not int e || !Found.TryGetValue(e, out var list)) return;
        Found[e] = list.Select(b => { var a = at(b.Span.Lo); return b with { Span = new(a, Math.Max(a, at(b.Span.Hi))) }; }).ToList();
    }
    /// Cambió el audio de un canal: lo aplicado queda, pero el análisis ya no vale.
    void ForgetBreaths(int e)
    {
        var had = Found.Remove(e);
        var t = Tracks.FirstOrDefault(x => x.EngineId == e);
        if (t == null) return;
        pauseCache.Remove(t.Id); proposalCache.Clear();
        var looked = Analyzed.Values.Any(v => v.Contains(t.Id));
        if (had || looked || t.Edits.Any(x => x.Kind != EditKind.Manual)) Stale = true;
        foreach (var v in Analyzed.Values) v.Remove(t.Id);
    }
    /// Al salir: para el audio y suelta el motor.
    public void Shutdown()
    {
        meterRun++; playRun++; Playing = false; Engine?.Pause();
        Renderer.Stop(); Matcher.Stop(); Export?.Cancel(); Daw?.Cancel(); Aligner.Stop(); CancelAnalysis();
        if (Loading == 0 && Renderer.Running.Count == 0 && Aligner.Running.Count == 0 && Arranger.Idle && align.Job == null && Analysis == null && Export?.Phase != ExportPhase.Running)
        {
            Engine?.Destroy(); Engine = null; Renderer.Engine = null; Aligner.Engine = null; Arranger.Engine = null; sent.Clear();
        }
    }
    /// Reducción del canal elegido en el cursor, promedio de los últimos 80 ms.
    public double ReductionNow
    {
        get
        {
            var t = CurrentTrack;
            if (Listen != ListenMode.Processed || t == null || !t.Chain.On.Contains(Tool.Dynamics) || !t.Chain.CompressorActive) return 0;
            var r = Rendered(t).Reduction;
            int end = (int)(Time * t.Peaks.Rate), from = Math.Max(0, end - (int)(0.08 * t.Peaks.Rate));
            if (end < 0 || end >= r.Length) return 0;
            double s = 0; for (var i = from; i <= end; i++) s += r[i];
            return s / (end - from + 1);
        }
    }

    // MARK: Cambios con Deshacer
    Desk Snapshot() => new(Tracks, Groups, Guide, BleedFrom, AlignGuides);
    public void NewStep() => lastKey = null;
    public const string Comparing = "comparar", Aligning = "alinear";
    sealed class Draft { public List<Track> Tracks = []; public List<ChannelGroup> Groups = []; public int Guide, Bleed; public bool AlignGuides; }
    void ChangeDesk(string? key, Action<Draft> f)
    {
        if (Locked) return;
        var join = key != null && key == lastKey && (key == Comparing || key == Aligning || (DateTime.UtcNow - lastEdit).TotalSeconds < 0.9);
        lastKey = key; lastEdit = DateTime.UtcNow;
        var old = Snapshot();
        if (!join) { past.Add(old); if (past.Count > 50) past.RemoveAt(0); }
        future.Clear();
        var d = new Draft { Tracks = Tracks.Select(t => t.Copy()).ToList(), Groups = Groups.Select(g => g with { }).ToList(), Guide = Guide, Bleed = BleedFrom, AlignGuides = AlignGuides };
        f(d);
        Stick(old.Tracks, d.Tracks);
        Groups = d.Groups; Guide = d.Guide; AlignGuides = d.AlignGuides; BleedFrom = d.Bleed;
        SetTracks(d.Tracks);
    }
    public void Change(Action<List<Track>> f, string? key = null) => ChangeDesk(key, d => f(d.Tracks));
    public void EditChain(Action<Chain> f, string? key = null)
    {
        if (Count == 0) return;
        Change(list => { foreach (var t in list) if (Selected.Contains(t.Id)) f(t.Chain); }, key);
    }
    /// Mover un control: cambia el valor y enciende su herramienta en los elegidos, en el mismo paso de Deshacer.
    public void Tune(Action<Chain> f, string? key = null)
    {
        if (Count == 0) return;
        Change(list =>
        {
            var ids = list.Where(t => Selected.Contains(t.Id)).ToList();
            var moved = new HashSet<Tool>();
            foreach (var t in ids) { var old = t.Chain.Copy(); f(t.Chain); moved.UnionWith(t.Chain.ToolsChangedFrom(old)); }
            foreach (var t in ids) t.Chain.On.UnionWith(moved);
        }, key);
    }
    public void Compare(DynamicsModel m)
    {
        if (Count == 0) return;
        Listen = ListenMode.Processed;
        if (Chosen.All(t => t.Chain.Model == m && (m == DynamicsModel.Off || t.Chain.On.Contains(Tool.Dynamics)))) return;
        EditChain(c => { c.Model = m; if (m != DynamicsModel.Off) c.On.Add(Tool.Dynamics); }, Comparing);
    }
    public bool Enough(Tool t) => t switch
    {
        Tool.Levels => Chosen.Count >= 2,
        Tool.Align => Chosen.Count >= 2 || Chosen.Any(x => TargetOf(x) != null),
        _ => true
    };
    public void Toggle(Tool t) { var on = !Chain.On.Contains(t); EditChain(c => { if (on) c.On.Add(t); else c.On.Remove(t); }); }
    public void Undo() { if (Locked || past.Count == 0) return; var d = past[^1]; past.RemoveAt(past.Count - 1); future.Add(Snapshot()); Restore(d); }
    public void Redo() { if (Locked || future.Count == 0) return; var d = future[^1]; future.RemoveAt(future.Count - 1); past.Add(Snapshot()); Restore(d); }
    void Restore(Desk d)
    {
        if (d.Tracks.Count == 0) Quiet();
        var moved = d.Tracks.Select(t => t.Copy()).ToList();
        Stick(Tracks, moved, edits: false);
        Groups = d.Groups; Guide = d.Guide; AlignGuides = d.AlignGuides; BleedFrom = d.Bleed;
        lastKey = null; range = null;
        var keep = selected.Intersect(moved.Select(t => t.Id)).ToHashSet();
        selected = keep.Count == 0 && moved.Count > 0 ? [moved[0].Id] : keep;
        SetTracks(moved);
        SetOffset(Offset);
    }
    void FixSelection()
    {
        var keep = selected.Intersect(Tracks.Select(t => t.Id)).ToHashSet();
        if (keep.Count == 0 && Tracks.Count > 0) keep = [Tracks[0].Id];
        Selected = keep;
    }
    /// Antes de quedarse sin canales: nada sonando.
    void Quiet() { if (Playing) TogglePlay(); Hearing = null; Seek(0); Offset = 0; ZoomLevel = 1; }
    public void Update(int id, Action<Track> f, string? key = null) => Change(list => { var t = list.Find(x => x.Id == id); if (t != null) f(t); }, key);
    public void Remove(int id)
    {
        if (Locked || !Tracks.Any(t => t.Id == id)) return;
        if (Tracks.Count == 1) Quiet();
        ChangeDesk(null, d => { d.Tracks.RemoveAll(t => t.Id == id); foreach (var g in d.Groups) if (g.Guide == id) g.Guide = null; });
        range = null; FixSelection();
        var lost = new List<string>();
        if (id == Guide && Tracks.Any(t => t.OldAlign && t.Chain.On.Contains(Tool.Align))) lost.Add("Quitaste la guía: los canales quedan sin alinear. Elegí otra en Alinear tiempos.");
        if (id == BleedFrom && Tracks.Any(t => t.Chain.On.Contains(Tool.Bleed))) lost.Add("Quitaste el canal que se colaba: la filtración queda sin quitar. Elegí otro en Quitar filtración.");
        if (lost.Count > 0) Message = string.Join("\n", lost);
    }
    public bool HasGuide => Tracks.Any(t => t.Id == Guide);
    public void SetGuide(int id)
    {
        if (id == Guide || !Tracks.Any(t => t.Id == id)) return;
        ChangeDesk(null, d => { d.Guide = id; TurnOn(Tool.Align, d.Tracks, Selected.Union([id]).Count() >= 2); });
    }
    public void SetGroupGuides(Dictionary<int, int?> list)
    {
        if (!list.Any(x => Group(x.Key) is { } g && g.Guide != x.Value)) return;
        ChangeDesk(null, d =>
        {
            foreach (var g in d.Groups) if (list.TryGetValue(g.Id, out var v)) g.Guide = v;
            TurnOn(Tool.Align, d.Tracks, Selected.Count >= 2);
        });
    }
    public void SetAlignGuides(bool on) { if (on != AlignGuides) ChangeDesk(null, d => d.AlignGuides = on); }
    void TurnOn(Tool t, List<Track> list, bool needs) { if (needs) foreach (var x in list) if (Selected.Contains(x.Id)) x.Chain.On.Add(t); }
    public string? BleedName => Tracks.FirstOrDefault(t => t.Id == BleedFrom)?.Name;
    public void SetBleed(int id)
    {
        if (id == BleedFrom || !Tracks.Any(t => t.Id == id)) return;
        ChangeDesk(null, d => { d.Bleed = id; TurnOn(Tool.Bleed, d.Tracks, !Selected.SetEquals([id])); });
    }
    public List<Repaired> Results(Tool tool) => Chosen.Where(t => t.EngineId is int e && Repaired.ContainsKey(e)).Select(t => Repaired[t.EngineId!.Value])
        .Where(r => tool == Tool.Declick ? r.To.Declick > 0 : r.To.Bleed != null).ToList();

    // MARK: Elegir canales
    public void Pick(int id) { var s = new HashSet<int>(Selected); if (!s.Add(id) && s.Count > 1) s.Remove(id); Selected = s; }
    public void PickAll() => Selected = Selected.Count == Count ? Tracks.Take(1).Select(t => t.Id).ToHashSet() : Tracks.Select(t => t.Id).ToHashSet();
    public HashSet<int> Members(int g) => Tracks.Where(t => t.Group == g).Select(t => t.Id).ToHashSet();
    public void Show(DeskLayout l) { if (l == DeskLayout.One && CurrentTrack is { } c) Selected = [c.Id]; Layout = l; }

    // MARK: Grupos
    public ChannelGroup? Group(int id) => Groups.Find(g => g.Id == id);
    public uint Hex(Track t) => Group(t.Group)?.Hex ?? ChannelGroup.NoneHex;
    public int? AddGroup(string name, HashSet<int>? moving = null)
    {
        var n = name.Trim();
        if (n.Length == 0) return null;
        var id = nextGroup++;
        var used = Groups.Select(g => g.Hex).ToHashSet();
        var hex = ChannelGroup.Palette.Where(p => !used.Contains(p.Hex)).Select(p => (uint?)p.Hex).FirstOrDefault() ?? ChannelGroup.Palette[id % ChannelGroup.Palette.Length].Hex;
        ChangeDesk(null, d => { d.Groups.Add(new ChannelGroup { Id = id, Name = n, Hex = hex }); foreach (var t in d.Tracks) if (moving?.Contains(t.Id) == true) t.Group = id; });
        return id;
    }
    void EditGroup(int id, Action<ChannelGroup> f)
    {
        if (Group(id) is not { } old) return;
        var g = old with { }; f(g);
        if (g != old) ChangeDesk(null, d => { var i = d.Groups.FindIndex(x => x.Id == id); if (i >= 0) d.Groups[i] = g; });
    }
    public void RenameGroup(int id, string name) { var n = name.Trim(); if (n.Length > 0) EditGroup(id, g => g.Name = n); }
    public void ColorGroup(int id, uint hex) => EditGroup(id, g => g.Hex = hex);
    public void MoveGroup(int id, int step)
    {
        var i = Groups.FindIndex(g => g.Id == id);
        if (i < 0 || i + step < 0 || i + step >= Groups.Count) return;
        ChangeDesk(null, d => (d.Groups[i], d.Groups[i + step]) = (d.Groups[i + step], d.Groups[i]));
    }
    public void RemoveGroup(int id)
    {
        if (Group(id) == null) return;
        ChangeDesk(null, d => { d.Groups.RemoveAll(g => g.Id == id); foreach (var t in d.Tracks) if (t.Group == id) t.Group = ChannelGroup.None; });
    }
    public void Assign(HashSet<int> ids, int group)
    {
        if (!Tracks.Any(t => ids.Contains(t.Id) && t.Group != group)) return;
        Change(list => { foreach (var t in list) if (ids.Contains(t.Id)) t.Group = group; });
    }

    // MARK: Volumen y análisis
    public void Normalize(double percent) => Change(list =>
    {
        foreach (var t in list.Where(t => Selected.Contains(t.Id)))
            if (t.Peaks.Peak > 0) { t.Chain.Gain = Db.Of(percent / 100 / t.Peaks.Peak); t.Chain.On.Add(Tool.Amplify); }
    });
    public Task? Analyze(EditKind k)
    {
        if (Count == 0 || Locked) return null;
        if (k == EditKind.Breath) return AnalyzeBreaths();
        Stale = false; Propose(k, Chosen.Select(t => t.Id).ToHashSet());
        return null;
    }
    /// Deja a la vista la propuesta de esos canales.
    public void Propose(EditKind k, HashSet<int> ids)
    {
        var list = Tracks.Select(t => t.Copy()).ToList();
        foreach (var t in list.Where(t => ids.Contains(t.Id))) if (k == EditKind.Auto) t.AppliedSilence = null; else t.AppliedBreath = null;
        var prefixes = ids.Select(i => $"{i} {k} ").ToList();
        Skipped = Skipped.Where(key => !prefixes.Any(key.StartsWith)).ToHashSet();
        if (!Analyzed.TryGetValue(k, out var set)) Analyzed[k] = set = [];
        set.UnionWith(ids);
        SetTracks(list);
    }
    public bool FoundNone => Chosen.All(t => t.EngineId is not int e || !Found.TryGetValue(e, out var f) || f.Count == 0);
    Task? AnalyzeBreaths()
    {
        Stale = false;
        var ids = Chosen.Where(t => t.EngineId != null).Select(t => t.EngineId!.Value).ToList();
        if (Engine is not AudioEngine engine || ids.Count == 0 || Analysis != null) return null;
        Analysis = (0, ids.Count); Notify();
        return Run();
        async Task Run()
        {
            while (Aligner.Pending.Count > 0) await Task.Delay(50); // sobre el audio ya alineado
            var failed = new List<string>(); var good = new HashSet<int>();
            var gate = new SemaphoreSlim(Aligner.Limit);
            var tasks = ids.Select(async e =>
            {
                await gate.WaitAsync();
                try
                {
                    var audio = Aligner.Applied.GetValueOrDefault(e);
                    try
                    {
                        var b = await Task.Run(() => engine.Breaths(e));
                        if (Aligner.Applied.GetValueOrDefault(e) == audio && !Aligner.Pending.Contains(e)) { Found[e] = b; good.Add(e); } else Stale = true;
                    }
                    catch (EngineError x) { if (Renderer.Present.Contains(e)) failed.Add(x.Message); }
                    Analysis = (Analysis!.Value.Done + 1, ids.Count); Notify();
                }
                finally { gate.Release(); }
            }).ToList();
            await Task.WhenAll(tasks);
            Analysis = null;
            Propose(EditKind.Breath, Tracks.Where(t => t.EngineId is int e && good.Contains(e)).Select(t => t.Id).ToHashSet());
            if (failed.Count > 0) Message = $"No se pudieron analizar {failed.Count} canales: {failed[0]}";
            Notify();
        }
    }

    // MARK: Exportar
    public bool CanExport => HasAudio;
    public void StartExport() { if (CanExport && !Locked && Export == null) { Export = new Export(this); Notify(); } }
    public void StartDaw()
    {
        if (!CanExport || Export != null) return;
        var d = Daw ??= new Daw(this); d.Card = true;
        if (d.Current == null || d.Ready?.Ids.SequenceEqual(d.Chosen.Select(t => t.Id)) != true) d.Prepare();
        Notify();
    }
    /// Todo lo pedido ya está en el motor.
    public async Task Settled(Func<bool>? stop = null)
    {
        while (Loading > 0 || Aligner.Pending.Count > 0 || !Arranger.Idle) { if (stop?.Invoke() == true) return; await Task.Delay(30); }
        await Renderer.Delivered();
    }

    // MARK: Sesión
    public string Title => File != null ? Path.GetFileNameWithoutExtension(File) + (Dirty ? " •" : "") : Dirty ? "Sin guardar •" : "PipoBox";
    public bool Free => !Locked && Export == null && Loading == 0;
    public string MissingText
    {
        get
        {
            var names = MissingTracks.Select(m => m.Track.Path.Split('/', '\\').Last()).ToList();
            return "No encontré:\n" + string.Join("\n", names.Take(10)) + (names.Count > 10 ? $"\ny {names.Count - 10} más" : "") + "\nSi guardás sin ellos, se conservan en la sesión.";
        }
    }
    SessionContent Content()
    {
        var list = Tracks.Where(t => t.Path != null).Select(t => (t.Id, T: new SessionTrack
        {
            Path = t.Path!, Name = t.Name, Group = t.Group, Chain = t.Chain.Copy(), Mute = t.Mute, Solo = t.Solo,
            Edits = t.Edits.Select(e => e.Copy()).ToList(), Phrasing = t.Phrasing?.Copy(), OldAlign = t.OldAlign ? true : null
        })).ToList();
        foreach (var m in MissingTracks)
        {
            var t = m.Track.Copy(); if (Group(t.Group) == null) t.Group = ChannelGroup.None;
            list.Insert(Math.Min(m.Position, list.Count), (m.Id, t));
        }
        // Los rellenos apuntan a un canal por su lugar en el archivo.
        var place = new Dictionary<int, int>();
        for (var i = 0; i < list.Count; i++) place.TryAdd(list[i].Id, i);
        foreach (var (id, t) in list)
            if (Tracks.Any(x => x.Id == id))
                foreach (var p in t.Phrasing?.Phrases ?? []) if (p.Fill is { } f) f.Track = place.GetValueOrDefault(f.Track, -1);
        var groups = Groups.Select(g => g with { Guide = g.Guide is int v && place.TryGetValue(v, out var at) ? at : null }).ToList();
        int? Where(int id) => place.TryGetValue(id, out var at) ? at : null;
        return new SessionContent(list.Select(x => x.T).ToList(), groups, Where(Guide), Where(BleedFrom), AlignGuides ? true : null);
    }
    public bool CanSave => Count > 0 || MissingTracks.Count > 0;
    void Touched() => Dirty = !(Tracks.Count == 0 && MissingTracks.Count == 0) && Content().Signature() != saved;
    public void Discard() { saved = Content().Signature(); Dirty = false; }
    public bool Save(string path)
    {
        if (!CanSave) return false;
        var c = Content(); var signature = c.Signature();
        try
        {
            new SessionFile
            {
                Tracks = c.Tracks, Groups = c.Groups, Guide = c.Guide, Bleed = c.Bleed, AlignGuides = c.AlignGuides, Zoom = ZoomLevel, Offset = Offset, RowHeight = RowHeight,
                Layout = Layout == DeskLayout.All ? "Todos los canales" : "Un canal", Workspace = Workspace == Workspace.Classic ? "Clásico" : "Voces"
            }.Write(path);
        }
        catch (Exception e) { Message = "No se pudo guardar la sesión: " + e.Message; return false; }
        File = path; saved = signature; Dirty = false; Notify();
        return true;
    }
    public void Reset() { if (Free) Replace([], [], 0, -1, [], null, false); }
    void Replace(List<Track> tracks, List<ChannelGroup> groups, int lead, int bleed, List<Missing> lost, string? path, bool together)
    {
        if (Playing) TogglePlay();
        Hearing = null; ResetAlign(); past.Clear(); future.Clear(); audition = false; Analyzed.Clear(); Skipped = []; Found.Clear(); Stale = false; range = null;
        ChosenEdits = []; FocusTrack = null; pauseCache.Clear(); proposalCache.Clear(); stopAt = null;
        nextEdit = tracks.SelectMany(t => t.Edits).Concat(lost.SelectMany(m => m.Track.Edits ?? [])).Select(e => e.Id).DefaultIfEmpty(0).Max() + 1;
        MissingTracks = lost; File = path; Groups = groups; Guide = lead; AlignGuides = together; BleedFrom = bleed; Repaired.Clear();
        nextGroup = Math.Max(6, groups.Select(g => g.Id).DefaultIfEmpty(0).Max() + 1);
        selected = tracks.Select(t => t.Id).ToHashSet(); SetTracks(tracks);
        ZoomLevel = 1; Views.Clear(); zoomBack = null; Daw = null; Rewind(); Discard(); Notify();
    }
    /// Abre los audios en segundo plano. Cada resultado queda en su lugar.
    async Task<List<(int Id, Peaks? Peaks, string Error)>> Load(List<string> paths)
    {
        var o = new List<(int, Peaks?, string)>();
        if (paths.Count == 0) return o;
        if (OpenEngine() is not AudioEngine engine) return paths.Select(_ => (-1, (Peaks?)null, "Sin motor de audio")).ToList();
        Loading++; Renderer.Opening(paths.Count);
        try
        {
            foreach (var p in paths)
            {
                o.Add(await Task.Run(() =>
                {
                    try
                    {
                        var id = engine.Add(p);
                        try { return (id, (Peaks?)Peaks.Read(engine, id), ""); }
                        catch (Exception) { engine.Remove(id); return (-1, null, "No se pudo dibujar: " + Path.GetFileName(p)); }
                    }
                    catch (EngineError e) { return (-1, (Peaks?)null, e.Message); }
                }));
                Renderer.OpenedOne();
            }
        }
        finally { Loading--; Renderer.OpeningDone(paths.Count); }
        return o;
    }
    Track Make(int id, SessionTrack s, int engine, Peaks p, string path, bool old)
    {
        var edits = s.Edits?.Select(e => e.Copy()).ToList()
            ?? EditPlan.Legacy(s.Cuts ?? [], s.Soft ?? [], [], s.Chain.Silence).Select(x => new Edit { Id = NewEdit(), Kind = x.Item1, Shape = x.Item2, Origin = x.Item2 with { } }).ToList();
        return new Track
        {
            Id = id, Name = s.Name, Group = s.Group, Peaks = p, Chain = s.Chain.Copy(), Mute = s.Mute, Solo = s.Solo, Edits = edits, EngineId = engine, Path = path,
            Phrasing = s.Phrasing?.Copy(), OldAlign = s.OldAlign ?? (old && s.Chain.On.Contains(Tool.Align))
        };
    }
    /// Abre una sesión. Si el archivo no sirve, no toca nada.
    public async Task<bool> Open(string path)
    {
        if (!Free) return false;
        SessionFile doc;
        try { doc = SessionFile.Read(path); }
        catch (EngineError e) { Message = e.Message; return false; }
        catch (Exception e) { Message = $"No se pudo abrir {Path.GetFileName(path)}: {e.Message}"; return false; }
        Locked = true;
        try
        {
            var urls = doc.Tracks.Select(t => t.Resolve(path)).ToList();
            var present = Enumerable.Range(0, urls.Count).Where(i => urls[i] != null).ToList();
            var loaded = await Load(present.Select(i => urls[i]!).ToList());
            var made = new List<Track>(); var lost = new List<Missing>(); var errors = new List<string>();
            var results = present.Zip(loaded).ToDictionary(x => x.First, x => x.Second);
            for (var i = 0; i < doc.Tracks.Count; i++)
            {
                var s = doc.Tracks[i];
                if (results.TryGetValue(i, out var r))
                {
                    if (r.Peaks != null) { made.Add(Make(i, s, r.Id, r.Peaks, urls[i]!, doc.Version < 4)); continue; }
                    errors.Add(r.Error);
                }
                lost.Add(new Missing(i, i, s, doc.Version < 4));
            }
            Locked = false;
            Replace(made, doc.Groups, doc.Guide ?? -1, doc.Bleed ?? -1, lost, path, doc.AlignGuides ?? false);
            Locked = true;
            await MigrateAuto(); Discard(); Stale = false;
            ZoomLevel = Math.Clamp(doc.Zoom, TimeMap.MinZoom, TimeMap.MaxZoom(Duration)); SetOffset(doc.Offset);
            RowHeight = doc.RowHeight;
            Layout = doc.Layout == "Un canal" ? DeskLayout.One : DeskLayout.All;
            Workspace = doc.Workspace == "Voces" ? Workspace.Voices : Workspace.Classic;
            if (errors.Count > 0) Message = string.Join("\n", lost.Count > errors.Count ? errors.Append(MissingText) : errors);
            else if (lost.Count > 0) { AskMissing = true; Notify(); }
            return true;
        }
        finally { Locked = false; Notify(); }
    }
    async Task MigrateAuto()
    {
        if (Engine is not AudioEngine engine || !Tracks.Any(t => t.Chain.AutoSilence)) return;
        await Settled();
        var list = Tracks.Select(t => t.Copy()).ToList();
        foreach (var t in list.Where(t => t.Chain.AutoSilence))
        {
            var rule = t.Chain.Silence;
            if (t.EngineId is not int e) continue;
            var d = engine.Info(e)?.duration ?? t.Peaks.Duration;
            var auto = EditPlan.Silences(engine.Silences(e, rule.Below, rule.LongerThan), d, rule);
            var all = EditPlan.Legacy(t.Edits.Where(x => x.Kind == EditKind.Manual).Select(x => x.Shape.Span), t.Edits.Where(x => x.Kind == EditKind.Breath).Select(x => x.Shape.Span), auto, rule);
            t.Edits = all.Select(x => new Edit { Id = NewEdit(), Kind = x.Item1, Shape = x.Item2, Origin = x.Item2 with { } }).ToList();
            t.Chain.AutoSilence = false; t.AppliedSilence = rule with { };
        }
        SetTracks(list);
    }
    /// Busca en una carpeta (y sus subcarpetas) los audios que faltan, por nombre.
    public async Task Locate(string folder)
    {
        if (!Free || MissingTracks.Count == 0) return;
        Locked = true;
        try
        {
            List<string> files;
            try { files = Directory.EnumerateFiles(folder, "*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true }).ToList(); }
            catch (Exception e) { Message = e.Message; return; }
            static string Name(string p) => p.Split('/', '\\').Last().Normalize().ToLowerInvariant();
            static string Parent(string p) { var a = p.Split('/', '\\'); return a.Length > 1 ? a[^2] : ""; }
            var byName = files.ToLookup(Name);
            var hits = MissingTracks.Select(m => (m, u: byName[Name(m.Track.Path)].FirstOrDefault(f => Parent(f) == Parent(m.Track.Path)) ?? byName[Name(m.Track.Path)].FirstOrDefault()))
                .Where(x => x.u != null).ToList();
            var loaded = await Load(hits.Select(x => x.u!).ToList());
            var list = Tracks.Select(t => t.Copy()).ToList(); var left = MissingTracks.ToList();
            foreach (var ((m, u), r) in hits.Zip(loaded))
            {
                if (r.Peaks == null) continue;
                list.Insert(Math.Min(m.Position, list.Count), Make(m.Id, m.Track, r.Id, r.Peaks, u!, m.Old)); left.RemoveAll(x => x.Id == m.Id);
            }
            past.Clear(); future.Clear(); MissingTracks = left; selected = list.Select(t => t.Id).ToHashSet();
            SetTracks(list);
            await MigrateAuto();
            if (left.Count > 0) Message = $"Siguen faltando {left.Count} audios. Quedan guardados en la sesión.";
        }
        finally { Locked = false; Notify(); }
    }

    // MARK: Presets
    public void EditLibrary(Action<PresetLibrary> f)
    {
        f(Library); Notify();
        if (!libraryReadable) { Message = "El preset sirve hasta cerrar la app: no se guarda para no pisar tu archivo, que no se pudo leer."; return; }
        try { Library.Save(presetsPath); }
        catch (Exception e) { Message = "No se pudo guardar el preset: " + e.Message; }
    }

    // MARK: Tiempo y transporte
    public void SetOffset(double s) => Offset = Math.Clamp(s, 0, Math.Max(0, Duration - SpanSeconds));
    public void Seek(double t) { Time = Math.Clamp(t, 0, Count > 0 ? Duration : 0); Live?.Seek(Time); }
    public void Rewind() { Time = 0; Live?.Seek(0); SetOffset(0); }
    int playRun;
    public async void TogglePlay()
    {
        if (Count == 0 && !Playing) return;
        var run = ++playRun;
        if (Playing) { Playing = false; stopAt = null; align.Loop = null; Live?.Pause(); Notify(); return; }
        stopAt = null;
        if (Live != null && !deviceReady) { Message = "No hay salida de audio abierta."; return; }
        if (Time >= Duration) Rewind();
        Playing = true; Live?.Play(); Notify();
        if (Live != null) StartMeter();
        while (run == playRun && Playing)
        {
            await Task.Delay(16);
            if (run != playRun || Live is not AudioEngine live) return;
            Time = live.IsPlaying ? Math.Min(live.Position, Duration) : Duration;
            if (align.Loop is Span l && (Time >= l.Hi || Time >= Duration)) Seek(l.Lo);
            else if (Time >= Duration || Time >= (stopAt ?? double.PositiveInfinity)) TogglePlay();
            else if (!Visible.Contains(Time)) SetOffset(Time);
        }
    }
    async void StartMeter()
    {
        var run = ++meterRun; MeterOver = false; Engine?.MasterPeak();
        var last = DateTime.UtcNow;
        while (run == meterRun)
        {
            await Task.Delay(33);
            if (run != meterRun || Engine is not AudioEngine engine) return;
            var now = DateTime.UtcNow;
            var peak = Playing ? engine.MasterPeak() : 0;
            MeterDb = Math.Max(Math.Max(20 * Math.Log10(peak), (MeterDb ?? -240) - 30 * (now - last).TotalSeconds), -240);
            if (peak > 1) MeterOver = true;
            last = now;
            MeterChanged?.Invoke();
            if (!Playing && MeterDb <= -60) return;
        }
    }
    public event Action? MeterChanged;

    // MARK: Archivos
    public static readonly string[] AudioExtensions = [".wav", ".aif", ".aiff", ".flac", ".ogg", ".mp3", ".wma"];
    public async Task Add(IEnumerable<string> paths)
    {
        var urls = Locked || Export != null ? [] : paths.Select(Path.GetFullPath).ToList();
        if (urls.Count == 0 || OpenEngine() == null) return;
        Loading++;
        try
        {
            var made = new List<(string Name, Peaks Peaks, int Id, string Path)>(); var failed = new List<string>();
            foreach (var (u, r) in urls.Zip(await Load(urls)))
                if (r.Peaks != null) made.Add((Path.GetFileNameWithoutExtension(u), r.Peaks, r.Id, u)); else failed.Add(r.Error);
            if (failed.Count > 0) Message = string.Join("\n", failed);
            if (made.Count > 0) Insert(made);
        }
        finally { Loading--; Notify(); }
    }
    /// Grupo según el nombre del archivo.
    public static int GroupOf(string name)
    {
        var n = new string(name.Normalize(System.Text.NormalizationForm.FormD).Where(c => System.Globalization.CharUnicodeInfo.GetUnicodeCategory(c) != System.Globalization.UnicodeCategory.NonSpacingMark).ToArray()).ToUpperInvariant();
        foreach (var (word, g) in new[] { ("SOPRANO", 1), ("CONTRA", 2), ("TENOR", 3), ("BAJO", 4), ("SOLISTA", 0), ("SOLIOSTA", 0) }) if (n.Contains(word)) return g;
        return 5;
    }
    void Insert(List<(string Name, Peaks Peaks, int Id, string Path)> found)
    {
        var first = Math.Max(Tracks.Select(t => t.Id).DefaultIfEmpty(-1).Max(), MissingTracks.Select(m => m.Id).DefaultIfEmpty(-1).Max()) + 1;
        var list = Groups.Select(g => g with { }).ToList();
        var made = found.Select((n, i) =>
        {
            var wanted = ChannelGroup.Initial[GroupOf(n.Name)];
            var g = list.Find(x => x.Id == wanted.Id) ?? list.Find(x => x.Name == wanted.Name) ?? wanted;
            if (!list.Contains(g)) list.Add(g);
            return new Track { Id = first + i, Name = n.Name, Group = g.Id, Peaks = n.Peaks, EngineId = n.Id, Path = n.Path };
        }).ToList();
        if (Playing) TogglePlay();
        ChangeDesk(null, d => { if (!d.Tracks.Any(t => t.Id == d.Guide)) d.Guide = first; d.Tracks.AddRange(made); d.Groups = list; });
        Live?.Seek(Time);
        proposalCache.Clear();
        foreach (var t in made) { pauseCache.Remove(t.Id); foreach (var v in Analyzed.Values) v.Remove(t.Id); }
        range = null; Selected = made.Select(t => t.Id).ToHashSet();
    }
}
