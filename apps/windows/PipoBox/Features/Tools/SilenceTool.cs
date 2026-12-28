// Silencio: silenciar una selección, silencios y respiraciones por análisis, y la lista de ediciones.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace PipoBox;

public sealed partial class ToolsPanel
{
    string EditsShape() => model.EditTrack is { } t
        ? $"{t.Id},{model.EditFilter},{string.Join(";", model.Listed(t).Select(e => $"{e.Id},{e.On},{e.Touched},{e.Kind},{e.Shape.Start},{e.Shape.End}"))},{string.Join(",", model.ChosenEdits)},{model.Range}"
        : "";

    void Silence()
    {
        if (model.Range is { } sel)
        {
            var n = model.Selected.Count;
            pane.Add(Ui.Text($"{sel.Span.Lo.Clock()} a {sel.Span.Hi.Clock()}", 12, false, true).Margin(0, 6, 0, 0));
            pane.Add(Ui.Wrap(Ui.Button("Silenciar", () => model.SilenceRange([sel.Track]), "Suprimir", true),
                n > 1 ? Ui.Button($"En los {n} elegidos", () => model.SilenceRange(model.Selected)) : null));
        }
        pane.Add(pane.Segments([(SilenceTab.Silences, "Silencios"), (SilenceTab.Breaths, "Respiraciones")], () => model.SilenceTab, v => model.SilenceTab = v));
        if (model.SilenceTab == SilenceTab.Silences)
        {
            pane.Add(Ui.Text("Ajuste rápido", 11, true));
            pane.Add(pane.Segments(SilenceRule.Quick.Select(q => (q.Name, q.Name)).ToList(),
                () => SilenceRule.Quick.FirstOrDefault(q => model.Chain.Silence.Matches(q.Rule)).Name ?? "",
                name => model.Tune(c => c.Silence.Apply(SilenceRule.Quick.First(q => q.Name == name).Rule))));
            Presets(() => model.Library.Silence, c => c.Silence, (c, v) => c.Silence = v with { }, Tool.Silence);
            pane.Add(Ui.Wrap(Dial("Umbral", -80, 0, 1, " dB", c => c.Silence.Below, (c, v) => c.Silence.Below = v, 56),
                Dial("Duración mínima", 10, 5000, 10, " ms", c => c.Silence.LongerThan, (c, v) => c.Silence.LongerThan = v, 56, true),
                Dial("Profundidad", -80, 0, 1, " dB", c => c.Silence.Depth, (c, v) => c.Silence.Depth = v, 56),
                Dial("Fundido de entrada", 0, 500, 1, " ms", c => c.Silence.FadeIn, (c, v) => c.Silence.FadeIn = v, 40),
                Dial("Fundido de salida", 0, 500, 1, " ms", c => c.Silence.FadeOut, (c, v) => c.Silence.FadeOut = v, 40),
                Dial("Margen antes", 0, 500, 5, " ms", c => c.Silence.Before, (c, v) => c.Silence.Before = v, 40),
                Dial("Margen después", 0, 500, 5, " ms", c => c.Silence.After, (c, v) => c.Silence.After = v, 40)));
        }
        else
        {
            pane.Add(Ui.Text("Ajuste rápido", 11, true));
            pane.Add(pane.Segments(BreathRule.Quick.Select(q => (q.Name, q.Name)).ToList(),
                () => BreathRule.Quick.FirstOrDefault(q => model.Chain.Breath.Matches(q.Rule)).Name ?? "",
                name => model.Tune(c => c.Breath.Apply(BreathRule.Quick.First(q => q.Name == name).Rule))));
            Presets(() => model.Library.Breath, c => c.Breath, (c, v) => c.Breath = v with { }, Tool.Silence);
            pane.Add(Ui.Wrap(Dial("Sensibilidad", 0, 100, 1, " %", c => c.Breath.Sensitivity, (c, v) => c.Breath.Sensitivity = v, 46),
                Dial("Duración mínima", 60, 1500, 10, " ms", c => c.Breath.MinLength, (c, v) => c.Breath.MinLength = v, 46, true),
                Dial("Duración máxima", 60, 1500, 10, " ms", c => c.Breath.MaxLength, (c, v) => c.Breath.MaxLength = v, 46, true),
                Dial("Profundidad", -80, 0, 1, " dB", c => c.Breath.Depth, (c, v) => c.Breath.Depth = v, 46),
                Dial("Nivel mínimo", -80, 0, 1, " dB", c => c.Breath.MinLevel, (c, v) => c.Breath.MinLevel = v, 46),
                Dial("Nivel máximo", -80, 0, 1, " dB", c => c.Breath.MaxLevel, (c, v) => c.Breath.MaxLevel = v, 46),
                Dial("Fundido de entrada", 0, 500, 1, " ms", c => c.Breath.FadeIn, (c, v) => c.Breath.FadeIn = v, 40),
                Dial("Fundido de salida", 0, 500, 1, " ms", c => c.Breath.FadeOut, (c, v) => c.Breath.FadeOut = v, 40),
                Dial("Margen antes", -200, 200, 5, " ms", c => c.Breath.Before, (c, v) => c.Breath.Before = v, 40),
                Dial("Margen después", -200, 200, 5, " ms", c => c.Breath.After, (c, v) => c.Breath.After = v, 40)));
        }
        var kind = model.TabKind;
        pane.Note(() => model.Analysis is { } a ? $"Analizando, {a.Done} de {a.Total}" : "");
        pane.Act(() => "Analizar", () => model.Analyze(kind), () => model.Analysis == null, gold: true);
        pane.Act(() =>
        {
            var p = model.Plan(kind);
            return p.Channels == 0 ? "Aplicado" : p.New == 0 && p.Replaced > 0 ? $"Aplicar: quitar {p.Replaced}" : $"Aplicar {p.New}";
        }, () => model.Apply(kind), () => model.Plan(kind) is var p && p.Channels > 0 && p.New + p.Replaced > 0, gold: true);
        pane.Add(pane.Check("Oír propuesta", () => model.Audition, v => model.Audition = v));
        pane.Note(() => model.Stale ? "Cambió el audio: analizá de nuevo." : model.Analyzed.ContainsKey(EditKind.Breath) && kind == EditKind.Breath && model.FoundNone && model.Analysis == null ? "No se encontraron respiraciones." : "", 11);
        EditList();
    }

