// Panel de herramientas: procesos, presets y lo que se abre de cada una.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public sealed partial class ToolsPanel : DockPanel
{
    readonly DeskModel model;
    readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    Pane pane = new();
    string shape = "";
    bool showSections;
    bool percent;
    double normalize = 100;
    public ToolsPanel(DeskModel m) { model = m; Width = 360; Children.Add(scroll); }

    public void Refresh()
    {
        Background = Theme.Brush(Theme.Surface);
        var now = string.Join("|", model.Count == 0, model.Workspace, model.OpenTool, model.Chain.Model, model.SilenceTab, model.Layout, showSections, percent,
            model.OpenTool == Tool.Silence ? EditsShape() : "", model.OpenTool == Tool.Align && model.Workspace == Workspace.Voices ? AlignShape() : "",
            model.Chain.Curve.Points.Count);
        // Nada se rearma con una perilla o un deslizador agarrado.
        if (now != shape && !(Mouse.Captured is Visual v && IsAncestorOf(v))) { shape = now; Build(); }
        pane.Refresh();
    }

    void Build()
    {
        var at = scroll.VerticalOffset;
        pane = new Pane { Margin = new Thickness(12) };
        scroll.Content = pane;
        if (model.Count == 0) { pane.Add(Ui.Text("Primero agregá tus audios.", 13, true)); return; }
        pane.Note(() => "Se aplica a: " + model.Target, 12, false, true, Theme.GoldInk);
        pane.Add(pane.Segments([(Workspace.Classic, "Clásico"), (Workspace.Voices, "Voces")], () => model.Workspace, v => model.Workspace = v, "Procesos"));
        foreach (var tool in model.Workspace == Workspace.Classic ? ToolInfo.Classic : ToolInfo.Voices) Section(tool);
        if (model.Workspace == Workspace.Classic) General();
        scroll.ScrollToVerticalOffset(at);
    }

    void Section(Tool tool)
    {
        var open = model.OpenTool == tool;
        var head = new DockPanel { Margin = new Thickness(0, 6, 0, 0) };
        var check = pane.Check("", () => model.Chain.On.Contains(tool), _ => model.Toggle(tool), "Activar " + tool.Title());
        check.Margin = new Thickness(0, 0, 6, 0);
        DockPanel.SetDock(check, Dock.Left); head.Children.Add(check);
        if (ToolInfo.Removable.Contains(tool))
        {
            var hear = pane.Act(() => "Oír lo que quita", () => model.Hear(tool), () => model.HasAudio, () => model.Hearing == tool, tip: "Solo suena lo que esta herramienta saca");
            DockPanel.SetDock(hear, Dock.Right); head.Children.Add(pane.Take(hear));
        }
        var title = pane.Act(() => (open ? "▾  " : "▸  ") + tool.Title(), () => model.OpenTool = open ? null : tool, tip: tool.English());
        title.HorizontalContentAlignment = HorizontalAlignment.Left; title.FontWeight = FontWeights.SemiBold;
        head.Children.Add(pane.Take(title));
        pane.Add(head);
        if (!open) return;
        if (!model.Enough(tool)) pane.Add(Ui.Text("Elegí 2 canales o más", 13, false, true, Theme.GoldInk));
        switch (tool)
        {
            case Tool.Silence: Silence(); break;
            case Tool.Amplify: Amplify(); break;
            case Tool.Dynamics: Dynamics(); break;
            case Tool.Equalizer: Eq(); break;
            case Tool.Levels:
                Slide("Volumen medio", -30, -6, 0.5, "dB", c => c.Voices.Level, (c, v) => c.Voices.Level = v, () => model.Enough(tool));
                Slide("Emparejar frases", 0, 100, 1, "%", c => c.Voices.Ride, (c, v) => c.Voices.Ride = v);
                break;
            case Tool.Ess:
                Slide("Cuánto suaviza", 0, 100, 1, "%", c => c.Voices.Ess, (c, v) => c.Voices.Ess = v);
                Slide("Desde qué frecuencia", 3000, 12000, 100, "Hz", c => c.Voices.EssFrom, (c, v) => c.Voices.EssFrom = v);
                Summary(tool);
                break;
            case Tool.Pops: Slide("Cuánto baja", 0, 100, 1, "%", c => c.Voices.Pops, (c, v) => c.Voices.Pops = v); Summary(tool); break;
            case Tool.Declick:
                Slide("Sensibilidad", 1, 100, 1, "%", c => c.Voices.Declick, (c, v) => c.Voices.Declick = v);
                pane.Note(() => model.Results(tool) is { Count: > 0 } r ? $"Quitó {r.Sum(x => x.Clicks)} clics." : "");
                break;
            case Tool.Bleed:
                pane.Add(Ui.Text("Canal que se cuela", 12, true));
                pane.Add(pane.Choice(() => (model.BleedName == null ? new List<(int, string)> { (-1, "Elegí un canal") } : []).Concat(model.Tracks.Select(t => (t.Id, t.Name))).ToList(),
                    () => model.BleedName == null ? -1 : model.BleedFrom, model.SetBleed));
                Slide("Cuánto quita", 0, 100, 1, "%", c => c.Voices.Bleed, (c, v) => c.Voices.Bleed = v);
                pane.Note(() => model.Results(tool) is { Count: > 0 } r ? $"Bajó la filtración {r.Average(x => x.Removed).Text()} dB." : "");
                break;
            case Tool.Align: Align(); break;
        }
    }
    void Summary(Tool tool) => pane.Note(() => !model.Chosen.Any(t => t.Chain.On.Contains(tool)) ? ""
        : model.RemovedSummary(tool) is { } s ? s.Zones == 0 ? "No hizo falta bajar nada." : $"Bajó {s.Zones} zonas, hasta {s.Db.Text()} dB. Las marcas rojas en la onda muestran dónde." : "Calculando…");

    void Slide(string label, double lo, double hi, double step, string unit, Func<Chain, double> get, Action<Chain, double> set, Func<bool>? enabled = null) =>
        pane.Add(pane.Slider(label, lo, hi, step, unit, () => get(model.Chain), v => model.Tune(c => set(c, v), label), enabled));
    Knob Dial(string label, double lo, double hi, double step, string unit, Func<Chain, double> get, Action<Chain, double> set, double size = 48, bool log = false) =>
        pane.Knob(label, lo, hi, step, unit, get(new Chain()), () => get(model.Chain), v => model.Tune(c => set(c, v), label), size, log);

    // MARK: Volumen
    void Amplify()
    {
        Presets(() => model.Library.Amplify, c => c.Gain, (c, v) => c.Gain = v, Tool.Amplify);
        if (percent) pane.Add(pane.Slider("Amplification", 1, 400, 0.1, "%", () => Db.Lin(model.Chain.Gain) * 100, v => model.Tune(c => c.Gain = Db.Of(v / 100), "ganancia%")));
        else Slide("Amplification", -40, 20, 0.1, "dB", c => c.Gain, (c, v) => c.Gain = v);
        pane.Add(Ui.Text("Calculate Normalization Values", 12, true));
        var box = new TextBox { Width = 56, Text = normalize.Text(0) };
        box.TextChanged += (_, _) => { if (double.TryParse(box.Text, out var v)) normalize = Math.Clamp(v, 1, 100); };
        pane.Add(Ui.Wrap(Ui.Text("Peak Level").Margin(0, 0, 6, 0), box, Ui.Text("%").Margin(4, 0, 8, 0), Ui.Button("Calculate Now", () => model.Normalize(normalize))));
        var view = new CheckBox { Content = "View all settings in dB", IsChecked = !percent, Focusable = false };
        view.Click += (_, _) => { percent = view.IsChecked != true; model.Notify(); };
        pane.Add(view);
    }

    // MARK: Ecualizador
    static readonly string[] Hz = ["24K", "8K", "3.3K", "1.5K", "750", "375", "188", "94"];
    void Eq()
    {
        Presets(() => model.Library.Eq, c => c.Eq, (c, v) => c.Eq = v.Copy(), Tool.Equalizer);
        var row = new List<UIElement>();
        for (var i = 7; i >= 0; i--) { var k = i; row.Add(Fader(Hz[k], -15, 15, 0.1, 0, c => c.Eq.Bands[k], (c, v) => c.Eq.Bands[k] = v)); }
        row.Add(Fader("Master %", 0, 200, 1, 100, c => c.Eq.Master, (c, v) => c.Eq.Master = v));
        pane.Add(Ui.Columns([.. row]));
    }
    UIElement Fader(string label, double lo, double hi, double step, double initial, Func<Chain, double> get, Action<Chain, double> set)
    {
        var s = new Slider { Orientation = Orientation.Vertical, Minimum = lo, Maximum = hi, Height = 150, HorizontalAlignment = HorizontalAlignment.Center, IsMoveToPointEnabled = true, Focusable = false, ToolTip = label + ": doble clic vuelve al valor inicial" };
        var value = Ui.Text("", 10); value.HorizontalAlignment = HorizontalAlignment.Center;
        var name = Ui.Text(label, 10, true); name.HorizontalAlignment = HorizontalAlignment.Center;
        var busy = false;
        s.ValueChanged += (_, e) => { if (!busy) model.Tune(c => set(c, Math.Round(e.NewValue / step) * step), "eq" + label); };
        s.PreviewMouseDoubleClick += (_, e) => { model.Tune(c => set(c, initial), "eq" + label); e.Handled = true; };
        pane.OnRefresh(() => { busy = true; var v = get(model.Chain); s.Value = v; value.Text = v.Text(step >= 1 ? 0 : 1); busy = false; });
        return Ui.Column(value, s, name);
    }

    // MARK: Compresión
    void Dynamics()
    {
        pane.Add(Ui.Text("Comparar compresores", 13, false, true).Margin(0, 4, 0, 0));
        pane.Add(Ui.Text("Un clic y oís ese. Teclas 0 a 4.", 11, true));
        var row = new List<UIElement>();
        foreach (var m in Models.Compared)
        {
            var model_ = m;
            var b = pane.Act(() => m == DynamicsModel.Off ? "Sin\ncompresor" : $"{"-ABCD"[Array.IndexOf(Models.Compared, m)]}\n{m.Raw()}{(model.Chain.HasSettings(m) ? " •" : "")}",
                () => model.Compare(model_), on: () => (model.Chain.On.Contains(Tool.Dynamics) ? model.Chain.Model : DynamicsModel.Off) == model_);
            b.Padding = new Thickness(2); b.FontSize = 11; b.MinWidth = 0;
            row.Add(pane.Take(b));
        }
        pane.Add(Ui.Columns([.. row]));
        pane.Act(() => "Mismo volumen" + (model.Matcher.Busy ? " (calculando…)" : ""), () => model.MatchVolume = !model.MatchVolume, on: () => model.MatchVolume,
            tip: "Compensa solo la escucha, para que ningún compresor gane por sonar más fuerte");
        pane.Note(() => model.MatchVolume && model.CurrentTrack?.EngineId is int e
            ? $"{(model.Chain.On.Contains(Tool.Dynamics) ? model.Chain.Model.Title() : "Sin compresor")}: {model.Matcher.Trim.GetValueOrDefault(e).Text()} dB para comparar" : "", 11);
        pane.Note(() => model.ReductionNow is var r && r > 0.05 ? $"Reducción: {r.Text()} dB" : "Reducción: 0.0 dB", 12);
        switch (model.Chain.Model)
        {
            case DynamicsModel.Curve: Curve(); break;
            case DynamicsModel.Optical:
                Presets(() => model.Library.Optical, c => c.Optical, (c, v) => c.Optical = v with { }, Tool.Dynamics);
                pane.Add(Ui.Wrap(Dial("Ganancia", 0, 18, 0.5, " dB", c => c.Optical.Gain, (c, v) => c.Optical.Gain = v, 66),
                    Dial("Reducción", 0, 100, 1, "", c => c.Optical.Reduction, (c, v) => c.Optical.Reduction = v, 66)));
                pane.Add(pane.Segments([("2A", "2A"), ("3A", "3A")], () => model.Chain.Optical.Type, v => model.Tune(c => c.Optical.Type = v), "Tipo"));
                pane.Add(pane.Segments([(false, "Compress"), (true, "Limit")], () => model.Chain.Optical.Limit, v => model.Tune(c => c.Optical.Limit = v), "Modo"));
                break;
            case DynamicsModel.Color:
                Presets(() => model.Library.Color, c => c.Color, (c, v) => c.Color = v with { }, Tool.Dynamics);
                pane.Add(pane.Segments([("Cinta", "Cinta"), ("Válvula", "Válvula"), ("Transformador", "Transformador")], () => model.Chain.Color.Character, v => model.Tune(c => c.Color.Character = v), "Carácter"));
                pane.Add(Ui.Wrap(Dial("Umbral", -40, 0, 0.5, " dB", c => c.Color.Threshold, (c, v) => c.Color.Threshold = v, 56),
                    Dial("Saturación", 0, 100, 1, " %", c => c.Color.Saturation, (c, v) => c.Color.Saturation = v, 56),
                    Dial("Ganancia", 0, 18, 0.5, " dB", c => c.Color.Gain, (c, v) => c.Color.Gain = v, 56),
                    Dial("Ratio", 1, 12, 0.1, " : 1", c => c.Color.Ratio, (c, v) => c.Color.Ratio = v, 40, true),
                    Dial("Ataque", 0.5, 50, 0.5, " ms", c => c.Color.Attack, (c, v) => c.Color.Attack = v, 40, true),
                    Dial("Relajación", 20, 1500, 10, " ms", c => c.Color.Release, (c, v) => c.Color.Release = v, 40, true),
                    Dial("Mezcla", 0, 100, 1, " %", c => c.Color.Mix, (c, v) => c.Color.Mix = v, 40)));
                break;
            case DynamicsModel.Fet:
                Presets(() => model.Library.Fet, c => c.Fet, (c, v) => c.Fet = v with { }, Tool.Dynamics);
                pane.Add(pane.Segments(Fet.Ratios.Select(r => (r, r)).ToList(), () => model.Chain.Fet.Ratio, v => model.Tune(c => c.Fet.Ratio = v), "Ratio"));
                pane.Add(Ui.Wrap(Dial("Entrada", -30, 40, 0.5, " dB", c => c.Fet.Input, (c, v) => c.Fet.Input = v, 70),
                    Dial("Salida", -30, 40, 0.5, " dB", c => c.Fet.Output, (c, v) => c.Fet.Output = v, 70),
                    Dial("Ataque", 0, 100, 1, "", c => c.Fet.Attack, (c, v) => c.Fet.Attack = v, 42),
                    Dial("Relajación", 0, 100, 1, "", c => c.Fet.Release, (c, v) => c.Fet.Release = v, 42),
                    Dial("Mezcla", 0, 100, 1, " %", c => c.Fet.Mix, (c, v) => c.Fet.Mix = v, 42)));
                pane.Add(Ui.Text("Entrada empuja contra un umbral fijo y Salida compensa. En Ataque y Relajación, 100 es lo más rápido.", 11, true));
                break;
            default:
                pane.Add(Ui.Text("El audio pasa sin comprimir. Los ajustes de cada compresor quedan guardados.", 12, true));
                break;
        }
    }

    void Curve()
    {
        Presets(() => model.Library.Curve, c => c.Curve, (c, v) => c.Curve = v.Copy(), Tool.Dynamics);
        var graph = new CurveView(model);
        pane.OnRefresh(graph.InvalidateVisual);
        pane.Add(graph);
        pane.Add(Ui.Wrap(Ui.Button("Plana", () => model.Tune(c => c.Curve.Points = new CurveDynamics().Points), "Flat"),
            Ui.Button("Invertir", () => model.Tune(c => c.Curve.Points = new(c.Curve.Points.Select(p => new CurvePoint(p.Y, p.X)).OrderBy(p => p.X).DistinctBy(p => p.X))), "Invert"),
            pane.Check("Suavizar", () => model.Chain.Curve.Splines, v => model.Tune(c => c.Curve.Splines = v), "Splines")));
        Sections();
        Slide("Ganancia de salida", -40, 40, 0.1, "dB", c => c.Curve.OutGain, (c, v) => c.Curve.OutGain = v);
        Slide("Ataque", 0, 500, 0.1, "ms", c => c.Curve.Attack, (c, v) => c.Curve.Attack = v);
        Slide("Relajación", 0, 5000, 1, "ms", c => c.Curve.Release, (c, v) => c.Curve.Release = v);
        pane.Add(pane.Check("Canales unidos", () => model.Chain.Curve.Joint, v => model.Tune(c => c.Curve.Joint = v), "Joint channels"));
        var more = new CheckBox { Content = "Más ajustes (detector y filtros)", IsChecked = showSections, Focusable = false };
        more.Click += (_, _) => { showSections = more.IsChecked == true; model.Notify(); };
        pane.Add(more);
        if (!showSections) return;
        Slide("Ganancia de entrada", -40, 40, 0.1, "dB", c => c.Curve.InGain, (c, v) => c.Curve.InGain = v);
        Slide("Ataque del detector", 0, 500, 0.1, "ms", c => c.Curve.DetAttack, (c, v) => c.Curve.DetAttack = v);
        Slide("Relajación del detector", 0, 5000, 1, "ms", c => c.Curve.DetRelease, (c, v) => c.Curve.DetRelease = v);
        pane.Add(pane.Segments([(false, "Pico"), (true, "RMS")], () => model.Chain.Curve.Rms, v => model.Tune(c => c.Curve.Rms = v), "Detector"));
        Slide("Anticipación", 0, 30, 0.1, "ms", c => c.Curve.Lookahead, (c, v) => c.Curve.Lookahead = v);
        pane.Add(Ui.Text("La dinámica actúa solo dentro de estas frecuencias.", 11, true));
        Slide("Corte grave", 0, 24000, 10, "Hz", c => c.Curve.Low, (c, v) => c.Curve.Low = v);
        Slide("Corte agudo", 0, 24000, 10, "Hz", c => c.Curve.High, (c, v) => c.Curve.High = v);
    }
    /// Los tramos de la curva como ratio y umbral.
    void Sections()
    {
        var count = model.Chain.Curve.Points.Count;
        for (var j = count - 2; j >= 0; j--)
        {
            var id = j; var top = j == count - 2;
            (double Slope, double Ratio, double Threshold) Now()
            {
                var p = model.Chain.Curve.Points;
                if (id + 1 >= p.Count) return (1, 1, 0);
                var s = (p[id + 1].Y - p[id].Y) / Math.Max(0.01, p[id + 1].X - p[id].X);
                return (s, Math.Min(999, s < 0.999 ? 1 / Math.Max(s, 0.001) : s), top ? p[id].X : p[id + 1].X);
            }
            void Ratio(double r)
            {
                var p = model.Chain.Curve.Points.ToList(); var (slope, _, _) = Now(); var (a, b) = (p[id], p[id + 1]); var dx = b.X - a.X;
                r = Math.Clamp(r, 1, 999);
                if (top) p[id + 1] = new(b.X, Math.Clamp(a.Y + (slope > 1.001 ? dx * r : dx / r), -100, 0));
                else p[id] = new(a.X, Math.Clamp(b.Y - (slope < 0.999 ? dx / r : dx * r), -100, 0));
                model.Tune(c => c.Curve.Points = new(p));
            }
            void Threshold(double x)
            {
                var p = model.Chain.Curve.Points.ToList(); var k = top ? id : id + 1;
                if (k <= 0 || k >= p.Count - 1) return;
                var nx = Math.Clamp(x, p[k - 1].X + 0.5, p[k + 1].X - 0.5);
                p[k] = new(nx, Math.Clamp(p[k].Y + nx - p[k].X, -100, 0));
                model.Tune(c => c.Curve.Points = new(p));
            }
            TextBox Box(Func<double> get, Action<double> set)
            {
                var b = new TextBox { Width = 58, Margin = new Thickness(2, 0, 2, 0) };
                void Commit() { if (double.TryParse(b.Text.Replace(',', '.').Replace('−', '-'), System.Globalization.CultureInfo.InvariantCulture, out var v) && b.Text != get().Text(1)) set(v); }
                b.LostKeyboardFocus += (_, _) => Commit();
                b.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) Commit(); };
                pane.OnRefresh(() => { if (!b.IsKeyboardFocused) b.Text = get().Text(1); });
                return b;
            }
            var name = Ui.Text("", 11); name.Width = 64;
            pane.OnRefresh(() => name.Text = Now().Slope < 0.999 ? "Comprime" : Now().Slope > 1.001 ? "Expande" : "Plano");
            pane.Add(Ui.Row(name, Box(() => Now().Ratio, Ratio), Ui.Text(top ? ":1 sobre" : ":1 bajo", 11, true), Box(() => Now().Threshold, Threshold), Ui.Text("dB", 11, true)).Margin(0, 1, 0, 1));
        }
    }

    // MARK: Presets
    void Presets<T>(Func<List<Preset<T>>> list, Func<Chain, T> get, Action<Chain, T> set, Tool tool)
    {
        var button = new Button { Focusable = false, HorizontalAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 4, 0, 4), HorizontalContentAlignment = HorizontalAlignment.Left };
        string? Now() => list().FirstOrDefault(p => Equals(p.Value, get(model.Chain)))?.Name;
        button.Click += (_, _) =>
        {
            var now = Now();
            List<(string, Action?, bool)> items = list().Select(p => (Title: p.Name, Act: (Action?)(() => model.EditChain(c => { set(c, p.Value); c.On.Add(tool); })), p.Name == now)).ToList();
            items.Add(("-", null, false));
            items.Add(("Add (guardar lo actual)…", () =>
            {
                if (Ui.Ask("Nombre del preset")?.Trim() is not { Length: > 0 } n) return;
                var chain = model.Chain.Copy(); // copia: el preset no sigue a las perillas
                model.EditLibrary(_ => { list().RemoveAll(p => p.Name == n); list().Add(new(n, get(chain))); });
            }, false));
            items.Add(("Del (borrar el elegido)", now == null ? null : () => model.EditLibrary(_ => list().RemoveAll(p => p.Name == now)), false));
            var menu = Ui.Menu([.. items]); menu.PlacementTarget = button; menu.IsOpen = true;
        };
        pane.OnRefresh(() => button.Content = "Presets: " + (Now() ?? (tool == Tool.Dynamics && Equals(get(model.Chain), get(new Chain())) ? "Sin ajustes" : "A medida")) + "  ▾");
        pane.Add(button);
    }
    void General()
    {
        pane.Add(Ui.Text("Presets generales", 14, false, true).Margin(0, 16, 0, 0));
        pane.Add(Ui.Text("Guardan todas las herramientas juntas.", 11, true));
        Button? button = null;
        button = pane.Act(() => (model.Library.General.FirstOrDefault(p => p.Value.Equals(model.Chain))?.Name ?? "Elegir un preset general") + "  ▾", () =>
        {
            List<(string, Action?, bool)> items = model.Library.General.Select(p => (Title: p.Name, Act: (Action?)(() => model.EditChain(c => Assign(c, p.Value))), p.Value.Equals(model.Chain))).ToList();
            items.Add(("-", null, false));
            foreach (var p in model.Library.General) items.Add(($"Borrar «{p.Name}»", () => model.EditLibrary(l => l.General.RemoveAll(x => x.Name == p.Name)), false));
            var menu = Ui.Menu([.. items]); menu.PlacementTarget = button; menu.IsOpen = true;
        });
        pane.Act(() => "Guardar el flujo actual…", () =>
        {
            if (Ui.Ask("Nombre del preset general")?.Trim() is not { Length: > 0 } n) return;
            var chain = model.Chain.Copy();
            model.EditLibrary(l => { l.General.RemoveAll(p => p.Name == n); l.General.Add(new(n, chain)); });
        }, gold: true);
    }
    static void Assign(Chain to, Chain from)
    {
        var c = from.Copy();
        to.On = c.On; to.AutoSilence = false; to.Silence = c.Silence; to.Gain = c.Gain; to.Model = c.Model; to.Curve = c.Curve; to.Optical = c.Optical;
        to.Color = c.Color; to.Fet = c.Fet; to.Eq = c.Eq; to.Voices = c.Voices; to.Breath = c.Breath; // los presets traen perillas, no ediciones
    }
}
