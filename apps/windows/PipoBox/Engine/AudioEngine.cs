// Envoltura fina de la API C del motor. Las funciones valen desde cualquier hilo, menos abrir y destruir.
using System.Runtime.InteropServices;
using static PipoBox.Native;

namespace PipoBox;

public sealed class EngineError(string text) : Exception(text);

/// Avance y cancelación de un trabajo largo del motor. El motor avisa desde su hilo.
public sealed class Work
{
    volatile bool off;
    double at;
    public double Done => Volatile.Read(ref at);
    public bool Cancelled => off;
    public void Cancel() => off = true;
    public readonly PbProgress Callback;
    public Work() => Callback = (d, _) => { Volatile.Write(ref at, d); return off ? 0 : 1; };
}

public sealed record Repair(double Declick = 0, int? Bleed = null, double BleedAmount = 0, int? Guide = null, double Amount = 0);
/// Lo que hizo el motor.
public sealed record Repaired(Repair To, int Clicks = 0, double Removed = 0);
public sealed record Breath(int Id, Span Span, double Clarity, double Level = -30);

public sealed unsafe class AudioEngine
{
    IntPtr raw;
    AudioEngine(IntPtr p) => raw = p;
    public static AudioEngine? Create() { var p = pb_create(); return p == IntPtr.Zero ? null : new AudioEngine(p); }
    public static EngineError LastError() => new(Marshal.PtrToStringUTF8(pb_last_error()) ?? "Error del motor");
    public void OpenDevice() { if (pb_open_device(raw) == 0) throw LastError(); }
    /// Nadie más puede estar usando el motor.
    public void Destroy() { if (raw != IntPtr.Zero) pb_destroy(raw); raw = IntPtr.Zero; }
    public string DeviceName => Marshal.PtrToStringUTF8(pb_device_name(raw)) ?? "";

    /// Tarda: fuera del hilo principal. Entra mudo hasta que el modelo lo tenga.
    public int Add(string path)
    {
        var id = pb_track_add(raw, path);
        if (id < 0) throw LastError();
        SetAudible(id, false);
        return id;
    }
    public void Remove(int id) => pb_track_remove(raw, id);
    public PbTrackInfo? Info(int id) { PbTrackInfo i; return pb_track_get_info(raw, id, &i) == 0 ? null : i; }
    public void SetChain(int id, Chain c) { var p = Convert(c); pb_track_set_chain(raw, id, &p); }
    /// Las ediciones ya filtradas: solo las que suenan.
    public void SetEdits(int id, IReadOnlyList<Edit> edits)
    {
        var v = edits.Select(e => e.Shape).Concat(EditPlan.Bridges(edits))
            .Select(s => new PbEdit { start = s.Start, end = s.End, fade_out_ms = s.FadeOut, fade_in_ms = s.FadeIn, depth_db = s.Depth }).ToArray();
        fixed (PbEdit* p = v) pb_track_set_edits(raw, id, p, v.Length);
    }
    /// Pausas bajo el umbral, sin márgenes, sobre el audio que suena. Rápida.
    public List<Span> Silences(int id, double below, double longer)
    {
        var o = new PbRange[16384];
        fixed (PbRange* p = o)
        {
            var n = pb_track_find_silences(raw, id, below, longer, p, o.Length);
            return o.Take(Math.Max(0, n)).Select(r => new Span(r.start, Math.Max(r.start, r.end))).ToList();
        }
    }
    public void SetAudible(int id, bool on) => pb_track_set_audible(raw, id, on ? 1 : 0);
    /// Tarda. Sin arreglos (null) vuelve al original.
    public PbRepairResult Repair(int id, Repair? r, Work work)
    {
        PbRepair p; PbRepairResult o = default;
        pb_repair_none(&p);
        if (r != null)
        {
            p.declick = r.Declick;
            if (r.Bleed is int b) { p.bleed_id = b; p.bleed_amount = r.BleedAmount; }
            if (r.Guide is int g) { p.guide_id = g; p.align_amount = r.Amount; }
        }
        var ok = pb_track_repair(raw, id, &p, &o, work.Callback, IntPtr.Zero);
        GC.KeepAlive(work);
        if (ok == 0) throw LastError();
        return o;
    }
    /// Tarda. Devuelve el pico: más de 1 en 16 o 24 bits es que saturó.
    public float Export(int id, string path, int bits, Work work)
    {
        float peak = 0;
        var ok = pb_track_export(raw, id, path, bits, &peak, work.Callback, IntPtr.Zero);
        GC.KeepAlive(work);
        if (ok == 0) throw LastError();
        return peak;
    }
    public List<Breath> Breaths(int id)
    {
        var o = new PbBreath[4096];
        fixed (PbBreath* p = o)
        {
            var n = pb_track_find_breaths(raw, id, p, o.Length);
            if (n < 0) throw LastError();
            return o.Take(n).Select((b, i) => new Breath(i, new Span(b.start, Math.Max(b.start, b.end)), b.clarity, b.level_db)).ToList();
        }
    }
    public void Play() => pb_play(raw);
    public void Pause() => pb_pause(raw);
    public bool IsPlaying => pb_is_playing(raw) != 0;
    public void Seek(double s) => pb_seek(raw, s);
    public double Position => pb_position(raw);
    public bool IsBusy(int id) => pb_track_is_busy(raw, id) != 0;
    public float MasterPeak() => pb_read_master_peak(raw);
    public int Dropouts => pb_device_dropouts(raw, null);
    public void SetProcessed(bool on) => pb_set_listen_processed(raw, on ? 1 : 0);
    public void SetMonitorGain(double db) => pb_set_monitor_gain(raw, db);
    public void SetTrim(int id, double db) => pb_track_set_listen_trim(raw, id, db);
    public void SetRemoved(Tool? t) => pb_set_listen_removed(raw, t is Tool x ? RemovedFlag(x) ?? 0 : 0);
    public static uint? RemovedFlag(Tool t) => t switch { Tool.Ess => PB_ESS, Tool.Pops => PB_POPS, Tool.Declick => PB_DECLICK, Tool.Bleed => PB_BLEED, _ => null };

