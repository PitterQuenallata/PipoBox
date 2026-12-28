// Trabajo en segundo plano: ondas, arreglos, frases y «Mismo volumen». Todo se llama y responde en el hilo de la interfaz.
namespace PipoBox;

/// Onda de un canal del motor.
public sealed class Wave
{
    public Rendered Data;
    public bool Slow;
    public int Sent, Drawn, Version, Applied, Tries;
    public DateTime? Since;
    public Wave(Peaks p) => Data = new Rendered(p);
}

/// Calcula las ondas del motor: agrupa cambios, descarta lo viejo y atiende primero lo que se ve.
public sealed class Renderer
{
    const double Wait = 0.15, Late = 0.2;
    readonly int limit = Math.Max(1, Environment.ProcessorCount / 2);
    public string? Activity;
    public bool Busy;
    public AudioEngine? Engine;
    public HashSet<int> Present = [];
    public readonly HashSet<int> OnScreen = [], Aligned = [];
    public bool Eager;
    public int? Front;
    Tool? removedTool;
    public Tool? RemovedTool { get => removedTool; set { if (removedTool == value) return; removedTool = value; foreach (var e in Present.ToList()) Refresh(e); } }
    HashSet<int> aligning = [];
    public HashSet<int> Aligning { get => aligning; set { if (aligning.SetEquals(value)) return; aligning = value; Watch(); } }
    readonly Dictionary<int, Wave> waves = [];
    Task outbox = Task.CompletedTask;
    readonly Dictionary<int, (Peaks, Chain)> jobs = [];
    readonly HashSet<int> dirty = [];
    public readonly HashSet<int> Running = [];
    int debounce;
    bool debouncing, watching, shown;
    HashSet<int> batch = [];
    DateTime? batchStart, clearAt;
    int opened, opening, left;
    /// Llegó una onda o cambió el texto de avance.
    public event Action? Changed;

    public bool Idle => Running.Count == 0 && !aligning.Overlaps(Present) && !dirty.Overlaps(Present) && !Present.Any(e => Sending(e) || Engine?.IsBusy(e) == true);
    bool Sending(int e) => waves.TryGetValue(e, out var w) && w.Applied != w.Version;
    public Wave Wave(int e, Peaks p) { if (!waves.TryGetValue(e, out var w)) waves[e] = w = new Wave(p); return w; }

    /// Manda al motor lo que cambió del canal (null: igual que antes) y pide su onda.
    public async void Request(int e, Peaks p, Chain c, Chain? chain, List<Edit>? edits)
    {
        if (Engine is not AudioEngine engine) return;
        var w = Wave(e, p); var version = ++w.Version; w.Tries = 0;
        var sent = outbox = outbox.ContinueWith(_ =>
        {
            if (chain != null) engine.SetChain(e, chain);
            if (edits != null) engine.SetEdits(e, edits);
        }, TaskScheduler.Default);
        jobs[e] = (p, c); dirty.Add(e);
        Debounce();
        Watch();
        await sent;
        if (waves.TryGetValue(e, out var now)) { now.Applied = version; if (Eager) now.Sent = version; }
        Pump(); Tick();
    }
    async void Debounce()
    {
        var n = ++debounce; debouncing = true;
        await Task.Delay(TimeSpan.FromSeconds(Wait));
        if (n != debounce) return;
        debouncing = false; Pump();
    }
    public void Refresh(int e)
    {
        if (!jobs.TryGetValue(e, out var j)) return;
        Request(e, j.Item1, j.Item2, null, null);
        if (e == Front) { debounce++; debouncing = false; Pump(); }
    }
    /// Espera a que los ajustes pendientes hayan llegado al motor.
    public Task Delivered() => outbox;
    public void Forget(int e) { waves.Remove(e); jobs.Remove(e); dirty.Remove(e); OnScreen.Remove(e); }
    public void Stop() { debounce++; dirty.Clear(); outbox.Wait(2000); }
    public void Opening(int n) { opening += n; Show(); }
    public void OpenedOne() { opened++; Show(); }
    public void OpeningDone(int n) { opening -= n; opened = Math.Max(0, opened - n); if (opening == 0) { Activity = null; Tick(); Changed?.Invoke(); } }

