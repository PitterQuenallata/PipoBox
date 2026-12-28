// Picos, niveles de detalle y tramos a pedido. Todo sale del motor: no hay otro lector de audio.
namespace PipoBox;

/// Columnas de una onda: mínimo y máximo con signo y RMS, desde `Start`, `Rate` por segundo.
public sealed class Series(double start, double rate, float[] lo, float[] hi, float[] rms)
{
    public double Start = start, Rate = rate;
    public float[] Lo = lo, Hi = hi, Rms = rms;
    public double End => Start + Lo.Length / Rate;
    public (float Lo, float Hi, float Rms)? Get(double a, double b)
    {
        double i = (a - Start) * Rate, j = (b - Start) * Rate;
        if (!(j > 0 && i < Lo.Length)) return null;
        int from = Math.Max(0, Math.Min(Lo.Length - 1, (int)i)), to = Math.Max(from + 1, Math.Min(Lo.Length, (int)Math.Ceiling(j)));
        float l = Lo[from], h = Hi[from], s = Rms[from] * Rms[from];
        for (var k = from + 1; k < to; k++) { l = Math.Min(l, Lo[k]); h = Math.Max(h, Hi[k]); s += Rms[k] * Rms[k]; }
        return (l, h, MathF.Sqrt(s / (to - from)));
    }
}

/// El original de un canal en varios niveles de detalle.
public sealed class Pyramid
{
    public const int Base = 128;
    public readonly double SampleRate, Duration;
    public readonly List<Series> Levels = [];
    public Pyramid(double sampleRate, double duration, Series fine)
    {
        SampleRate = sampleRate; Duration = duration; Levels.Add(fine);
        while (Levels[^1].Lo.Length > 2000) Levels.Add(Shrink(Levels[^1]));
    }
    static Series Shrink(Series s)
    {
        var n = (s.Lo.Length + 3) / 4;
        float[] lo = new float[n], hi = new float[n], rms = new float[n];
        for (var i = 0; i < n; i++)
        {
            var v = s.Get(i * 4 / s.Rate, Math.Min(s.Lo.Length, i * 4 + 4) / s.Rate)!.Value;
            (lo[i], hi[i], rms[i]) = (v.Lo, v.Hi, v.Rms);
        }
        return new Series(0, s.Rate / 4, lo, hi, rms);
    }
    public Series Level(double secondsPerPixel)
    {
        for (var i = Levels.Count - 1; i >= 0; i--) if (1 / Levels[i].Rate <= secondsPerPixel * 1.001) return Levels[i];
        return Levels[0];
    }
}

/// Picos de la onda por columna de tiempo (positivos hacia arriba y hacia abajo).
public sealed class Peaks
{
    public float[] Up = [], Down = [];
    public double Rate = 100;
    public Pyramid? Fine;
    public float Peak;
    public double Duration => Up.Length / Rate;

    public static double Sample(float[] v, double a, double b)
    {
        if (!(a >= 0 && a < v.Length)) return 0;
        if (b - a <= 1)
        {
            var i = (int)a; var f = a - i;
            return v[i] * (1 - f) + v[Math.Min(i + 1, v.Length - 1)] * f;
        }
        float m = 0;
        var end = Math.Min(v.Length, Math.Max((int)a + 1, (int)Math.Ceiling(b)));
        for (var k = (int)a; k < end; k++) m = Math.Max(m, v[k]);
        return m;
    }
    /// Columnas de 100 por segundo y pirámide, pedidas al motor sobre el audio original.
    public static Peaks Read(AudioEngine engine, int id)
    {
        var info = engine.Info(id) ?? throw AudioEngine.LastError();
        var sr = info.sample_rate;
        var frames = (long)Math.Round(info.duration * sr);
        Series Columns(int size)
        {
            var whole = (int)(frames / size);
            var rest = frames - (long)whole * size > 0 ? 1 : 0;
            float[] lo = new float[whole + rest], hi = new float[whole + rest], rms = new float[whole + rest];
            void Put(Series s, int at) { Array.Copy(s.Lo, 0, lo, at, s.Lo.Length); Array.Copy(s.Hi, 0, hi, at, s.Hi.Length); Array.Copy(s.Rms, 0, rms, at, s.Rms.Length); }
            if (whole > 0) Put(engine.View(id, 0, 0, (long)whole * size / sr, whole) ?? throw AudioEngine.LastError(), 0);
            if (rest > 0) Put(engine.View(id, 0, (long)whole * size / sr, info.duration, 1) ?? throw AudioEngine.LastError(), whole);
            return new Series(0, sr / size, lo, hi, rms);
        }
        var col = Math.Max(1, (int)Math.Round(sr / 100));
        var c = Columns(col);
        if (c.Lo.Length == 0) throw new EngineError("El audio está vacío");
        var p = new Peaks { Rate = sr / col, Up = c.Hi.Select(v => Math.Max(0, v)).ToArray(), Down = c.Lo.Select(v => Math.Max(0, -v)).ToArray(), Fine = new Pyramid(sr, info.duration, Columns(Pyramid.Base)) };
        p.Peak = Math.Max(p.Up.Max(), p.Down.Max());
        return p;
    }
}