    /// Onda procesada con las mismas columnas que `source`. Tarda. null: el canal cambió.
    public Rendered? Render(int id, Peaks source, Chain c, bool aligned = false)
    {
        var n = source.Up.Length;
        float[] up = new float[n], down = new float[n], red = new float[n];
        fixed (float* u = up, d = down, r = red)
            if (pb_track_render_peaks(raw, id, source.Rate, u, d, r, n) < 0) return null;
        var o = new Rendered(source) { Up = up, Down = down, Reduction = red };
        // Referencia: el original con las ganancias y sin compresión; lo que asoma es lo que se recorta.
        // El FET no suma las suyas.
        var active = c.On.Contains(Tool.Dynamics) && c.CompressorActive;
        var dynamics = c.Model == DynamicsModel.Curve ? c.Curve.InGain + c.Curve.OutGain : c.Model == DynamicsModel.Optical ? c.Optical.Gain : c.Model == DynamicsModel.Color ? c.Color.Gain : 0;
        var pre = (float)Db.Lin((c.On.Contains(Tool.Amplify) ? c.Gain : 0) + (active ? dynamics : 0));
        if (c.On.Contains(Tool.Levels)) // la ganancia de niveles la calcula el motor: se deduce de la onda
        {
            float got = 0, want = 0;
            for (var i = 0; i < n; i++) if (up[i] > 0.001f) { got += up[i]; want += source.Up[i] * pre * (float)Db.Lin(-red[i]); }
            if (want > 0) pre *= got / want;
        }
        var fet = c.Model == DynamicsModel.Fet && active;
        if (aligned && fet) { o.RefUp = up; o.RefDown = down; }
        else if (aligned) // los picos del original ya no coinciden en el tiempo
        {
            o.RefUp = up.Select((v, i) => v * (float)Db.Lin(red[i])).ToArray();
            o.RefDown = down.Select((v, i) => v * (float)Db.Lin(red[i])).ToArray();
        }
        else { o.RefUp = source.Up.Select(v => v * pre).ToArray(); o.RefDown = source.Down.Select(v => v * pre).ToArray(); }
        o.Deepest = n > 0 ? -red.Max() : 0;
        o.Peak = n > 0 ? Math.Max(up.Max(), down.Max()) : 0;
        o.SourcePeak = source.Peak;
        return o;
    }
    /// Tarda. null: el canal cambió.
    public Removed? RenderRemoved(int id, Tool tool, Peaks source, Chain c)
    {
        if (RemovedFlag(tool) is not uint flag) return null;
        var n = source.Up.Length;
        float[] up = new float[n], down = new float[n], db = Array.Empty<float>();
        fixed (float* u = up, d = down)
            if (pb_track_render_removed(raw, id, flag, source.Rate, u, d, n) < 0) return null;
        if (tool is Tool.Ess or Tool.Pops)
        {
            db = new float[n];
            var none = new float[n];
            fixed (float* u = db, d = none)
                if (pb_track_render_removed(raw, id, flag | PB_REMOVED_DB, source.Rate, u, d, n) < 0) return null;
        }
        return new Removed(tool, c, up, down, db);
    }
    /// Detalle de un tramo. null: el motor no lo tiene.
    public Series? View(int id, uint what, double start, double end, int columns)
    {
        float[] lo = new float[columns], hi = new float[columns], rms = new float[columns];
        int n;
        fixed (float* l = lo, h = hi, r = rms) n = pb_track_render_view(raw, id, what, start, end, l, h, r, columns);
        if (n <= 0) return null;
        if (n < columns) { Array.Resize(ref lo, n); Array.Resize(ref hi, n); Array.Resize(ref rms, n); }
        return new Series(start, columns / (end - start), lo, hi, rms);
    }
    public float[]? Spectrum(int id, uint what, double start, double end, int columns, int rows)
    {
        var db = new float[columns * rows];
        fixed (float* p = db) return pb_track_render_spectrum(raw, id, what, start, end, p, columns, rows) == columns ? db : null;
    }
    public static double[] DynamicsCurve(Chain c, double[] x)
    {
        var p = Convert(c); p.on |= PB_DYNAMICS;
        var y = (double[])x.Clone();
        fixed (double* i = x, o = y) pb_dynamics_curve(&p, i, o, x.Length);
        return y;
    }
    /// Frases del canal contra la guía; solo lo seguro viene aplicado. Tarda.
    public List<Phrase> Phrases(int id, int guide, double amount, double stretch, double search, double strict, Span? range, Work work)
    {
        var o = new PbAlignOptions { amount = amount, max_stretch = stretch, search_ms = search, strictness = strict };
        var total = 0;
        var outp = new PbPhrase[4000];
        var points = new PbPoint[40000];
        int n;
        fixed (PbPhrase* po = outp)
        fixed (PbPoint* pp = points)
            n = pb_track_analyze_phrases(raw, id, guide, &o, range?.Lo ?? 0, range?.Hi ?? 0, po, outp.Length, pp, points.Length, &total, work.Callback, IntPtr.Zero);
        GC.KeepAlive(work);
        if (n < 0) throw LastError();
        return outp.Take(n).Select((p, i) =>
        {
            var state = p.state is >= 0 and <= 5 ? (PhraseState)p.state : PhraseState.Doubt;
            var src = new Span(p.src_start, Math.Max(p.src_start, p.src_end));
            var map = new PhraseMap { Start = p.dst_start, End = p.dst_end };
            for (var k = 0; k < p.point_count; k++) { var q = points[p.point_first + k]; map.Points.Add(new WarpPoint(q.src, q.dst)); }
            var ph = new Phrase { Id = i, Src = src, At = map, Proposed = map.Copy(), Confidence = p.confidence, State = state };
            if (state == PhraseState.Missing) ph.Src = map.Span; else if (state != PhraseState.Moved) ph.At = ph.Identity; // ante la duda, no mover
            return ph;
        }).ToList();
    }
    /// Reemplaza el mapa de frases del canal. Fuera del hilo principal.
    public void SetClips(int id, IReadOnlyList<Clip> clips)
    {
        var points = new List<PbPoint>();
        var list = clips.Select(c =>
        {
            var first = points.Count;
            points.AddRange(c.At.Points.Select(p => new PbPoint { src = p.Src, dst = p.Dst }));
            return new PbClip
            {
                src_start = c.Src.Lo, src_end = c.Src.Hi, dst_start = c.At.Start, dst_end = c.At.End, point_first = first, point_count = c.At.Points.Count,
                from_id = c.From, over = c.Over ? 1 : 0, mute = c.Mute ? 1 : 0, gain_db = c.Gain, fade_in_ms = c.FadeIn, fade_out_ms = c.FadeOut
            };
        }).ToArray();
        var pts = points.ToArray();
        fixed (PbClip* pc = list)
        fixed (PbPoint* pp = pts)
            if (pb_track_set_clips(raw, id, pc, list.Length, pp, pts.Length) == 0) throw LastError();
    }
    public List<(Span Span, double Score)> Match(int id, int guide, Span span, double radius)
    {
        var o = new PbCandidate[8];
        fixed (PbCandidate* p = o)
        {
            var n = pb_track_match(raw, id, guide, span.Lo, span.Hi, radius, p, 8);
            return o.Take(Math.Max(0, n)).Select(c => (new Span(c.start, Math.Max(c.start, c.end)), c.score)).ToList();
        }
    }
    public void SetPair(int left, int right, bool center) => pb_set_listen_pair(raw, left, right, center ? 1 : 0);

