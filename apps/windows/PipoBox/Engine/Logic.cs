// Cuentas de tiempo, ediciones y eventos. Todo puro.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PipoBox;

/// Tramo cerrado, en segundos. En JSON: [inicio, fin].
[JsonConverter(typeof(SpanConverter))]
public readonly record struct Span(double Lo, double Hi)
{
    public double Length => Hi - Lo;
    public double Mid => (Lo + Hi) / 2;
    public bool Contains(double t) => t >= Lo && t <= Hi;
    public bool Overlaps(Span o) => Lo <= o.Hi && o.Lo <= Hi;
    public bool OverlapsMore(Span o) => Math.Min(Hi, o.Hi) - Math.Max(Lo, o.Lo) > 0.04;
    public Span Union(Span o) => new(Math.Min(Lo, o.Lo), Math.Max(Hi, o.Hi));
    public static Span Of(double a, double b) => new(Math.Min(a, b), Math.Max(a, b));
}
sealed class SpanConverter : JsonConverter<Span>
{
    public override Span Read(ref Utf8JsonReader r, Type t, JsonSerializerOptions o)
    {
        var a = JsonSerializer.Deserialize<double[]>(ref r)!;
        return new Span(a[0], a[1]);
    }
    public override void Write(Utf8JsonWriter w, Span v, JsonSerializerOptions o) { w.WriteStartArray(); w.WriteNumberValue(v.Lo); w.WriteNumberValue(v.Hi); w.WriteEndArray(); }
}

public static class Db
{
    public static double Lin(double d) => Math.Exp(d * 0.11512925464970229);
    public static double Of(double v) => 8.685889638065037 * Math.Log(Math.Max(v, 1e-6));
}

public static class Fmt
{
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    /// Número con signo menos tipográfico.
    public static string Text(this double v, int digits = 1)
    {
        var s = Math.Abs(v).ToString("F" + digits, Inv);
        return (v < 0 && double.Parse(s, Inv) != 0 ? "−" : "") + s;
    }
    public static string Clock(this double v)
    {
        var ms = (long)Math.Round(v * 1000);
        return string.Format(Inv, "{0}:{1:00}.{2:000}", ms / 60000, ms / 1000 % 60, ms % 1000);
    }
}

public enum EditKind { Manual, Auto, Breath }
public static class EditKinds
{
    public static string Title(this EditKind k) => k switch { EditKind.Manual => "Manual", EditKind.Auto => "Silencio", _ => "Respiración" };
    public static string Plural(this EditKind k) => k switch { EditKind.Manual => "Manuales", EditKind.Auto => "Silencios", _ => "Respiraciones" };
}
public sealed record Shape
{
    public double Start { get; set; }
    public double End { get; set; }
    public double FadeOut { get; set; }
    public double FadeIn { get; set; }
    public double Depth { get; set; }
    public Shape() { }
    public Shape(double start, double end, double fadeOut, double fadeIn, double depth) { Start = start; End = end; FadeOut = fadeOut; FadeIn = fadeIn; Depth = depth; }
    [JsonIgnore] public Span Span => new(Start, Math.Max(Start, End));
}
/// Un silenciado sobre el audio de un canal. El original nunca cambia.
public sealed record Edit
{
    public int Id { get; set; }
    public EditKind Kind { get; set; }
    public Shape Shape { get; set; } = new();
    public bool On { get; set; } = true;
    public bool Touched { get; set; }
    public Shape? Origin { get; set; }
    public Edit Copy() => this with { Shape = Shape with { }, Origin = Origin == null ? null : Origin with { } };
}
public sealed record Proposal(EditKind Kind, Shape Shape, string Key, bool Skipped);

