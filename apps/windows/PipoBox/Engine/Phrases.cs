// Frases de Alinear: el modelo y los cambios sobre él. Todo puro.
using System.Text.Json.Serialization;

namespace PipoBox;

public enum PhraseState { Moved, Doubt, NoMatch, Missing, Extra, Manual }
public sealed record WarpPoint(double Src, double Dst);
public sealed record PhraseMap
{
    public double Start { get; set; }
    public double End { get; set; }
    public EqList<WarpPoint> Points { get; set; } = new();
    [JsonIgnore] public Span Span => new(Start, Math.Max(Start, End));
    public PhraseMap Copy() => this with { Points = new(Points) };
}
public sealed record Fill
{
    public int Track { get; set; }
    public double Gain { get; set; }
    public double FadeIn { get; set; } = 25;
    public double FadeOut { get; set; } = 40;
    public double Shift { get; set; }
}
public sealed record Phrase
{
    public int Id { get; set; }
    public Span Src { get; set; }
    public PhraseMap At { get; set; } = new();
    public PhraseMap? Proposed { get; set; }
    public double Confidence { get; set; } = 1;
    [JsonConverter(typeof(StateNumber))] public PhraseState State { get; set; }
    public bool Muted { get; set; }
    public bool Touched { get; set; }
    public bool Approved { get; set; }
    public bool Pinned { get; set; }
    public Fill? Fill { get; set; }
    public double? Weight { get; set; }
    public bool? Minor { get; set; }
    public Phrase Copy() => this with { At = At.Copy(), Proposed = Proposed?.Copy(), Fill = Fill == null ? null : Fill with { } };
    [JsonIgnore] public bool Own => State != PhraseState.Missing;
    [JsonIgnore] public PhraseMap Identity => new() { Start = Src.Lo, End = Src.Hi };
    [JsonIgnore] public bool Still => At.Points.All(p => Math.Abs(p.Dst - p.Src) < 1e-6) && Math.Abs(At.Start - Src.Lo) < 1e-6 && Math.Abs(At.End - Src.Hi) < 1e-6;
    [JsonIgnore] public bool Kept => Touched || Approved || Pinned || Fill != null;
    [JsonIgnore] public bool Pending => !Touched && !Approved && !Pinned && Fill == null && State is PhraseState.Doubt or PhraseState.NoMatch or PhraseState.Missing;
    [JsonIgnore] public bool Asks => Pending && Minor != true;
}
sealed class StateNumber : JsonConverter<PhraseState>
{
    public override PhraseState Read(ref System.Text.Json.Utf8JsonReader r, Type t, System.Text.Json.JsonSerializerOptions o) => (PhraseState)r.GetInt32();
    public override void Write(System.Text.Json.Utf8JsonWriter w, PhraseState v, System.Text.Json.JsonSerializerOptions o) => w.WriteNumberValue((int)v);
}
public sealed record Phrasing
{
    public List<Phrase> Phrases { get; set; } = [];
    public string Guide { get; set; } = "";
    public Phrasing Copy() => this with { Phrases = Phrases.Select(p => p.Copy()).ToList() };
    [JsonIgnore] public List<Phrase> Sorted => Phrases.OrderBy(p => p.At.Start).ThenBy(p => p.Id).ToList();
    [JsonIgnore] public List<Phrase> Own => Phrases.Where(p => p.Own).OrderBy(p => p.Src.Lo).ThenBy(p => p.Id).ToList();
    public bool SameAs(Phrasing? o) => o != null && Guide == o.Guide && Phrases.SequenceEqual(o.Phrases);
}

