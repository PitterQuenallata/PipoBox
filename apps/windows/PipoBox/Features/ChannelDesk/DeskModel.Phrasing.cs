// Alinear por frases, guías por grupo, revisar y rellenar.
namespace PipoBox;

public enum Monitor { Mix, Channel, Sides, Centre }
public sealed record Candidate(int Id, int Track, Span Span, double Score, bool Same);
public sealed record PhrasePick(int Track, int Phrase, int? Point = null);
public enum Verdict { Good, Original, Proposal, Move, Mute }

/// Lo que Alinear muestra y no va a la sesión.
public sealed class AlignState
{
    public Monitor Monitor = Monitor.Mix;
    public PhrasePick? Pick, Review;
    public (int Done, int Total)? Job;
    public string? Summary;
    public HashSet<int> Reviewing = [];
    public bool AllItems, Suggesting, Searching;
    public Dictionary<int, int>? Suggestion;
    public (double, int, double) ReviewKey;
    public readonly Dictionary<string, (bool[] On, float[] Top, float Ref)> Activity = [];
    public List<Candidate>? Candidates;
    public int? Listening;
    public Span? Loop;
    public List<Work> Works = [];
    public int NextId = 1;
    public readonly Dictionary<string, List<double>> Lines = [];
}

public sealed partial class DeskModel
{
    public readonly AlignState align = new();
    public readonly Arranger Arranger = new();
    public bool AlignOpen => ShowTools && Workspace == Workspace.Voices && OpenTool == Tool.Align;
    public Track? AlignTrack => AlignOpen && Layout == DeskLayout.One ? CurrentTrack : null;

    static Warp WarpOf(Track t) => new(t.Chain.On.Contains(Tool.Align) ? t.Phrasing : null, t.Peaks.Duration);
    public void Arrange()
    {
        foreach (var t in Tracks)
        {
            if (t.EngineId is not int e) continue;
            var p = t.Chain.On.Contains(Tool.Align) ? t.Phrasing?.Copy() : null;
            // La prueba de un relleno suena sin entrar en Deshacer.
            if (align.Listening is int c && align.Review is { } r && r.Track == t.Id && p?.Phrases.Find(x => x.Id == r.Phrase) is { } q
                && align.Candidates?.Find(x => x.Id == c) is { } cand) FillWith(q, cand);
            Arranger.Want(e, p == null ? [] : Clip.List(p, id => Tracks.Find(x => x.Id == id)?.EngineId));
        }
    }
    void MarkAligned(int e)
    {
        if (Aligner.Applied.GetValueOrDefault(e)?.Guide != null || Arranger.Applied.GetValueOrDefault(e)?.Count > 0) Renderer.Aligned.Add(e); else Renderer.Aligned.Remove(e);
    }
    void Arranged(int e) { MarkAligned(e); Renderer.Refresh(e); Notify(); }
    /// Las ediciones de Silencio quedan pegadas a su sonido cuando una frase se mueve.
    void Stick(List<Track> old, List<Track> fresh, bool edits = true)
    {
        var before = new Dictionary<int, Track>();
        foreach (var t in old) before.TryAdd(t.Id, t);
        foreach (var n in fresh)
        {
            if (!before.TryGetValue(n.Id, out var o)) continue;
            var samePhrasing = o.Phrasing == null ? n.Phrasing == null : o.Phrasing.SameAs(n.Phrasing);
            if (samePhrasing && o.Chain.On.Contains(Tool.Align) == n.Chain.On.Contains(Tool.Align)) continue;
            Warp a = WarpOf(o), b = WarpOf(n);
            if (a.Same(b)) continue;
            double At(double t) => b.Out(a.Source(t));
            void Move(Shape s)
            {
                double x = At(s.Start), y = At(s.End), was = s.End - s.Start;
                s.Start = Math.Max(0, x); s.End = Math.Max(s.Start + 0.002, y);
                if (Math.Abs(s.End - s.Start - was) > 0.15) message = $"Un tramo de Silencio de {n.Name} quedó entre dos frases y cambió de largo. Conviene revisarlo.";
            }
            if (edits) foreach (var e in n.Edits) { Move(e.Shape); if (e.Origin != null) Move(e.Origin); }
            ForgetPauses(n, At);
        }
    }
    /// Cambiar de herramienta o de canal deja la escucha como estaba.
    public void Relisten()
    {
        if (!AlignOpen) { align.Monitor = Monitor.Mix; align.Loop = null; }
        if (Engine is not { } engine) return;
        var cur = CurrentTrack;
        int? t = cur?.EngineId, g = cur == null ? null : TargetOf(cur)?.EngineId;
        switch (align.Monitor)
        {
            case Monitor.Mix: engine.SetPair(-1, -1, false); break;
            case Monitor.Channel: engine.SetPair(t ?? -1, -1, false); break;
            default:
                if (t is int a && g is int b && a != b) engine.SetPair(b, a, align.Monitor == Monitor.Centre); else engine.SetPair(t ?? -1, -1, false);
                break;
        }
    }
    public void ListenTo(Monitor m) { align.Monitor = m; Relisten(); Notify(); }