public static class EditPlan
{
    public static List<Shape> Bridges(IReadOnlyList<Edit> edits, double gap = 0.1)
    {
        var all = edits.Where(e => e.On).OrderBy(e => e.Shape.Start).ToList();
        var o = new List<Shape>();
        for (var i = 0; i + 1 < all.Count; i++)
        {
            var (l, r) = (all[i], all[i + 1]); var (a, b) = (l.Shape, r.Shape);
            if (!(l.Kind == EditKind.Breath || r.Kind == EditKind.Breath) || b.End <= a.End || b.Start - a.End > gap) continue;
            o.Add(new Shape(Math.Min((a.Start + a.End) / 2, b.Start), Math.Max((b.Start + b.End) / 2, a.End), 2, 2, Math.Max(a.Depth, b.Depth)));
        }
        return o;
    }
    public static Span? Padded(Span r, double duration, double before, double after)
    {
        double a = r.Lo > 0.02 ? r.Lo + after / 1000 : r.Lo, b = r.Hi < duration - 0.02 ? r.Hi - before / 1000 : r.Hi;
        double lo = Math.Max(0, a), hi = Math.Min(duration, b);
        return hi - lo >= 0.005 ? new Span(lo, hi) : null;
    }
    static List<(double At, Span Span)> Joined(IEnumerable<(double At, Span Span)> list)
    {
        var o = new List<(double At, Span Span)>();
        foreach (var f in list.OrderBy(f => f.Span.Lo))
            if (o.Count > 0 && f.Span.Lo <= o[^1].Span.Hi) o[^1] = (o[^1].At, new Span(o[^1].Span.Lo, Math.Max(o[^1].Span.Hi, f.Span.Hi)));
            else o.Add(f);
        return o;
    }
    public static List<(double At, Shape Shape)> Silences(IEnumerable<Span> pauses, double duration, SilenceRule rule) =>
        Joined(pauses.Select(r => (r.Lo, Padded(r, duration, rule.Before, rule.After))).Where(p => p.Item2 != null).Select(p => (p.Lo, p.Item2!.Value)))
            .Select(f => (f.At, new Shape(f.Span.Lo, f.Span.Hi, rule.FadeOut, rule.FadeIn, rule.Depth))).ToList();
    public static List<(double At, Shape Shape)> Breaths(IEnumerable<Breath> found, double duration, BreathRule rule)
    {
        var kept = found.Where(b =>
        {
            var ms = b.Span.Length * 1000;
            return b.Clarity >= 1 - rule.Sensitivity / 100 && ms >= rule.MinLength - 0.5 && ms <= rule.MaxLength + 0.5 && b.Level >= rule.MinLevel && b.Level <= rule.MaxLevel;
        });
        return Joined(kept.Select(b => (At: b.Span.Lo, A: Math.Max(0, b.Span.Lo + rule.After / 1000), Z: Math.Min(duration, b.Span.Hi - rule.Before / 1000)))
                .Where(x => x.Z - x.A >= 0.005).Select(x => (x.At, new Span(x.A, x.Z))))
            .Select(f => (f.At, new Shape(f.Span.Lo, f.Span.Hi, rule.FadeOut, rule.FadeIn, rule.Depth))).ToList();
    }
    /// Fuera lo que pisa una edición tocada, y lo que en su mayor parte ya es manual.
    public static List<(double At, Shape Shape)> Free(List<(double At, Shape Shape)> list, IReadOnlyList<Edit> edits)
    {
        var touched = SilencePlan.Merged(edits.Where(e => e.Touched).Select(e => e.Shape.Span));
        var manual = SilencePlan.Merged(edits.Where(e => e.Kind == EditKind.Manual && !e.Touched).Select(e => e.Shape.Span));
        if (touched.Count == 0 && manual.Count == 0) return list;
        static double Covered(List<Span> v, Span r)
        {
            int lo = 0, hi = v.Count;
            while (lo < hi) { var m = (lo + hi) / 2; if (v[m].Hi <= r.Lo) lo = m + 1; else hi = m; }
            double sum = 0;
            while (lo < v.Count && v[lo].Lo < r.Hi) { sum += Math.Min(r.Hi, v[lo].Hi) - Math.Max(r.Lo, v[lo].Lo); lo++; }
            return sum;
        }
        return list.Where(p => Covered(touched, p.Shape.Span) <= 0 && Covered(manual, p.Shape.Span) < 0.5 * (p.Shape.End - p.Shape.Start)).ToList();
    }
    /// Lo de las sesiones viejas como ediciones, para que suene igual.
    public static List<(EditKind, Shape)> Legacy(IEnumerable<Span> cuts, IEnumerable<Span> soft, IEnumerable<(double At, Shape Shape)> auto, SilenceRule rule)
    {
        Shape Make(Span r, double depth) => new(r.Lo, r.Hi, rule.FadeOut, rule.FadeIn, depth);
        var automatic = auto.Select(a => a.Shape).ToList();
        var manual = SilencePlan.Merged(cuts);
        if (rule.Depth <= -80)
        {
            var i = 0;
            while (i < manual.Count)
            {
                var r = manual[i];
                var j = automatic.FindIndex(a => a.Start <= r.Hi && a.End >= r.Lo && !(a.Start <= r.Lo && a.End >= r.Hi));
                if (j >= 0) { manual[i] = new Span(Math.Min(r.Lo, automatic[j].Start), Math.Max(r.Hi, automatic[j].End)); automatic.RemoveAt(j); } else i++;
            }
            manual = SilencePlan.Merged(manual);
        }
        var all = manual.Select(r => (EditKind.Manual, Make(r, -80))).Concat(SilencePlan.Merged(soft).Select(r => (EditKind.Breath, Make(r, -12))))
            .Concat(automatic.Select(s => (EditKind.Auto, s)));
        return all.Select(x =>
        {
            var s = x.Item2 with { }; var half = (s.End - s.Start) * 500;
            s.FadeIn = Math.Min(s.FadeIn, half); s.FadeOut = Math.Min(s.FadeOut, half);
            return (x.Item1, s);
        }).ToList();
    }
}