/// Instantes del audio propio ↔ del resultado, rectas entre puntos.
public sealed class Warp
{
    readonly List<double> src = [0], dst = [0];
    public Warp(Phrasing? p, double duration)
    {
        foreach (var q in p?.Own ?? [])
        {
            Add(q.Src.Lo, q.At.Start);
            foreach (var k in q.At.Points) Add(k.Src, k.Dst);
            Add(q.Src.Hi, q.At.End);
        }
        Add(duration, duration);
    }
    void Add(double s, double d) { if (s > src[^1] + 1e-9 && d > dst[^1] + 1e-9) { src.Add(s); dst.Add(d); } }
    public bool Same(Warp o) => src.SequenceEqual(o.src) && dst.SequenceEqual(o.dst);
    static double Map(double t, List<double> a, List<double> b)
    {
        int lo = 0, hi = a.Count - 1;
        if (t <= a[0]) return t;
        if (t >= a[hi]) return b[hi] + t - a[hi];
        while (hi - lo > 1) { var m = (lo + hi) / 2; if (a[m] <= t) lo = m; else hi = m; }
        return b[lo] + (t - a[lo]) * (b[hi] - b[lo]) / (a[hi] - a[lo]);
    }
    public double Out(double t) => Map(t, src, dst);
    public double Source(double t) => Map(t, dst, src);
}