    public List<Track> Alignable { get { var guides = GuideSet; return Chosen.Where(t => t.EngineId != null && TargetOf(t, guides)?.EngineId != null).ToList(); } }
    public void CancelAnalysis() { foreach (var w in align.Works) w.Cancel(); }
    void ResetAlign()
    {
        CancelAnalysis();
        align.Review = null; align.Pick = null; align.Candidates = null; align.Listening = null; align.Summary = null; align.Loop = null; align.Lines.Clear(); align.Activity.Clear(); align.Suggestion = null;
    }
    /// «Analizar y acomodar»: en segundo plano y entero en un paso de Deshacer.
    public Task? AnalyzeAlign(TimeSelection? range = null)
    {
        var list = range == null ? Alignable : Alignable.Where(t => t.Id == range.Track).ToList();
        if (Engine is not AudioEngine engine || list.Count == 0 || align.Job != null || Locked) return null;
        var guides = GuideSet;
        if (AlignGuides && range == null)
            foreach (var g in list.Select(t => TargetOf(t, guides)).Where(g => g != null).ToList())
                if (TargetOf(g!, guides) != null && !list.Any(x => x.Id == g!.Id)) list.Add(g!);
        var ids = list.Select(t => t.Id).ToList();
        var phases = new[] { ids.Where(guides.Contains).ToList(), ids.Where(i => !guides.Contains(i)).ToList() }.Where(x => x.Count > 0).ToList();
        align.Job = (0, list.Count); align.Summary = null; EndReview(); NewStep();
        var changed = false;
        if (list.Any(t => t.OldAlign)) { Change(l => { foreach (var t in l.Where(t => ids.Contains(t.Id))) t.OldAlign = false; }, Aligning); changed = true; }
        var c = Chain.Voices with { };
        var works = ids.ToDictionary(i => i, _ => new Work());
        align.Works = works.Values.ToList();
        align.NextId = Math.Max(align.NextId, Tracks.SelectMany(t => t.Phrasing?.Phrases ?? []).Select(p => p.Id).DefaultIfEmpty(0).Max() + 1);
        Notify();
        return Run();
        bool Cancelled() => works.Values.Any(w => w.Cancelled);
        async Task Run()
        {
            try
            {
                var failed = new List<string>(); var done = new HashSet<int>();
                await PrepareActivity();
                foreach (var phase in phases)
                {
                    await Settled(Cancelled);
                    if (Cancelled()) break;
                    var keys = new Dictionary<int, string>();
                    var results = new Dictionary<int, List<Phrase>>();
                    var gate = new SemaphoreSlim(Aligner.Limit);
                    var tasks = new List<Task>();
                    foreach (var id in phase)
                    {
                        var t = Tracks.Find(x => x.Id == id);
                        if (t?.EngineId is not int e || TargetOf(t) is not { EngineId: int g } lead) continue;
                        keys[id] = GuideKey(lead);
                        Span? span = null;
                        if (range != null) { var w = WarpOf(t); var a = w.Source(range.Span.Lo); span = new(a, Math.Max(a + 0.01, w.Source(range.Span.Hi))); }
                        tasks.Add(One(id, e, g, span));
                    }
                    async Task One(int id, int e, int g, Span? span)
                    {
                        await gate.WaitAsync();
                        try
                        {
                            if (Cancelled()) return;
                            results[id] = await Task.Run(() => engine.Phrases(e, g, c.Align, c.AlignStretch, c.AlignSearch, c.AlignStrict, span, works[id]));
                        }
                        catch (EngineError x) { failed.Add(x.Message); }
                        finally { gate.Release(); align.Job = (align.Job!.Value.Done + 1, ids.Count); Notify(); }
                    }
                    await Task.WhenAll(tasks);
                    if (Cancelled()) break;
                    if (results.Count > 0) { ApplyPhrases(results, keys, range); changed = true; done.UnionWith(results.Keys); }
                }
                // Cancelar a mitad no deja nada a medias.
                if (Cancelled()) { if (changed && done.Count > 0) Undo(); return; }
                align.Summary = AlignSummary(Tracks.Where(t => done.Contains(t.Id)));
                if (failed.Count > 0) Message = $"No se pudieron analizar {failed.Count} canales: {failed[0]}";
            }
            finally { align.Job = null; align.Works = []; Notify(); }
        }
    }
    void ApplyPhrases(Dictionary<int, List<Phrase>> results, Dictionary<int, string> keys, TimeSelection? range)
    {
        int? made = null;
        var guides = GuideSet;
        Change(list =>
        {
            foreach (var t in list)
            {
                if (!results.TryGetValue(t.Id, out var found) || TargetOf(t, guides) is not { } lead || !keys.TryGetValue(t.Id, out var key)) continue;
                foreach (var p in found) p.Id = align.NextId++;
                var d = t.Peaks.Duration;
                Span? span = null;
                if (range != null)
                {
                    var w = WarpOf(t); var a = w.Source(range.Span.Lo);
                    var s = new Span(a, Math.Max(a + 0.01, w.Source(range.Span.Hi))); span = s;
                    if (!found.Any(p => p.State == PhraseState.Moved && p.Own))
                        found = [new Phrase { Id = align.NextId++, Src = s, At = new() { Start = s.Lo, End = s.Hi }, State = PhraseState.Manual, Touched = true }];
                }
                Weigh(found, t, lead);
                var old = t.Phrasing?.Phrases ?? [];
                if (span is Span sp) { old.RemoveAll(p => p.Own && !p.Pinned && p.Src.OverlapsMore(sp)); made = found.FirstOrDefault()?.Id; }
                t.Phrasing = new Phrasing { Phrases = PhrasePlan.Merge(old, found, span, d), Guide = key };
                t.Chain.On.Add(Tool.Align);
            }
        }, Aligning);
        if (range != null && made is int id) { align.Pick = new(range.Track, id); Range = null; }
    }
    public (int Moved, int Check, int Missing, int Extra, int Minor) AlignCounts(IEnumerable<Track> list)
    {
        int moved = 0, check = 0, missing = 0, extra = 0, minor = 0;
        foreach (var p in list.SelectMany(t => t.Phrasing?.Phrases ?? []))
        {
            if (p.Pending && p.Minor == true) minor++;
            if (p.Pending) { if (p.State == PhraseState.Missing) missing++; else check++; }
            else if (p.State == PhraseState.Extra) extra++;
            else if (p.State != PhraseState.Missing || p.Fill != null) moved++;
        }
        return (moved, check, missing, extra, minor);
    }
    public string AlignSummary(IEnumerable<Track> list)
    {
        var n = AlignCounts(list);
        var parts = new List<string> { n.Moved == 1 ? "1 acomodada" : $"{n.Moved} acomodadas", $"{n.Check} para revisar", n.Missing == 1 ? "falta 1" : $"faltan {n.Missing}" };
        if (n.Extra > 0) parts.Add(n.Extra == 1 ? "1 de más" : $"{n.Extra} de más");
        return string.Join(", ", parts);
    }