    void EditList()
    {
        if (model.EditTrack is not { } t) return;
        pane.Add(Ui.Text("Ediciones", 14, false, true).Margin(0, 14, 0, 2));
        if (model.Selected.Count > 1)
            pane.Add(Ui.Wrap([.. model.Chosen.Select(x => (UIElement)Ui.Button(x.Name, () => { model.FocusTrack = x.Id; model.ChosenEdits = []; model.Notify(); }, on: x.Id == t.Id))]));
        pane.Add(pane.Segments(new List<(EditKind?, string)> { (null, "Todas") }.Concat(Enum.GetValues<EditKind>().Select(k => ((EditKind?)k, k.Plural()))).ToList(),
            () => model.EditFilter, v => model.EditFilter = v));
        var list = new ListBox { MaxHeight = 220, SelectionMode = SelectionMode.Extended, Focusable = false };
        foreach (var e in model.Listed(t))
        {
            var row = new DockPanel();
            var active = new CheckBox { IsChecked = e.On, ToolTip = "Activa", MinWidth = 0, Focusable = false };
            active.Click += (_, _) => model.ToggleEdits([e.Id]);
            row.Children.Add(active);
            row.Children.Add(Ui.Text($"{e.Kind.Title()}{(e.Touched ? " ✎" : "")}   {e.Shape.Start.Clock()} · {((e.Shape.End - e.Shape.Start) * 1000).Text(0)} ms · {e.Shape.Depth.Text(0)} dB", 11));
            var item = new ListBoxItem { Content = row, Padding = new Thickness(4, 1, 4, 1), IsSelected = model.ChosenEdits.Contains(e.Id), Focusable = false };
            item.PreviewMouseLeftButtonDown += (_, a) =>
            {
                if (a.OriginalSource is DependencyObject d && Inside<CheckBox>(d)) return;
                model.Choose(e.Id, t.Id, Keyboard.Modifiers.HasFlag(ModifierKeys.Control), Keyboard.Modifiers.HasFlag(ModifierKeys.Shift));
                model.ShowEdit(e); a.Handled = true;
                if (a.ClickCount == 2) model.AuditEdit(e);
            };
            list.Items.Add(item);
        }
        pane.Add(list);
        var targets = model.EditTargets;
        Button? delete = null;
        delete = Ui.Button("Borrar por tipo ▾", () =>
        {
            var items = Enum.GetValues<EditKind>().Select(k =>
            {
                var n = model.Tracks.Where(x => targets.Contains(x.Id)).Sum(x => x.Edits.Count(e => e.Kind == k));
                return ($"Borrar {k.Plural().ToLower()} ({n}){(targets.Count > 1 ? $" en {targets.Count} canales" : "")}", n == 0 ? null : (Action?)(() => model.DeleteKind(k)), false);
            }).ToArray();
            var menu = Ui.Menu(items); menu.PlacementTarget = delete; menu.IsOpen = true;
        });
        pane.Add(delete);
        var picked = model.Picked;
        if (picked.Count == 0) return;
        var first = picked[0]; var ids = picked.Select(e => e.Id).ToHashSet();
        Knob Edit(string label, double lo, double hi, string unit, Func<Shape, double> get, Action<Shape, double> set)
        {
            var k = pane.Knob(label, lo, hi, 1, unit, get(first.Origin ?? first.Shape), () => model.Picked.Count > 0 ? get(model.Picked[0].Shape) : 0,
                v => model.Reshape(ids, s => set(s, v), label), 40);
            return k;
        }
        TextBox Time(Func<Shape, double> get, Action<Shape, double> set)
        {
            var b = new TextBox { Width = 90, Margin = new Thickness(2, 0, 6, 0) };
            void Commit() { if (double.TryParse(b.Text.Replace(',', '.'), System.Globalization.CultureInfo.InvariantCulture, out var v) && model.Picked.Count > 0 && b.Text != get(model.Picked[0].Shape).Text(3)) model.Reshape(ids, s => set(s, v)); }
            b.LostKeyboardFocus += (_, _) => Commit();
            b.KeyDown += (_, e) => { if (e.Key == Key.Enter) Commit(); };
            pane.OnRefresh(() => { if (!b.IsKeyboardFocused && model.Picked.Count > 0) b.Text = get(model.Picked[0].Shape).Text(3); });
            return b;
        }
        if (picked.Count == 1)
            pane.Add(Ui.Wrap(Ui.Text("Inicio", 11, true), Time(s => s.Start, (s, v) => s.Start = v), Ui.Text("Fin", 11, true), Time(s => s.End, (s, v) => s.End = v), Ui.Text("s", 11, true)));
        pane.Add(Ui.Wrap(Edit("Fundido de entrada", 0, 500, " ms", s => s.FadeIn, (s, v) => s.FadeIn = v),
            Edit("Fundido de salida", 0, 500, " ms", s => s.FadeOut, (s, v) => s.FadeOut = v),
            Edit("Profundidad", -80, 0, " dB", s => s.Depth, (s, v) => s.Depth = v)));
        pane.Add(Ui.Wrap(Ui.Button("Oír antes y después", () => model.AuditEdit(first)),
            Ui.Button("Activar o desactivar", () => model.ToggleEdits(ids)),
            Ui.Button("Restaurar", () => model.RestoreEdits(ids)),
            Ui.Button("Pasar a manual", () => model.MakeManual(ids)),
            Ui.Button("Borrar", () => model.DeleteEdits(ids)),
            Ui.Button("Copiar a todas las de este tipo", () => model.CopyToKind(first), "Fundidos y profundidad a todas las de tipo " + first.Kind.Title().ToLower())));
    }
    static bool Inside<T>(DependencyObject d)
    {
        for (var x = d; x != null; x = System.Windows.Media.VisualTreeHelper.GetParent(x)) if (x is T) return true;
        return false;
    }
}
