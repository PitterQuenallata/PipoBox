// Silencio (analizar, proponer, aplicar, corregir) y navegación.
namespace PipoBox;

/// Una edición o una propuesta sobre la onda.
public enum MarkState { Applied, Chosen, Off, Proposal, Discarded }
public sealed record WaveMark(int Id, string Key, Shape Shape, MarkState State)
{
    public bool IsEdit => State is MarkState.Applied or MarkState.Chosen or MarkState.Off;
}
public sealed class WaveStyle
{
    public List<WaveMark> Marks = [];
    public bool Dim, Reduction, Editable;
    public double? Threshold;
    public string Signature => $"{Dim}{Reduction}{Editable}{Threshold}|" + string.Join(";", Marks.Select(m => $"{m.Id},{m.Key},{m.State},{m.Shape}"));
}

public sealed partial class DeskModel
{
    sealed record Proposed(SilenceRule Silence, BreathRule Breath, string Edits, string Skipped, int Found, List<Proposal> List);
    readonly Dictionary<string, Proposed> proposalCache = [];
    readonly Dictionary<int, (double Below, double Longer, List<Span> List)> pauseCache = [];

    public bool SilenceOpen => ShowTools && Workspace == Workspace.Classic && OpenTool == Tool.Silence;
    public EditKind TabKind => SilenceTab == SilenceTab.Silences ? EditKind.Auto : EditKind.Breath;

    List<Span> Pauses(Track t)
    {
        var r = t.Chain.Silence;
        if (pauseCache.TryGetValue(t.Id, out var c) && c.Below == r.Below && c.Longer == r.LongerThan) return c.List;
        var list = t.EngineId is int e && Engine is { } engine ? engine.Silences(e, r.Below, r.LongerThan) : [];
        pauseCache[t.Id] = (r.Below, r.LongerThan, list);
        return list;
    }
    /// Las pausas que falten, en paralelo.
    void WarmPauses()
    {
        if (Engine is not { } engine || !Analyzed.TryGetValue(EditKind.Auto, out var ids) || ids.Count == 0) return;
        var old = Tracks.Where(t => ids.Contains(t.Id) && t.EngineId != null && !(pauseCache.TryGetValue(t.Id, out var c) && c.Below == t.Chain.Silence.Below && c.Longer == t.Chain.Silence.LongerThan)).ToList();
        if (old.Count < 2) return;
        var found = new List<Span>[old.Count];
        Parallel.For(0, old.Count, i => found[i] = engine.Silences(old[i].EngineId!.Value, old[i].Chain.Silence.Below, old[i].Chain.Silence.LongerThan));
        for (var i = 0; i < old.Count; i++) pauseCache[old[i].Id] = (old[i].Chain.Silence.Below, old[i].Chain.Silence.LongerThan, found[i]);
    }
    /// Hay una propuesta a la vista: se analizó y las perillas no son las que ya se aplicaron.
    public bool IsPending(Track t, EditKind k)
    {
        if (!Analyzed.TryGetValue(k, out var ids) || !ids.Contains(t.Id)) return false;
        return k == EditKind.Auto ? t.AppliedSilence != t.Chain.Silence : t.AppliedBreath != t.Chain.Breath && (t.EngineId is not int e || Found.ContainsKey(e));
    }
    public List<Proposal> Proposals(Track t, EditKind k)
    {
        if (!IsPending(t, k)) return [];
        var id = $"{t.Id} {k}";
        var found = t.EngineId is int e && Found.TryGetValue(e, out var f) ? f : null;
        var edits = string.Join(";", t.Edits.Select(x => x.ToString()));
        var skip = string.Join(";", Skipped.Order());
        if (proposalCache.TryGetValue(id, out var c) && c.Silence == t.Chain.Silence && c.Breath == t.Chain.Breath && c.Edits == edits && c.Skipped == skip && c.Found == (found?.Count ?? -1)) return c.List;
        var d = t.Peaks.Duration;
        var raw = k == EditKind.Auto ? EditPlan.Silences(Pauses(t), d, t.Chain.Silence) : EditPlan.Breaths(found ?? [], d, t.Chain.Breath);
        var list = EditPlan.Free(raw, t.Edits).Select(p =>
        {
            var key = $"{id} {(long)Math.Round(p.At * 1000)}";
            return new Proposal(k, p.Shape, key, Skipped.Contains(key));
        }).ToList();
        proposalCache[id] = new(t.Chain.Silence with { }, t.Chain.Breath with { }, edits, skip, found?.Count ?? -1, list);
        return list;
    }
    public void Skip(string key) { if (!Skipped.Remove(key)) Skipped.Add(key); AuditionChanged(); }
    /// Lo que suena: lo aplicado y, con «Oír propuesta», lo propuesto en lugar de lo que reemplazaría.
    public List<Edit> Heard(Track t)
    {
        var v = t.Edits.Where(e => e.On).ToList();
        if (Audition)
            foreach (var k in new[] { EditKind.Auto, EditKind.Breath })
                if (IsPending(t, k))
                {
                    v.RemoveAll(e => e.Kind == k && !e.Touched);
                    v.AddRange(Proposals(t, k).Where(p => !p.Skipped).Select(p => new Edit { Id = 0, Kind = k, Shape = p.Shape }));
                }
        return v;
    }
    public (int Channels, int New, int Replaced) Plan(EditKind k)
    {
        int c = 0, n = 0, r = 0;
        foreach (var t in Chosen.Where(t => IsPending(t, k)))
        {
            c++; n += Proposals(t, k).Count(p => !p.Skipped); r += t.Edits.Count(e => e.Kind == k && !e.Touched);
        }
        return (c, n, r);
    }
    public int PendingCount
    {
        get
        {
            var n = 0;
            foreach (var t in Tracks)
                foreach (var k in new[] { EditKind.Auto, EditKind.Breath })
                    if (IsPending(t, k))
                    {
                        var same = t.Edits.Where(e => e.Kind == k).Select(e => e.Shape).ToHashSet();
                        n += Proposals(t, k).Count(p => !p.Skipped && !same.Contains(p.Shape));
                    }
            return n;
        }
    }
    public string PendingNote { get { var n = PendingCount; return n == 1 ? "Hay 1 propuesta sin aplicar: no sale en estos audios." : $"Hay {n} propuestas sin aplicar: no salen en estos audios."; } }
    /// Crea las ediciones y reemplaza las del mismo tipo que nadie tocó.
    public void Apply(EditKind k)
    {
        var made = Chosen.Where(t => IsPending(t, k)).ToDictionary(t => t.Id, t => Proposals(t, k).Where(p => !p.Skipped).ToList());
        if (made.Count == 0) return;
        ChosenEdits = [];
        Change(list =>
        {
            foreach (var t in list)
            {
                if (!made.TryGetValue(t.Id, out var add)) continue;
                t.Edits.RemoveAll(e => e.Kind == k && !e.Touched);
                t.Edits.AddRange(add.Select(p => new Edit { Id = NewEdit(), Kind = k, Shape = p.Shape with { }, Origin = p.Shape with { } }));
                if (k == EditKind.Auto) t.AppliedSilence = t.Chain.Silence with { }; else t.AppliedBreath = t.Chain.Breath with { };
                if (add.Count > 0) t.Chain.On.Add(Tool.Silence);
            }
        });
    }
    public int NewEdit() => nextEdit++;