public static class SilencePlan
{
    /// Ganancia (lineal) en `t` de un tramo silenciado.
    public static double Gain(double t, Span r, double fadeIn, double fadeOut, double depth)
    {
        if (!r.Contains(t)) return 1;
        var floor = depth <= -80 ? 0 : Db.Lin(depth);
        var k = Math.Min(1, r.Length / Math.Max(1e-9, fadeIn + fadeOut));
        double a = fadeOut * k, b = fadeIn * k, x = 0;
        if (a > 0 && t < r.Lo + a) x = 1 - (t - r.Lo) / a;
        else if (b > 0 && t > r.Hi - b) x = 1 - (r.Hi - t) / b;
        return floor + (1 - floor) * (0.5 - 0.5 * Math.Cos(Math.PI * x));
    }
    public static List<Span> Merged(IEnumerable<Span> list)
    {
        var o = new List<Span>();
        foreach (var r in list.OrderBy(r => r.Lo))
            if (o.Count > 0 && r.Lo <= o[^1].Hi) o[^1] = new Span(o[^1].Lo, Math.Max(o[^1].Hi, r.Hi)); else o.Add(r);
        return o;
    }
}

public static class Events
{
    public static List<Span> Find(float[] v, double rate, float floor, int join = 5)
    {
        var o = new List<(int A, int B)>();
        for (var k = 0; k < v.Length; k++)
            if (v[k] >= floor)
                if (o.Count > 0 && k - o[^1].B <= join) o[^1] = (o[^1].A, k); else o.Add((k, k));
        return o.Select(r => new Span(r.A / rate, (r.B + 1) / rate)).ToList();
    }
    /// Ataques: la señal salta por encima de lo que venía.
    public static List<double> Onsets(float[] up, float[] down, double rate)
    {
        int n = Math.Min(up.Length, down.Length), back = Math.Max(1, (int)(0.08 * rate)), rest = (int)(0.12 * rate);
        var e = new float[n];
        float top = 0;
        for (var i = 0; i < n; i++) { e[i] = Math.Max(up[i], down[i]); top = Math.Max(top, e[i]); }
        var floor = Math.Max(0.005f, top * 0.08f);
        var o = new List<double>(); float sum = 0; var last = -rest;
        for (var i = 0; i < n; i++)
        {
            var mean = sum / back;
            if (e[i] >= floor && e[i] > 3 * mean && i - last >= rest) { o.Add(i / rate); last = i; }
            sum += e[i]; if (i >= back) sum -= e[i - back];
        }
        return o;
    }
}

public static class TimeMap
{
    public const double MinZoom = 0.25, MinSpan = 0.002;
    public static double MaxZoom(double duration) => Math.Max(16, duration / MinSpan);
    public static double ClampOffset(double offset, double zoom, double duration) => Math.Clamp(offset, 0, Math.Max(0, duration - duration / zoom));
    public static double Time(double x, double width, double offset, double span) => offset + x / Math.Max(1, width) * span;
    public static double X(double time, double width, double offset, double span) => (time - offset) / span * width;
    public static (double Zoom, double Offset) Zoom(double zoom, double offset, double duration, double by, double t)
    {
        var f = Math.Clamp((t - offset) / (duration / zoom), 0, 1);
        var z = Math.Clamp(zoom * by, MinZoom, MaxZoom(duration));
        return (z, ClampOffset(t - f * duration / z, z, duration));
    }
    public static (double Zoom, double Offset) Fit(Span r, double duration)
    {
        var z = Math.Clamp(duration / Math.Max(MinSpan, r.Length), MinZoom, MaxZoom(duration));
        return (z, ClampOffset(r.Mid - duration / z / 2, z, duration));
    }
    static readonly double[] Steps = [0.0001, 0.0002, 0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
    public static double Step(double span, double width, double gap = 90)
    {
        foreach (var s in Steps) if (s / span * width >= gap) return s;
        return 900;
    }
    public static string Label(double t, double step)
    {
        var digits = step >= 1 ? 0 : step >= 0.1 ? 1 : step >= 0.01 ? 2 : step >= 0.001 ? 3 : 4;
        var unit = Math.Pow(10, digits); var v = Math.Round(t * unit) / unit; var m = (int)v / 60; var s = v - m * 60;
        var inv = CultureInfo.InvariantCulture;
        return m > 0 ? m + ":" + s.ToString("F" + digits, inv).PadLeft(digits > 0 ? digits + 3 : 2, '0') : s.ToString("F" + digits, inv) + " s";
    }
}