    public Phrase? PhraseOf(PhrasePick? s) => s == null ? null : Tracks.Find(t => t.Id == s.Track)?.Phrasing?.Phrases.Find(p => p.Id == s.Phrase);
    public Phrase? PickedPhrase => align.Pick?.Track == CurrentTrack?.Id ? PhraseOf(align.Pick) : null;
    public void EditPhrases(int track, Action<Phrasing, double> f, string? key = null) => Change(list =>
    {
        var t = list.Find(x => x.Id == track);
        if (t?.Phrasing == null) return;
        f(t.Phrasing, t.Peaks.Duration);
        t.Chain.On.Add(Tool.Align);
    }, key);
    void EditPhrase(PhrasePick s, Action<Phrase> f, string? key = null) => EditPhrases(s.Track, (p, _) => { if (p.Phrases.Find(x => x.Id == s.Phrase) is { } q) f(q); }, key);
    public void MovePhrase(PhrasePick s, double by, bool push, string? key = null) => EditPhrases(s.Track, (p, d) => PhrasePlan.Move(p, s.Phrase, by, push, d), key);
    public void Nudge(double ms)
    {
        if (align.Pick is not { } s || PickedPhrase is not { } q) return;
        if (s.Point is int k && k < q.At.Points.Count) EditPhrases(s.Track, (p, _) => PhrasePlan.MovePoint(p, s.Phrase, k, q.At.Points[k].Dst + ms / 1000), $"punto{s.Phrase}");
        else MovePhrase(s, ms / 1000, false, $"toque{s.Phrase}");
    }
    public bool RemovePickedPoint()
    {
        if (align.Pick is not { Point: int k } s || PickedPhrase is not { } q || k >= q.At.Points.Count) return false;
        EditPhrases(s.Track, (p, _) => PhrasePlan.RemovePoint(p, s.Phrase, k));
        align.Pick = s with { Point = null };
        return true;
    }
    public void SplitAtCursor()
    {
        if (CurrentTrack is not { Phrasing: { } p } t) return;
        var at = Time;
        if (p.Own.Find(q => at > q.At.Start && at < q.At.End) is not { } q) return;
        align.NextId = Math.Max(align.NextId, p.Phrases.Select(x => x.Id).DefaultIfEmpty(0).Max() + 1);
        var id = align.NextId++;
        EditPhrases(t.Id, (x, d) => PhrasePlan.Split(x, q.Id, at, id, d));
        align.Pick = new(t.Id, q.Id);
    }
    public void JoinNext(PhrasePick s) => EditPhrases(s.Track, (p, _) => PhrasePlan.Join(p, s.Phrase));
    public void KeepOriginal(PhrasePick s) => EditPhrase(s, q => { if (q.Own) { q.At = q.Identity; q.Muted = false; q.Touched = true; } else { q.Fill = null; q.Approved = true; } });
    public void RestoreProposed(PhrasePick s) => EditPhrases(s.Track, (p, d) => PhrasePlan.Restore(p, s.Phrase, d));
    public void ToggleMute(PhrasePick s) => EditPhrase(s, q => { q.Muted = !q.Muted; q.Approved = true; });
    public void TogglePin(PhrasePick s) => EditPhrase(s, q => { q.Pinned = !q.Pinned; if (q.Pinned) q.At = q.Identity; });
    public Task? Retry(PhrasePick s)
    {
        if (PhraseOf(s) is not { } q || Tracks.Find(t => t.Id == s.Track) is not { } t) return null;
        var w = WarpOf(t); var span = q.Own ? q.At.Span : new Span(w.Out(q.At.Start), w.Out(q.At.End));
        EditPhrase(s, x => { x.Touched = false; x.Approved = false; x.Pinned = false; });
        return AnalyzeAlign(new TimeSelection(s.Track, span));
    }
    public void EditFill(PhrasePick s, Action<Fill> f, string key) => EditPhrase(s, q => { if (q.Fill != null) f(q.Fill); }, key);