public sealed record Removed(Tool Tool, Chain Chain, float[] Up, float[] Down, float[] Db);

/// Onda procesada del motor. Nadie la modifica después de crearla (salvo `Removed`, antes de publicarla).
public sealed class Rendered
{
    public Removed? Removed;
    public readonly Peaks Source;
    public float[] Up, Down, RefUp, RefDown, Reduction;
    public float Deepest, Peak, SourcePeak;
    public Rendered(Peaks p)
    {
        Source = p; Up = p.Up; Down = p.Down; RefUp = p.Up; RefDown = p.Down; Reduction = new float[p.Up.Length];
        SourcePeak = Peak = p.Peak;
    }
}

public readonly record struct Version2(long A, int B = 0);
public sealed record Tile(double Start, double End, int Columns, Version2 Version, Series? Series);

public static class ViewPlan
{
    public const double Margin = 0.5, Line = 8;
    public static (double Start, double End, int Columns)? Need(Span visible, int width, double sampleRate, double duration, Version2 version, Tile? have)
    {
        double span = visible.Length, a = Math.Max(0, visible.Lo), b = Math.Min(duration, visible.Hi);
        if (!(span > 0 && width > 1 && b > a)) return null;
        var per = span / width;
        if (per * sampleRate < Line) per = 1 / sampleRate;
        if (have is Tile t && t.Version == version && t.Start <= a + per && t.End >= b - per)
        {
            var had = (t.End - t.Start) / Math.Max(1, t.Columns);
            if (had <= per * 1.4 && had >= per / 3) return null;
        }
        double first = Math.Floor(Math.Max(0, a - span * Margin) / per), last = Math.Ceiling(Math.Min(duration, b + span * Margin) / per);
        return (first * per, last * per, Math.Max(1, (int)(last - first)));
    }
}

/// Pide tramos en segundo plano: uno por clave a la vez, gana el último pedido, y guarda pocos.
public sealed class ViewStore
{
    public readonly record struct Key(int Id, uint What);
    public sealed record Request(double Start, double End, int Columns, Version2 Version, Func<Series?> Make);
    const int Capacity = 96;
    public readonly Dictionary<Key, Tile> Tiles = [];
    readonly List<Key> order = [];
    readonly HashSet<Key> running = [];
    readonly Dictionary<Key, Request> next = [];
    readonly Dictionary<Key, Dictionary<object, Action>> waiting = [];

    public Tile? Get(Key k, Request? r, object who, Action arrived)
    {
        if (r != null)
        {
            if (!waiting.TryGetValue(k, out var w)) waiting[k] = w = [];
            w[who] = arrived;
            next[k] = r; Start(k);
        }
        var i = order.IndexOf(k);
        if (i >= 0 && i != order.Count - 1) { order.RemoveAt(i); order.Add(k); }
        return Tiles.GetValueOrDefault(k);
    }
    async void Start(Key k)
    {
        if (running.Contains(k) || running.Count >= Math.Max(2, Environment.ProcessorCount - 2) || !next.Remove(k, out var r)) return;
        running.Add(k);
        var s = await Task.Run(() => { try { return r.Make(); } catch (Exception) { return null; } });
        running.Remove(k);
        if (!Tiles.ContainsKey(k)) order.Add(k);
        Tiles[k] = new Tile(r.Start, r.End, r.Columns, r.Version, s);
        if (next.TryGetValue(k, out var again) && again.Start == r.Start && again.End == r.End && again.Version == r.Version) next.Remove(k);
        while (order.Count > Capacity) { Tiles.Remove(order[0]); order.RemoveAt(0); }
        if (waiting.Remove(k, out var back)) foreach (var f in back.Values.ToList()) f();
        foreach (var other in next.Keys.ToList()) Start(other);
    }
    public void Clear() { Tiles.Clear(); order.Clear(); next.Clear(); waiting.Clear(); }
}