    public Track? EditTrack => (FocusTrack is int f ? Tracks.Find(t => t.Id == f) : null) ?? CurrentTrack;
    public List<Edit> Listed(Track t) => t.Edits.Where(e => EditFilter == null || e.Kind == EditFilter).OrderBy(e => e.Shape.Start).ThenBy(e => e.Id).ToList();
    public List<Edit> Picked => ChosenEdits.Count == 0 ? [] : (EditTrack?.Edits.Where(e => ChosenEdits.Contains(e.Id)).OrderBy(e => e.Shape.Start).ToList() ?? []);
    /// Ctrl suma o quita; Shift toma el tramo desde la anterior.
    public void Choose(int id, int track, bool command = false, bool shift = false)
    {
        if (FocusTrack != track) { if (EditTrack?.Id != track) ChosenEdits = []; FocusTrack = track; }
        if (command) { if (!ChosenEdits.Remove(id)) { ChosenEdits.Add(id); Anchor = id; } }
        else if (shift && Anchor is int a && EditTrack is { } t)
        {
            var order = Listed(t).Select(e => e.Id).ToList();
            int i = order.IndexOf(a), j = order.IndexOf(id);
            if (i >= 0 && j >= 0) ChosenEdits.UnionWith(order.GetRange(Math.Min(i, j), Math.Abs(i - j) + 1)); else ChosenEdits = [id];
        }
        else { ChosenEdits = [id]; Anchor = id; }
        Notify();
    }
    public void ShowEdit(Edit e)
    {
        Seek(e.Shape.Start);
        if (e.Shape.Start < Offset || e.Shape.End > Offset + SpanSeconds) SetOffset(e.Shape.Start - SpanSeconds * 0.3);
    }
    public void Step(int d)
    {
        if (EditTrack is not { } t) return;
        var all = Listed(t);
        if (all.Count == 0) return;
        var at = all.FindIndex(e => ChosenEdits.Contains(e.Id));
        var e = all[at >= 0 ? Math.Clamp(at + d, 0, all.Count - 1) : d > 0 ? 0 : all.Count - 1];
        Choose(e.Id, t.Id); ShowEdit(e);
    }
    /// Suena desde 1 s antes hasta 1 s después.
    public void AuditEdit(Edit e)
    {
        Seek(e.Shape.Start - 1);
        if (!Playing) TogglePlay();
        if (Playing) stopAt = Math.Min(Duration, e.Shape.End + 1);
    }
    void EditEach(HashSet<int> ids, Action<Edit, double> f, string? key = null)
    {
        if (ids.Count == 0) return;
        Change(list => { foreach (var t in list) foreach (var e in t.Edits) if (ids.Contains(e.Id)) f(e, t.Peaks.Duration); }, key);
    }
    /// Cambio a mano: queda marcada como tocada.
    public void Reshape(HashSet<int> ids, Action<Shape> f, string? key = null) => EditEach(ids, (e, d) =>
    {
        var s = e.Shape with { }; f(s);
        s.Start = Math.Clamp(s.Start, 0, Math.Max(0, d - TimeMap.MinSpan));
        s.End = Math.Clamp(s.End, s.Start + TimeMap.MinSpan, Math.Max(s.Start + TimeMap.MinSpan, d));
        s.FadeIn = Math.Clamp(s.FadeIn, 0, 5000); s.FadeOut = Math.Clamp(s.FadeOut, 0, 5000); s.Depth = Math.Clamp(s.Depth, -80, 0);
        if (s != e.Shape) { e.Shape = s; e.Touched = true; }
    }, key);
    public void ToggleEdits(HashSet<int> ids)
    {
        var on = Tracks.Any(t => t.Edits.Any(e => ids.Contains(e.Id) && !e.On));
        EditEach(new(ids), (e, _) => { if (e.On != on) { e.On = on; e.Touched = true; } });
    }
    public void RestoreEdits(HashSet<int> ids) => EditEach(new(ids), (e, _) => { if (e.Origin is { } o) { e.Shape = o with { }; e.On = true; e.Touched = false; } });
    public void MakeManual(HashSet<int> ids) => EditEach(new(ids), (e, _) => { e.Kind = EditKind.Manual; e.Touched = true; });
    public void DeleteEdits(HashSet<int> ids)
    {
        if (ids.Count == 0) return;
        var gone = new HashSet<int>(ids);
        Change(list => { foreach (var t in list) t.Edits.RemoveAll(e => gone.Contains(e.Id)); });
        ChosenEdits.ExceptWith(gone);
    }
    public HashSet<int> EditTargets => EditTrack is not { } t ? [] : Selected.Contains(t.Id) ? new(Selected) : [t.Id];
    public void DeleteKind(EditKind k)
    {
        var ids = EditTargets;
        DeleteEdits(Tracks.Where(t => ids.Contains(t.Id)).SelectMany(t => t.Edits.Where(e => e.Kind == k).Select(e => e.Id)).ToHashSet());
    }
    public void CopyToKind(Edit from)
    {
        var ids = EditTargets; var s = from.Shape;
        Reshape(Tracks.Where(t => ids.Contains(t.Id)).SelectMany(t => t.Edits.Where(e => e.Kind == from.Kind).Select(e => e.Id)).ToHashSet(),
            x => { x.FadeIn = s.FadeIn; x.FadeOut = s.FadeOut; x.Depth = s.Depth; });
    }
    /// Silencia la selección a mano. Las manuales que se pisan o tocan se juntan.
    public void SilenceRange(HashSet<int> ids)
    {
        if (Range is not { } r) return;
        var targets = new HashSet<int>(ids);
        Change(list =>
        {
            foreach (var t in list.Where(t => targets.Contains(t.Id)))
            {
                var span = r.Span; int? keep = null;
                int j;
                while ((j = t.Edits.FindIndex(e => e.Kind == EditKind.Manual && e.On && e.Shape.Depth <= -80 && e.Shape.Start <= span.Hi && e.Shape.End >= span.Lo)) >= 0)
                {
                    var old = t.Edits[j]; t.Edits.RemoveAt(j);
                    span = new(Math.Min(span.Lo, old.Shape.Start), Math.Max(span.Hi, old.Shape.End)); keep ??= old.Id;
                }
                var c = t.Chain.Silence;
                var s = new Shape(span.Lo, span.Hi, c.FadeOut, c.FadeIn, -80);
                t.Edits.Add(new Edit { Id = keep ?? NewEdit(), Kind = EditKind.Manual, Shape = s, Origin = s with { } });
                t.Chain.On.Add(Tool.Silence);
            }
        });
        Range = null;
    }