    void Pump()
    {
        var waiting = debouncing;
        if ((waiting && !Eager) || Engine is not AudioEngine engine) return;
        while (Running.Count < limit)
        {
            var ready = dirty.Where(e => Present.Contains(e) && !Running.Contains(e) && !Sending(e) && (!waiting || e == Front)).ToList();
            if (ready.Count == 0) return;
            var e = ready.OrderBy(Rank).ThenBy(x => x).First();
            if (!jobs.TryGetValue(e, out var j) || !waves.TryGetValue(e, out var w)) return;
            dirty.Remove(e); Running.Add(e);
            Compute(engine, e, j.Item1, j.Item2, w.Version, Aligned.Contains(e), removedTool);
        }
    }
    async void Compute(AudioEngine engine, int e, Peaks p, Chain c, int version, bool moved, Tool? tool)
    {
        var o = await Task.Run(() =>
        {
            var r = engine.Render(e, p, c, moved);
            if (tool is Tool t && r != null) r.Removed = engine.RenderRemoved(e, t, p, c);
            return r;
        });
        Running.Remove(e);
        if (waves.TryGetValue(e, out var w))
        {
            if (w.Version == version) { if (o != null) { w.Drawn = version; w.Data = o; } else if (w.Tries < 2) { w.Tries++; dirty.Add(e); } }
            else if (Eager && o != null) { w.Drawn = version; w.Data = o; }
        }
        Changed?.Invoke();
        Pump(); Tick();
    }
    int Rank(int e) => e == Front ? 0 : OnScreen.Contains(e) ? 1 : 2;
    async void Watch()
    {
        Tick();
        if (watching) return;
        watching = true;
        while (true)
        {
            await Task.Delay(50);
            Tick();
            if (batchStart == null && clearAt == null) break;
        }
        watching = false;
    }
    void Tick()
    {
        var now = DateTime.UtcNow;
        var pending = new HashSet<int>();
        var changed = false;
        foreach (var e in Present)
        {
            if (!waves.TryGetValue(e, out var w)) continue;
            if (Running.Contains(e) || dirty.Contains(e) || aligning.Contains(e) || Sending(e) || Engine?.IsBusy(e) == true)
            {
                pending.Add(e);
                w.Since ??= now;
                var slow = (now - w.Since.Value).TotalSeconds >= Late;
                if (w.Slow != slow) { w.Slow = slow; changed = true; }
            }
            else { w.Since = null; if (w.Slow) { w.Slow = false; changed = true; } }
        }
        if (pending.Count > 0)
        {
            if (batchStart == null) { batchStart = now; batch = []; shown = false; }
            batch.UnionWith(pending); batch.IntersectWith(Present);
            clearAt = null;
            if ((now - batchStart.Value).TotalSeconds >= Late) shown = true;
        }
        else if (batchStart != null)
        {
            batchStart = null;
            if (shown) clearAt = now.AddSeconds(2);
        }
        if (clearAt is DateTime c && now >= c) { clearAt = null; shown = false; }
        left = pending.Count;
        Show();
        if (changed) Changed?.Invoke();
    }
    void Show()
    {
        var text = opening > 0 ? $"Abriendo {Math.Min(opened + 1, opening)} de {opening}"
            : batchStart != null && shown ? $"Aplicando cambios, {batch.Count - left} de {batch.Count}"
            : clearAt != null ? "Cambios aplicados" : null;
        var busy = opening > 0 || (batchStart != null && shown);
        if (Activity == text && Busy == busy) return;
        Activity = text; Busy = busy; Changed?.Invoke();
    }
}

/// Lleva el motor al último estado pedido de arreglos: uno por canal y cancelando lo viejo.
public sealed class Aligner
{
    public readonly int Limit = Math.Max(1, Environment.ProcessorCount / 2);
    public AudioEngine? Engine;
    public Action<HashSet<int>> Changed = _ => { };
    public Action<int, Repaired?> Done = (_, _) => { };
    public Action<string> Report = _ => { };
    readonly Dictionary<int, Repair> wanted = [], failed = [];
    public readonly Dictionary<int, Repair> Applied = [];
    public readonly Dictionary<int, (Repair? To, Work Work)> Running = [];
    HashSet<int> present = [], known = [];
    int debounce;
    bool debouncing;
    readonly List<string> errors = [];
    Repair? Goal(int e) => wanted.TryGetValue(e, out var w) && w != failed.GetValueOrDefault(e) ? w : null;
    public HashSet<int> Pending => present.Where(e => Goal(e) != Applied.GetValueOrDefault(e) || Running.ContainsKey(e)).ToHashSet();