    static void FillWith(Phrase q, Candidate c)
    {
        var b = q.Proposed?.Span ?? q.At.Span;
        q.Src = c.Span; q.At = new() { Start = b.Lo, End = b.Hi };
        // Otra voz copiada igual suena doblada: un poco corrida y más baja.
        q.Fill = new() { Track = c.Track, Gain = c.Same ? 0 : -3, Shift = c.Same ? 0 : 18 };
    }
    /// Candidatos para una falta: la misma cantante en otra parte y después otras voces.
    public async Task FindFill(PhrasePick s)
    {
        if (Engine is not { } engine || PhraseOf(s) is not { State: PhraseState.Missing } q || Tracks.Find(t => t.Id == s.Track) is not { EngineId: int e } t || TargetOf(t) is not { EngineId: int g } lead) return;
        var span = q.Proposed?.Span ?? q.At.Span;
        var others = Tracks.Where(x => x.Group == t.Group && x.Id != t.Id && x.EngineId != null).ToList();
        if (others.Count == 0) others = Tracks.Where(x => x.Id != t.Id && x.Id != lead.Id && x.EngineId != null).ToList();
        var voices = others.Take(12).Select(x => (x.Id, Engine: x.EngineId!.Value)).ToList();
        var asked = new PhrasePick(s.Track, s.Phrase);
        align.Candidates = null; align.Listening = null; align.Searching = true; align.Review = asked; Notify();
        await Settled();
        var found = await Task.Run(() =>
        {
            var own = engine.Match(e, g, span, 0).Where(c => !c.Span.Overlaps(span) && c.Score >= 0.35).Take(2).Select(c => (Track: s.Track, c.Span, c.Score, Same: true)).ToList();
            var other = new List<(int Track, Span Span, double Score, bool Same)>();
            foreach (var (id, v) in voices) { var m = engine.Match(v, g, span, 0.4); if (m.Count > 0 && m[0].Score >= 0.35) other.Add((id, m[0].Span, m[0].Score, false)); }
            own.AddRange(other.OrderByDescending(x => x.Score).Take(3));
            return own;
        });
        if (align.Review != asked) return;
        align.Candidates = found.Select((f, i) => new Candidate(i, f.Track, f.Span, f.Score, f.Same)).ToList();
        align.Searching = false; Notify();
    }
    public void TryFill(Candidate c)
    {
        align.Listening = c.Id; Arrange();
        if (PhraseOf(align.Review) is { } q) LoopAround(q.Proposed?.Span ?? q.At.Span);
        Notify();
    }
    public void ChooseFill(Candidate c)
    {
        if (align.Review is not { } s) return;
        align.Listening = null;
        EditPhrase(s, q => { FillWith(q, c); q.Approved = true; });
        align.Candidates = null; align.Pick = s; Arrange(); Notify();
    }
    public void CloseFill() { align.Candidates = null; align.Searching = false; if (align.Listening != null) { align.Listening = null; Arrange(); } Notify(); }