public static class PhrasePlan
{
    const double Least = 0.05;
    public static Span Room(Phrasing p, int id, double duration)
    {
        var own = p.Own;
        var i = own.FindIndex(q => q.Id == id);
        if (i < 0) return new(0, duration);
        double lo = i > 0 ? own[i - 1].At.End : 0, hi = i + 1 < own.Count ? own[i + 1].At.Start : duration;
        return new(lo, Math.Max(lo, hi));
    }
    static void Shift(PhraseMap m, double d) { m.Start += d; m.End += d; for (var k = 0; k < m.Points.Count; k++) m.Points[k] = m.Points[k] with { Dst = m.Points[k].Dst + d }; }
    static double Clamp(double v, double lo, double hi) => Math.Min(hi, Math.Max(lo, v));
    /// Mueve la frase. Sin `push` se detiene en la vecina; con él la empuja.
    public static void Move(Phrasing p, int id, double d, bool push, double duration)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q == null) return;
        if (!q.Own) { Shift(q.At, Clamp(d, -q.At.Start, duration - q.At.End)); q.Touched = true; return; }
        var own = p.Own; var k = own.FindIndex(x => x.Id == id);
        var after = own.Skip(k + 1).ToList(); var before = own.Take(k).Reverse().ToList();
        double step;
        if (push)
        {
            double limit = d > 0 ? duration : 0, stack = 0;
            foreach (var n in d > 0 ? after : before) { if (n.Pinned) { limit = d > 0 ? n.At.Start : n.At.End; break; } stack += n.At.End - n.At.Start; }
            step = d > 0 ? Math.Min(d, Math.Max(0, limit - stack - q.At.End)) : Math.Max(d, Math.Min(0, limit + stack - q.At.Start));
        }
        else { var r = Room(p, id, duration); step = Clamp(d, Math.Min(0, r.Lo - q.At.Start), Math.Max(0, r.Hi - q.At.End)); }
        if (Math.Abs(step) < 1e-9) return;
        Shift(q.At, step); q.Touched = true;
        if (!push) return;
        var edge = step > 0 ? q.At.End : q.At.Start;
        foreach (var n in step > 0 ? after : before)
        {
            var over = step > 0 ? edge - n.At.Start : edge - n.At.End;
            if (!(step > 0 ? over > 1e-9 : over < -1e-9)) break;
            Shift(n.At, over); n.Touched = true; edge = step > 0 ? n.At.End : n.At.Start;
        }
    }
    public static void Stretch(Phrasing p, int id, bool end, double t, double duration)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q == null) return;
        var r = q.Own ? Room(p, id, duration) : new Span(0, duration);
        double a = q.At.Start, b = q.At.End;
        if (end)
        {
            var fix = q.At.Points.Count > 0 ? q.At.Points[^1].Dst : a;
            b = Clamp(t, fix + Least, Math.Max(fix + Least, r.Hi));
        }
        else
        {
            var fix = q.At.Points.Count > 0 ? q.At.Points[0].Dst : b;
            a = Clamp(t, Math.Min(r.Lo, fix - Least), fix - Least);
        }
        if (a != q.At.Start || b != q.At.End) { q.At.Start = a; q.At.End = b; q.Touched = true; }
    }
    public static int? AddPoint(Phrasing p, int id, double t, double duration)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q == null || !q.Own) return null;
        var w = new Warp(p, duration); var m = q.At;
        var k = m.Points.FindIndex(x => x.Dst > t); if (k < 0) k = m.Points.Count;
        double lo = k > 0 ? m.Points[k - 1].Dst : m.Start, hi = k < m.Points.Count ? m.Points[k].Dst : m.End;
        if (!(t > lo + Least / 2 && t < hi - Least / 2)) return null;
        m.Points.Insert(k, new WarpPoint(w.Source(t), t)); q.Touched = true;
        return k;
    }
    public static void MovePoint(Phrasing p, int id, int k, double t)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q == null || k < 0 || k >= q.At.Points.Count) return;
        var m = q.At;
        double lo = (k > 0 ? m.Points[k - 1].Dst : m.Start) + Least / 2, hi = (k + 1 < m.Points.Count ? m.Points[k + 1].Dst : m.End) - Least / 2;
        var v = Clamp(t, lo, Math.Max(lo, hi));
        if (v != m.Points[k].Dst) { m.Points[k] = m.Points[k] with { Dst = v }; q.Touched = true; }
    }
    public static void RemovePoint(Phrasing p, int id, int k)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q == null || k < 0 || k >= q.At.Points.Count) return;
        q.At.Points.RemoveAt(k); q.Touched = true;
    }
    public static bool Split(Phrasing p, int id, double t, int newId, double duration)
    {
        var i = p.Phrases.FindIndex(x => x.Id == id);
        if (i < 0 || !p.Phrases[i].Own || !(t > p.Phrases[i].At.Start + Least && t < p.Phrases[i].At.End - Least)) return false;
        var w = new Warp(p, duration); var q = p.Phrases[i];
        var s = Clamp(w.Source(t), q.Src.Lo + 0.001, q.Src.Hi - 0.001);
        var a = q.Copy(); var b = q.Copy();
        a.Src = new(q.Src.Lo, s); a.At = new() { Start = q.At.Start, End = t, Points = new(q.At.Points.Where(x => x.Dst < t - Least / 2)) }; a.Proposed = null; a.Touched = true;
        b.Id = newId; b.Src = new(s, q.Src.Hi); b.At = new() { Start = t, End = q.At.End, Points = new(q.At.Points.Where(x => x.Dst > t + Least / 2)) }; b.Proposed = null; b.Touched = true;
        p.Phrases[i] = a; p.Phrases.Add(b);
        return true;
    }
    public static void Join(Phrasing p, int id)
    {
        var own = p.Own; var k = own.FindIndex(x => x.Id == id);
        var i = p.Phrases.FindIndex(x => x.Id == id);
        if (k < 0 || k + 1 >= own.Count || i < 0) return;
        Phrase a = own[k], b = own[k + 1];
        var q = a.Copy();
        q.Src = new(a.Src.Lo, b.Src.Hi);
        var pts = a.At.Points.Append(new WarpPoint(a.Src.Hi, a.At.End));
        if (b.Src.Lo > a.Src.Hi + 0.001 && b.At.Start > a.At.End + 0.001) pts = pts.Append(new WarpPoint(b.Src.Lo, b.At.Start));
        q.At = new() { Start = a.At.Start, End = b.At.End, Points = new(pts.Concat(b.At.Points)) };
        q.Proposed = null; q.Touched = true; q.Muted = a.Muted && b.Muted;
        p.Phrases[i] = q; p.Phrases.RemoveAll(x => x.Id == b.Id);
    }
    public static void Restore(Phrasing p, int id, double duration)
    {
        var q = p.Phrases.Find(x => x.Id == id);
        if (q?.Proposed is not PhraseMap m) return;
        q.Muted = false; q.Pinned = false;
        if (!q.Own) { q.Fill = null; q.Approved = false; q.At = m.Copy(); return; }
        var r = Room(p, id, duration);
        var v = m.Copy(); v.Start = Math.Max(v.Start, r.Lo); v.End = Math.Max(v.Start + Least, Math.Min(v.End, r.Hi));
        v.Points.RemoveAll(x => x.Dst <= v.Start || x.Dst >= v.End);
        q.At = v; q.Touched = false; q.Approved = true;
    }
    /// Reanalizar: entra lo nuevo y queda lo corregido a mano, lo dado por bueno y los rellenos.
    public static List<Phrase> Merge(List<Phrase> old, List<Phrase> found, Span? range, double duration)
    {
        var keep = old.Where(q => q.Kept || (range is Span rg && !rg.Overlaps(q.Src) && !rg.Overlaps(q.At.Span))).ToList();
        static bool Touch(Span a, Span b) => a.OverlapsMore(b);
        var fresh = found.Where(n => !keep.Any(k => n.Own ? k.Own && Touch(k.Src, n.Src) : Touch(k.At.Span, n.At.Span) && (!k.Own || !k.Still)));
        var all = keep.Concat(fresh).ToList();
        var order = Enumerable.Range(0, all.Count).Where(i => all[i].Own).OrderBy(i => all[i].Src.Lo).ToList();
        var drop = new HashSet<int>();
        for (var k = 0; k < order.Count; k++)
        {
            var i = order[k];
            if (all[i].Kept) continue;
            var lo = order.Take(k).Reverse().Where(j => !drop.Contains(j)).Select(j => (double?)all[j].At.End).FirstOrDefault() ?? 0;
            var hi = order.Skip(k + 1).Where(j => all[j].Kept).Select(j => (double?)all[j].At.Start).FirstOrDefault() ?? duration;
            var m = all[i].At.Copy();
            if (m.Start < lo - 1e-9 || m.End > hi + 1e-9)
            {
                m.Start = Math.Max(m.Start, lo); m.End = Math.Min(m.End, hi); m.Points.RemoveAll(x => x.Dst <= m.Start + 0.01 || x.Dst >= m.End - 0.01);
                if (m.End - m.Start < Least)
                {
                    var same = all[i].Identity;
                    if (same.Start >= lo && same.End <= hi) m = same; else { drop.Add(i); continue; }
                }
                all[i].At = m;
            }
        }
        return all.Where((_, i) => !drop.Contains(i)).OrderBy(p => p.At.Start).ThenBy(p => p.Id).ToList();
    }
}

/// Un trozo que se manda al motor.
public sealed record Clip(Span Src, PhraseMap At, int From = -1, bool Over = false, bool Mute = false, double Gain = 0, double FadeIn = 0, double FadeOut = 0)
{
    public static List<Clip> List(Phrasing p, Func<int, int?> engine)
    {
        var o = new List<Clip>();
        foreach (var q in p.Phrases)
        {
            if (q.Own) o.Add(new Clip(q.Src, q.Pinned ? q.Identity : q.At.Copy(), Mute: q.Muted));
            else if (q.Fill is Fill f && !q.Muted && engine(f.Track) is int e)
            {
                var m = q.At.Copy(); var d = f.Shift / 1000; m.Start += d; m.End += d;
                o.Add(new Clip(q.Src, m, From: e, Over: true, Gain: f.Gain, FadeIn: f.FadeIn, FadeOut: f.FadeOut));
            }
        }
        return o;
    }
    public bool Idle => !Over && !Mute && At.Start == Src.Lo && At.End == Src.Hi && At.Points.All(p => p.Src == p.Dst);
}