    public List<int> Want(Dictionary<int, Repair> all, HashSet<int> p, IEnumerable<int> k)
    {
        var changed = p.Where(e => all.GetValueOrDefault(e) != wanted.GetValueOrDefault(e)).ToList();
        var back = p.Except(present).Any();
        present = new(p); known = new(k); known.UnionWith(p);
        foreach (var e in changed) { if (all.TryGetValue(e, out var r)) wanted[e] = r; else wanted.Remove(e); failed.Remove(e); }
        foreach (var (e, job) in Running) if (p.Contains(e) && job.To != Goal(e)) job.Work.Cancel();
        if (changed.Count > 0 || back) Debounce();
        Changed(Pending);
        return changed;
    }
    async void Debounce()
    {
        var n = ++debounce; debouncing = true;
        await Task.Delay(400);
        if (n != debounce) return;
        debouncing = false; Pump();
    }
    public void Forget(int e) { if (Running.TryGetValue(e, out var j)) j.Work.Cancel(); wanted.Remove(e); Applied.Remove(e); failed.Remove(e); known.Remove(e); }
    public void Stop() { debounce++; present = []; foreach (var j in Running.Values) j.Work.Cancel(); }
    void Pump()
    {
        if (debouncing || Engine is not AudioEngine engine) return;
        foreach (var e in Pending.Order().ToList())
        {
            if (Running.Count >= Limit) break;
            if (Running.ContainsKey(e)) continue;
            var to = Goal(e); var work = new Work();
            Running[e] = (to, work);
            Run(engine, e, to, work);
        }
    }
    async void Run(AudioEngine engine, int e, Repair? to, Work work)
    {
        string? error = null; Repaired? o = null;
        await Task.Run(() =>
        {
            try { var r = engine.Repair(e, to, work); if (to != null) o = new Repaired(to, r.clicks, r.bleed_removed_db); }
            catch (EngineError x) { error = x.Message; }
        });
        Running.Remove(e);
        if (known.Contains(e))
        {
            if (error == null) { if (to == null) Applied.Remove(e); else Applied[e] = to; Done(e, o); }
            else if (!work.Cancelled) { if (to != null) failed[e] = to; else Applied.Remove(e); errors.Add(error); }
        }
        Pump(); Changed(Pending);
        if (Pending.Count == 0 && errors.Count > 0)
        {
            var n = errors.Count; var why = string.Join("\n", errors.Distinct().Order().Take(3));
            errors.Clear();
            Report((n == 1 ? "No se pudo arreglar 1 canal: queda sin arreglar." : $"No se pudieron arreglar {n} canales: quedan sin arreglar.") + "\n" + why);
        }
    }
}

/// Lleva al motor el último mapa de frases de cada canal: uno por canal a la vez y gana el último.
public sealed class Arranger
{
    readonly int limit = Math.Max(2, Environment.ProcessorCount / 2);
    public AudioEngine? Engine;
    public Action<int> Done = _ => { };
    public Action<string> Report = _ => { };
    readonly Dictionary<int, List<Clip>> wanted = [];
    public readonly Dictionary<int, List<Clip>> Applied = [];
    readonly HashSet<int> running = [];
    static bool Same(List<Clip>? a, List<Clip>? b) => (a ?? []).SequenceEqual(b ?? []);
    public bool Idle => running.Count == 0 && Pending.Count == 0;
    public List<int> Pending => wanted.Keys.Where(e => !Same(wanted[e], Applied.GetValueOrDefault(e))).Order().ToList();
    public void Want(int e, List<Clip> clips)
    {
        var c = clips.All(x => x.Idle) ? [] : clips;
        if (Same(wanted.GetValueOrDefault(e), c)) return;
        wanted[e] = c; Pump();
    }
    public void Refill(int source)
    {
        foreach (var (e, c) in wanted) if (c.Any(x => x.From == source)) Applied.Remove(e);
        Pump();
    }
    public void Forget(int e) { wanted.Remove(e); Applied.Remove(e); }
    void Pump()
    {
        if (Engine is not AudioEngine engine) return;
        foreach (var e in Pending)
        {
            if (running.Count >= limit) break;
            if (!running.Contains(e)) Run(engine, e, wanted[e]);
        }
    }
    async void Run(AudioEngine engine, int e, List<Clip> c)
    {
        running.Add(e);
        string? error = null;
        await Task.Run(() => { try { engine.SetClips(e, c); } catch (EngineError x) { error = x.Message; } });
        running.Remove(e);
        if (wanted.ContainsKey(e)) { Applied[e] = c; if (error != null) Report(error); else Done(e); }
        Pump();
    }
}

/// «Mismo volumen»: compensa en la escucha para que ningún compresor gane por sonar más fuerte. Usa un motor aparte y sin salida.
public sealed class Matcher
{
    public sealed record Item(int Id, string Path, Peaks Peaks, Chain Chain, List<Edit> Edits, bool Chosen);
    sealed record Job(string Key, Item Item, Chain Chain, bool Now);
    public readonly Dictionary<int, double> Trim = [];
    public bool Busy;
    public event Action? Changed;
    readonly Dictionary<string, double> cache = [];
    List<Job> queue = [];
    bool running, debouncing, on;
    int debounce;
    List<Item> items = [];
    AudioEngine? engine;
    // Motor aparte: solo lo toca la tarea en curso (hay una por vez).
    AudioEngine? shadow;
    (string Path, int Id)? loaded;
    (string Key, float[] Peaks)? plain;
    Task current = Task.CompletedTask;