    /// Todo lo que el motor recibe de una cadena, para saber si dos suenan igual.
    public static string Signature(Chain c) { var p = Convert(c); return System.Convert.ToBase64String(new ReadOnlySpan<byte>(&p, sizeof(PbChain))); }
    public static PbChain Convert(Chain c)
    {
        PbChain p = default;
        pb_chain_defaults(&p);
        uint on = 0;
        foreach (var t in c.On)
            on |= t switch { Tool.Silence => PB_SILENCE, Tool.Amplify => PB_AMPLIFY, Tool.Dynamics => PB_DYNAMICS, Tool.Equalizer => PB_EQUALIZER, Tool.Levels => PB_LEVELS, Tool.Ess => PB_ESS, Tool.Pops => PB_POPS, _ => 0 };
        if (!c.CompressorActive) on &= ~PB_DYNAMICS; // sin ajustes o sin compresor: ni se procesa
        p.on = on;
        p.auto_silence = c.AutoSilence ? 1 : 0;
        var s = c.Silence;
        p.silence_below_db = s.Below; p.silence_longer_ms = s.LongerThan;
        p.silence_fade_in_ms = s.FadeIn; p.silence_fade_out_ms = s.FadeOut;
        p.silence_pad_before_ms = s.Before; p.silence_pad_after_ms = s.After; p.silence_depth_db = s.Depth;
        p.level_ride = c.Voices.Ride;
        p.gain_db = c.Gain;
        p.model = c.Model switch { DynamicsModel.Optical => 1, DynamicsModel.Color => 2, DynamicsModel.Fet => 3, _ => 0 };
        var d = c.Curve;
        var pts = d.Points.Count > 64 ? d.Points.Take(63).Append(d.Points[^1]).ToList() : (IReadOnlyList<CurvePoint>)d.Points; // conserva el último
        p.point_count = pts.Count;
        for (var i = 0; i < pts.Count; i++) { p.point_x[i] = pts[i].X; p.point_y[i] = pts[i].Y; }
        p.splines = d.Splines ? 1 : 0; p.joint = d.Joint ? 1 : 0; p.rms = d.Rms ? 1 : 0;
        p.attack_ms = d.Attack; p.release_ms = d.Release; p.det_attack_ms = d.DetAttack; p.det_release_ms = d.DetRelease; p.lookahead_ms = d.Lookahead;
        p.in_gain_db = d.InGain; p.out_gain_db = d.OutGain; p.low_hz = d.Low; p.high_hz = d.High;
        p.optical_type = c.Optical.Type == "3A" ? 1 : 0;
        p.optical_reduction = c.Optical.Reduction; p.optical_gain_db = c.Optical.Gain; p.optical_limit = c.Optical.Limit ? 1 : 0;
        var f = c.Fet;
        p.fet_ratio = Math.Max(0, Array.IndexOf(Fet.Ratios, f.Ratio));
        p.fet_input_db = f.Input; p.fet_output_db = f.Output; p.fet_attack = f.Attack; p.fet_release = f.Release; p.fet_mix = f.Mix;
        var k = c.Color;
        p.color_character = k.Character == "Cinta" ? 0 : k.Character == "Transformador" ? 2 : 1;
        p.color_threshold_db = k.Threshold; p.color_ratio = k.Ratio; p.color_attack_ms = k.Attack; p.color_release_ms = k.Release;
        p.color_saturation = k.Saturation; p.color_mix = k.Mix; p.color_gain_db = k.Gain;
        for (var i = 0; i < Math.Min(8, c.Eq.Bands.Count); i++) p.eq_db[i] = c.Eq.Bands[i];
        p.eq_master = c.Eq.Master;
        p.level_db = c.Voices.Level; p.ess = c.Voices.Ess; p.ess_from_hz = c.Voices.EssFrom; p.pops = c.Voices.Pops;
        return p;
    }
}