    // MARK: Navegación
    public const double RailMiniWidth = 66;
    public double Rail => RailMini ? RailMiniWidth : RailWidth;
    public void Zoom(double by, double? at = null)
    {
        if (Count == 0) return;
        var c = at ?? (Visible.Contains(Time) ? Time : Offset + SpanSeconds / 2);
        var (z, o) = TimeMap.Zoom(ZoomLevel, Offset, Duration, by, c);
        ZoomLevel = z; Offset = o;
    }
    public void ShowAll() { ZoomLevel = 1; Offset = 0; }
    public void Go(Span r, double? pad = null)
    {
        if (Count == 0) return;
        var want = r;
        if (pad == null) { var half = Math.Max(0.4, r.Length * 6) / 2; want = new(r.Mid - half, r.Mid + half); }
        var (z, o) = TimeMap.Fit(want, Duration);
        ZoomLevel = z; Offset = o;
    }
    /// E: acerca a la selección y, de nuevo, vuelve.
    public void ZoomToggle()
    {
        if (zoomBack is { } z && (Range == null || Range.Span == z.Span)) { ZoomLevel = z.Zoom; SetOffset(z.Offset); zoomBack = null; }
        else if (Range?.Span is Span r) { zoomBack = (ZoomLevel, Offset, r); Go(r, 0); }
    }
    public void GoToAttack(bool next)
    {
        if (CurrentTrack is not { } t) return;
        var all = Events.Onsets(t.Peaks.Up, t.Peaks.Down, t.Peaks.Rate);
        var to = next ? all.Where(x => x > Time + 0.005).Select(x => (double?)x).FirstOrDefault() : all.Where(x => x < Time - 0.005).Select(x => (double?)x).LastOrDefault();
        if (to is double v) { Seek(v); Reveal(v); }
    }
    public void Reveal(double t) { if (t < Offset + SpanSeconds * 0.05 || t > Offset + SpanSeconds * 0.95) SetOffset(t - SpanSeconds * 0.3); }
    public WaveStyle Style(Track t)
    {
        var c = t.Chain; bool on = c.On.Contains(Tool.Silence), here = Selected.Contains(t.Id), open = SilenceOpen;
        var s = new WaveStyle
        {
            Marks = t.Edits.Select(e => new WaveMark(e.Id, "", e.Shape, !e.On || !on ? MarkState.Off : open && ChosenEdits.Contains(e.Id) ? MarkState.Chosen : MarkState.Applied)).ToList()
        };
        if (open && here)
        {
            var same = t.Edits.Where(e => e.Kind == TabKind).Select(e => e.Shape).ToHashSet();
            s.Marks.AddRange(Proposals(t, TabKind).Where(p => !same.Contains(p.Shape)).Select(p => new WaveMark(0, p.Key, p.Shape, p.Skipped ? MarkState.Discarded : MarkState.Proposal)));
            if (TabKind == EditKind.Auto) s.Threshold = c.Silence.Below;
        }
        s.Editable = open; s.Dim = !open;
        s.Reduction = ShowTools && Workspace == Workspace.Classic && OpenTool == Tool.Dynamics && c.On.Contains(Tool.Dynamics) && c.CompressorActive;
        if (Classic) { s.Reduction = false; if (!open) s.Marks = []; }
        return s;
    }
    public bool IsAligned(Track t) => t.EngineId is int e && Renderer.Aligned.Contains(e);
    /// Arrastrar el umbral también muestra la propuesta.
    public void SetThreshold(double db)
    {
        var fresh = Chosen.Select(t => t.Id).Except(Analyzed.GetValueOrDefault(EditKind.Auto) ?? []).ToHashSet();
        if (fresh.Count > 0) Propose(EditKind.Auto, fresh);
        Tune(c => c.Silence.Below = db, "umbral");
    }
}