    public void Update(List<Item> all, bool enabled, AudioEngine? target)
    {
        items = all; on = enabled; engine = target;
        Refresh();
        var n = ++debounce; debouncing = true;
        Wait(n);
    }
    async void Wait(int n) { await Task.Delay(250); if (n != debounce) return; debouncing = false; Pump(); }
    void Refresh()
    {
        var want = new List<Job>();
        foreach (var i in items)
        {
            var active = on && i.Chain.On.Contains(Tool.Dynamics) && i.Chain.CompressorActive;
            double? db = active ? null : 0;
            if (active)
            {
                var k = Key(i, i.Chain);
                if (cache.TryGetValue(k, out var v)) db = v; else want.Add(new Job(k, i, i.Chain, true));
            }
            if (db is double d && d != Trim.GetValueOrDefault(i.Id)) { Trim[i.Id] = d; engine?.SetTrim(i.Id, d); Changed?.Invoke(); }
        }
        if (on)
            foreach (var i in items.Where(i => i.Chosen))
                foreach (var m in Models.Compared.Where(m => m != DynamicsModel.Off && i.Chain.HasSettings(m)))
                {
                    var c = i.Chain.Copy(); c.Model = m; c.On.Add(Tool.Dynamics);
                    var k = Key(i, c);
                    if (!cache.ContainsKey(k) && !want.Any(j => j.Key == k)) want.Add(new Job(k, i, c, false));
                }
        queue = want.Where(j => j.Now).Concat(want.Where(j => !j.Now)).ToList();
        var busy = on && items.Any(i => i.Chain.On.Contains(Tool.Dynamics) && i.Chain.CompressorActive && !cache.ContainsKey(Key(i, i.Chain)));
        if (busy != Busy) { Busy = busy; Changed?.Invoke(); }
    }
    async void Pump()
    {
        if (running || debouncing || queue.Count == 0) return;
        var j = queue[0]; queue.RemoveAt(0); running = true;
        var task = Task.Run(() => { try { return Measure(j.Item, j.Chain); } catch (Exception) { return (double?)null; } });
        current = task;
        var db = await task;
        running = false; cache[j.Key] = db ?? 0;
        Refresh(); Pump();
    }
    static string Key(Item i, Chain chain)
    {
        var c = chain.Copy();
        if (c.Model != DynamicsModel.Curve) c.Curve = new();
        if (c.Model != DynamicsModel.Optical) c.Optical = new();
        if (c.Model != DynamicsModel.Color) c.Color = new();
        if (c.Model != DynamicsModel.Fet) c.Fet = new();
        var tools = string.Join(",", c.On.Order());
        c.On = new();
        return $"{i.Id}|{tools}|{Mark(i.Edits)}|{System.Text.Json.JsonSerializer.Serialize(c, Json.Options)}";
    }
    public static int Mark(IEnumerable<Edit> edits)
    {
        var h = new HashCode();
        foreach (var e in edits) { h.Add(e.Shape.Start); h.Add(e.Shape.End); h.Add(e.Shape.FadeIn); h.Add(e.Shape.FadeOut); h.Add(e.Shape.Depth); }
        return h.ToHashCode();
    }
    double? Measure(Item i, Chain chain)
    {
        shadow ??= AudioEngine.Create();
        if (shadow == null) return null;
        if (loaded?.Path != i.Path)
        {
            if (loaded is { } l) { shadow.Remove(l.Id); loaded = null; }
            loaded = (i.Path, shadow.Add(i.Path)); plain = null;
        }
        var id = loaded!.Value.Id;
        shadow.SetEdits(id, i.Edits);
        float[]? Measured(Chain c)
        {
            shadow.SetChain(id, c);
            var r = shadow.Render(id, i.Peaks, c);
            return r?.Up.Select((v, k) => Math.Max(v, r.Down[k])).ToArray();
        }
        var off = chain.Copy(); off.Model = DynamicsModel.Off;
        var key = $"{AudioEngine.Signature(off)}|{Mark(i.Edits)}";
        if (plain?.Key != key) plain = Measured(off) is { } p ? (key, p) : null;
        var with = Measured(chain);
        return plain is { } without && with != null ? Difference(without.Peaks, with) : null;
    }
    public static double Difference(float[] without, float[] with)
    {
        double a = 0, b = 0;
        for (var i = 0; i < Math.Min(without.Length, with.Length); i++)
            if (without[i] > 0.01f) { a += (double)without[i] * without[i]; b += (double)with[i] * with[i]; }
        return a > 0 && b > 0 ? Math.Clamp(10 * Math.Log10(a / b), -24, 24) : 0;
    }
    /// Al salir, en el hilo principal.
    public void Stop() { debounce++; queue.Clear(); on = false; if (current.Wait(3000)) { shadow?.Destroy(); shadow = null; } }
}