    List<List<Phrase>> Runs(Track t)
    {
        var o = new List<List<Phrase>>(); var open = false;
        foreach (var q in t.Phrasing?.Sorted ?? [])
        {
            if (align.AllItems ? !q.Pending : !q.Asks) { if (!q.Pending) open = false; continue; }
            if (open && q.State != PhraseState.Missing && o.Count > 0 && q.At.Start - o[^1][^1].At.End < 4) o[^1].Add(q); else o.Add([q]);
            open = q.State != PhraseState.Missing;
        }
        return o;
    }
    public List<Phrase> Run(PhrasePick s)
    {
        var t = Tracks.Find(x => x.Id == s.Track);
        if (t == null) return [];
        return Runs(t).Find(r => r.Any(p => p.Id == s.Phrase)) ?? (PhraseOf(s) is { } q ? [q] : []);
    }
    static (double, int, double) Order(List<Phrase> r, int track) => (-r.Sum(p => p.Weight ?? p.At.End - p.At.Start), track, r.Count > 0 ? r[0].At.Start : 0);
    public List<PhrasePick> PendingList(HashSet<int> ids) => Tracks.Select((t, i) => (t, i)).Where(x => ids.Contains(x.t.Id))
        .SelectMany(x => Runs(x.t).Select(r => (Key: Order(r, x.i), Pick: new PhrasePick(x.t.Id, r[0].Id)))).OrderBy(x => x.Key).Select(x => x.Pick).ToList();
    public int ReviewCount => PendingList(align.Reviewing.Count == 0 ? Selected : align.Reviewing).Count;
    public void StartReview()
    {
        align.Reviewing = new(Selected);
        var first = PendingList(align.Reviewing).FirstOrDefault();
        if (first == null) { align.Reviewing = []; return; }
        Visit(first);
    }
    public void ReviewStep(int d)
    {
        if (align.Review == null) { StartReview(); return; }
        var all = PendingList(align.Reviewing);
        if (all.Count == 0 || align.Review is not { } now) { EndReview(); return; }
        (double, int, double) Key(PhrasePick s) => Order(Run(s), Tracks.FindIndex(t => t.Id == s.Track));
        var here = Comparer<(double, int, double)>.Default;
        var at = align.ReviewKey;
        var next = d > 0 ? all.FirstOrDefault(x => here.Compare(Key(x), at) > 0 && x != now) ?? all.FirstOrDefault()
            : all.LastOrDefault(x => here.Compare(Key(x), at) < 0 && x != now) ?? all.LastOrDefault();
        if (next != null) Visit(next);
    }
    void LoopAround(Span r)
    {
        var loop = new Span(Math.Max(0, r.Lo - 0.8), Math.Min(Duration, r.Hi + 0.6));
        align.Loop = loop; Seek(loop.Lo);
        if (!Playing) { TogglePlay(); align.Loop = loop; if (Playing) Seek(loop.Lo); }
    }
    public void Visit(PhrasePick s)
    {
        if (PhraseOf(s) is not { } q) return;
        CloseFill();
        var together = Run(s);
        align.ReviewKey = Order(together, Tracks.FindIndex(t => t.Id == s.Track));
        Selected = [s.Track]; Layout = DeskLayout.One; Workspace = Workspace.Voices; OpenTool = Tool.Align; ShowTools = true;
        align.Review = s; align.Pick = s;
        if (align.Monitor == Monitor.Mix) ListenTo(Monitor.Sides); else Relisten();
        var span = q.State == PhraseState.Missing ? q.At.Span : q.At.Span.Union(q.Proposed?.Span ?? q.At.Span);
        foreach (var p in together) span = span.Union(p.At.Span);
        Go(new(Math.Max(0, span.Lo - 1.2), Math.Min(Duration, span.Hi + 1.2)), 0);
        LoopAround(span);
        Notify();
    }
    public void EndReview()
    {
        if (align.Review == null && align.Reviewing.Count == 0) return;
        CloseFill();
        align.Review = null; align.Loop = null;
        if (Playing) TogglePlay();
        if (align.Reviewing.Count > 1) { Selected = align.Reviewing; Layout = DeskLayout.All; }
        align.Reviewing = []; ListenTo(Monitor.Mix);
    }
    public void Decide(Verdict v)
    {
        if (align.Review is not { } s) return;
        NewStep();
        var ids = Run(s).Select(p => p.Id).ToHashSet(); var key = $"decidir{s.Track} {s.Phrase}";
        EditPhrases(s.Track, (p, duration) =>
        {
            if (v == Verdict.Proposal) { foreach (var id in ids) PhrasePlan.Restore(p, id, duration); return; }
            foreach (var q in p.Phrases.Where(x => ids.Contains(x.Id)))
                switch (v)
                {
                    case Verdict.Good: q.Approved = true; break;
                    case Verdict.Original:
                        if (q.Own) { q.At = q.Identity; q.Muted = false; q.Touched = true; } else { q.Fill = null; q.Approved = true; }
                        break;
                    case Verdict.Mute: q.Muted = true; q.Approved = true; break;
                    case Verdict.Move: q.Approved = true; q.Touched = true; break;
                }
        }, key);
        if (v == Verdict.Move) { align.Pick = s; Notify(); return; }
        if (PendingList(align.Reviewing).Count == 0) { align.Summary = "Listo: no queda nada por revisar."; EndReview(); } else ReviewStep(1);
    }

    // MARK: Guías
    Track? GeneralGuide => Tracks.Find(t => t.Id == Guide);
    public Track? GroupGuide(int g) => Group(g)?.Guide is int id ? Tracks.Find(t => t.Id == id) : null;
    public HashSet<int> GuideSet
    {
        get
        {
            var own = new Dictionary<int, int>();
            foreach (var g in Groups) if (GroupGuide(g.Id) is { } t) own[g.Id] = t.Id;
            var set = own.Values.ToHashSet();
            if (HasGuide && (AlignGuides || Tracks.Any(t => t.Id != Guide && !own.ContainsKey(t.Group)))) set.Add(Guide);
            return set;
        }
    }
    /// Contra quién se acomoda cada canal.
    public Track? TargetOf(Track t, HashSet<int>? guides = null)
    {
        if ((guides ?? GuideSet).Contains(t.Id)) return AlignGuides && t.Id != Guide ? GeneralGuide : null;
        var lead = GroupGuide(t.Group) ?? GeneralGuide;
        return lead?.Id == t.Id ? null : lead;
    }
    public Track? ShownGuide(Track t) => TargetOf(t) ?? (GuideSet.Contains(t.Id) ? t : null);
    static string GuideKey(Track? t) => t?.Path ?? "";
    public bool GuideChanged
    {
        get
        {
            var guides = GuideSet;
            return Chosen.Any(t => t.Phrasing is { } p && (TargetOf(t, guides) is { } g ? p.Guide != GuideKey(g) : !guides.Contains(t.Id)));
        }
    }
    /// Dónde canta un canal, en casilleros de 50 ms, y su nivel habitual.
    static (bool[] On, float[] Top, float Ref) Activity(Peaks p)
    {
        int step = Math.Max(1, (int)(p.Rate * 0.05)), n = p.Up.Length / step;
        var top = new float[n];
        for (var k = 0; k < n; k++) for (var i = k * step; i < (k + 1) * step; i++) top[k] = Math.Max(top[k], Math.Max(p.Up[i], p.Down[i]));
        var loud = top.Where(v => v > 0.003f).Order().ToList();
        var reference = loud.Count == 0 ? 1 : loud[loud.Count * 9 / 10];
        return (top.Select(v => v > Math.Max(0.003f, reference * 0.06f)).ToArray(), top, reference);
    }
    static string ActivityKey(Track t) => $"{t.EngineId ?? -1} {t.Id}";
    async Task PrepareActivity()
    {
        var wanted = Tracks.Where(t => !align.Activity.ContainsKey(ActivityKey(t))).Select(t => (Key: ActivityKey(t), t.Peaks)).ToList();
        if (wanted.Count == 0) return;
        var found = await Task.Run(() => wanted.Select(w => (w.Key, A: Activity(w.Peaks))).ToList());
        foreach (var f in found) align.Activity[f.Key] = f.A;
    }
    (bool[] On, float[] Top, float Ref) ActivityOf(Track t)
    {
        if (align.Activity.TryGetValue(ActivityKey(t), out var a)) return a;
        return align.Activity[ActivityKey(t)] = Activity(t.Peaks);
    }
    static (int A, int B) Cells(Span r, int n) { var a = Math.Max(0, Math.Min(n, (int)(r.Lo / 0.05))); return (a, Math.Max(a, Math.Min(n, (int)Math.Ceiling(r.Hi / 0.05)))); }
    /// Anota en cada frase cuánto importa y si no hace falta preguntar.
    void Weigh(List<Phrase> phrases, Track t, Track g)
    {
        var own = ActivityOf(t); var lead = ActivityOf(g);
        var others = Tracks.Where(x => x.Group == t.Group && t.Group != ChannelGroup.None && x.Id != t.Id && x.Id != g.Id).Select(ActivityOf).ToList();
        foreach (var q in phrases)
        {
            var missing = q.State == PhraseState.Missing;
            var span = missing ? q.At.Span : q.Src; var a = missing ? lead : own;
            var (from, to) = Cells(span, a.Top.Length);
            float peak = 0; for (var i = from; i < to; i++) peak = Math.Max(peak, a.Top[i]);
            double db = 20 * Math.Log10(Math.Max(peak, 1e-5f) / a.Ref), length = span.Length;
            q.Weight = length * Math.Clamp((db + 36) / 36, 0.05, 1);
            var minor = length < (missing ? 0.6 : 0.5) || db < -26;
            if (missing && !minor && others.Count > 0)
            {
                var singing = others.Count(o => { var (x, y) = Cells(span, o.On.Length); var on = 0; for (var i = x; i < y; i++) if (o.On[i]) on++; return y > x && on >= 0.35 * (y - x); });
                minor = singing * 2 < others.Count;
            }
            q.Minor = minor ? true : null;
        }
    }
    /// De cada grupo, la voz que más coincide con la mayoría.
    static int? Representative(List<(int Id, Peaks Peaks)> voices)
    {
        if (voices.Count < 2) return voices.Count == 1 ? voices[0].Id : null;
        var a = voices.Select(v => Activity(v.Peaks).On).ToList();
        var o = voices.Select(v => Events.Onsets(v.Peaks.Up, v.Peaks.Down, v.Peaks.Rate)).ToList();
        var n = a.Max(x => x.Length);
        var most = Enumerable.Range(0, n).Select(k => a.Count(x => k < x.Length && x[k]) * 2 > voices.Count).ToArray();
        static double Near(List<double> x, List<double> y)
        {
            if (x.Count == 0) return 0;
            int j = 0, hit = 0;
            foreach (var t in x) { while (j + 1 < y.Count && Math.Abs(y[j + 1] - t) <= Math.Abs(y[j] - t)) j++; if (j < y.Count && Math.Abs(y[j] - t) < 0.12) hit++; }
            return (double)hit / x.Count;
        }
        var scores = Enumerable.Range(0, voices.Count).Select(i =>
        {
            int both = 0, miss = 0, extra = 0;
            for (var k = 0; k < n; k++) { var s = k < a[i].Length && a[i][k]; if (s && most[k]) both++; else if (most[k]) miss++; else if (s) extra++; }
            var song = (double)(5 * both) / Math.Max(1, 5 * both + 4 * miss + extra);
            var attacks = Enumerable.Range(0, voices.Count).Where(j => j != i).Sum(j => (Near(o[i], o[j]) + Near(o[j], o[i])) / 2) / (voices.Count - 1);
            return 0.55 * song + 0.45 * attacks;
        }).ToList();
        return voices[scores.IndexOf(scores.Max())].Id;
    }
    /// Solo propone: no cambia nada hasta que se acepte.
    public async Task SuggestGuides()
    {
        var sets = Groups.Select(g => (g.Id, Voices: Tracks.Where(t => t.Group == g.Id).Select(t => (t.Id, t.Peaks)).ToList())).Where(x => x.Voices.Count > 1).ToList();
        align.Suggesting = true; Notify();
        var found = await Task.Run(() => sets.Select(s => (s.Id, Best: Representative(s.Voices))).Where(x => x.Best != null).ToDictionary(x => x.Id, x => x.Best!.Value));
        align.Suggestion = found; align.Suggesting = false; Notify();
    }
}
