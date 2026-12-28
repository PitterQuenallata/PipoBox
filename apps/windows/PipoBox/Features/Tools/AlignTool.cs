// Alinear tiempos: analizar, revisar, rellenar y guías.
using System.Windows;
using System.Windows.Controls;

namespace PipoBox;

public sealed partial class ToolsPanel
{
    string AlignShape()
    {
        var a = model.align;
        return $"{a.Review},{a.Pick},{a.Job != null},{a.Candidates?.Count ?? -1},{a.Searching},{a.Listening},{a.Suggestion?.Count ?? -1},{model.PickedPhrase},{string.Join(",", model.Groups.Select(g => g.Name))},{model.Tracks.Count},{model.Layout}";
    }

    void Align()
    {
        var a = model.align;
        Slide("Cuánto corrige", 0, 100, 1, "%", c => c.Voices.Align, (c, v) => c.Voices.Align = v);
        Slide("Estirar como máximo", 1, 2, 0.05, "veces", c => c.Voices.AlignStretch, (c, v) => c.Voices.AlignStretch = v);
        Slide("Buscar hasta", 200, 2000, 50, "ms", c => c.Voices.AlignSearch, (c, v) => c.Voices.AlignSearch = v);
        Slide("Exigencia", 0, 100, 5, "%", c => c.Voices.AlignStrict, (c, v) => c.Voices.AlignStrict = v);
        pane.Note(() => model.align.Job is { } j ? $"Analizando {Math.Min(j.Done + 1, j.Total)} de {j.Total}" : "");
        if (a.Job != null) pane.Act(() => "Cancelar", model.CancelAnalysis);
        else pane.Act(() => "Analizar y acomodar", () => model.AnalyzeAlign(), () => model.Alignable.Count > 0, gold: true);
        pane.Note(() => model.align.Summary ?? "", 12, false, true);
        pane.Note(() => model.GuideChanged ? "Cambió la guía: conviene analizar de nuevo." : "", 11, false, false, Theme.Alert);
        pane.Act(() => $"Revisar ({model.ReviewCount})", model.StartReview, () => model.ReviewCount > 0 && model.align.Job == null, gold: true,
            tip: "Recorre una por una lo dudoso, lo que no coincide y lo que falta (N y Shift+N)");
        pane.Add(pane.Check("Revisar también las menores", () => model.align.AllItems, v => { model.align.AllItems = v; model.Notify(); }));
        pane.Add(pane.Segments([(Monitor.Mix, "Mezcla"), (Monitor.Channel, "Canal"), (Monitor.Sides, "Guía izq. / canal der."), (Monitor.Centre, "Guía y canal al centro")],
            () => model.align.Monitor, model.ListenTo, "Escucha"));
        if (a.Review is { } review) ReviewCard(review);
        else if (a.Pick is { } pick && model.PickedPhrase is { } phrase) PhraseCard(pick, phrase);
        foreach (var t in model.Chosen.Where(t => t.Phrasing != null))
            pane.Act(() => $"{t.Name}: {model.AlignSummary([t])}", () => { model.Selected = [t.Id]; model.Layout = DeskLayout.One; });
        if (model.Layout == DeskLayout.All) pane.Act(() => "Ver las frases sobre la onda", () => model.Show(DeskLayout.One));
        Guides();
    }

    void ReviewCard(PhrasePick pick)
    {
        if (model.PhraseOf(pick) is not { } q) return;
        var look = PhraseLook.Of(q);
        pane.Add(Ui.Text($"{model.Tracks.Find(t => t.Id == pick.Track)?.Name} · {look.Name} · {q.At.Start.Clock()}", 13, false, true, look.Color).Margin(0, 10, 0, 2));
        if (q.State == PhraseState.Missing)
        {
            pane.Add(Ui.Text("La guía canta esta parte y el canal no.", 12, true));
            pane.Add(Ui.Wrap(Ui.Button("Buscar con qué rellenar", () => _ = model.FindFill(pick), null, true), Ui.Button("Dejar así", () => model.Decide(Verdict.Good))));
            if (model.align.Searching) pane.Add(Ui.Text("Buscando…", 12, true));
            if (model.align.Candidates is { } list)
            {
                if (list.Count == 0) pane.Add(Ui.Text("No se encontró nada parecido.", 12, true));
                foreach (var c in list)
                {
                    var from = c.Same ? "La misma voz" : model.Tracks.Find(t => t.Id == c.Track)?.Name ?? "";
                    pane.Add(Ui.Wrap(Ui.Text($"{from} · {c.Span.Lo.Clock()} · {(c.Score * 100).Text(0)} %", 11).Margin(0, 0, 6, 0),
                        Ui.Button("Oír", () => model.TryFill(c), on: model.align.Listening == c.Id), Ui.Button("Usar", () => model.ChooseFill(c), null, true)));
                }
                pane.Add(Ui.Button("Cerrar", model.CloseFill));
            }
        }
        else pane.Add(Ui.Wrap(Ui.Button("Está bien", () => model.Decide(Verdict.Good), null, true), Ui.Button("Dejar el original", () => model.Decide(Verdict.Original)),
            Ui.Button("Usar la propuesta", () => model.Decide(Verdict.Proposal)), Ui.Button("La muevo yo", () => model.Decide(Verdict.Move)), Ui.Button("Silenciar", () => model.Decide(Verdict.Mute))));
        pane.Add(Ui.Wrap(Ui.Button("◂ Anterior (Shift+N)", () => model.ReviewStep(-1)), Ui.Button("Siguiente (N) ▸", () => model.ReviewStep(1)), Ui.Button("Terminar (Esc)", model.EndReview)));
    }

    void PhraseCard(PhrasePick pick, Phrase phrase)
    {
        var look = PhraseLook.Of(phrase);
        pane.Add(Ui.Text($"Frase: {look.Name} · {phrase.At.Start.Clock()} a {phrase.At.End.Clock()}", 13, false, true, look.Color).Margin(0, 10, 0, 2));
        pane.Add(Ui.Wrap(Ui.Button("Volver al original", () => model.KeepOriginal(pick)), Ui.Button("Usar la propuesta", () => model.RestoreProposed(pick)),
            Ui.Button("Reintentar", () => _ = model.Retry(pick)), Ui.Button(phrase.Muted ? "Volver a oír" : "Silenciar", () => model.ToggleMute(pick)),
            phrase.Own ? Ui.Button("Unir con la siguiente", () => model.JoinNext(pick)) : null,
            phrase.Own ? Ui.Button("Dividir en el cursor (B)", model.SplitAtCursor) : null,
            phrase.State == PhraseState.Missing && phrase.Fill == null ? Ui.Button("Rellenar…", () => { model.align.Review = pick; _ = model.FindFill(pick); }) : null));
        if (phrase.Own)
        {
            var pin = new CheckBox { Content = "No mover nunca", IsChecked = phrase.Pinned, Focusable = false };
            pin.Click += (_, _) => model.TogglePin(pick);
            pane.Add(pin);
        }
        if (phrase.Fill != null)
        {
            void F(string label, double lo, double hi, double step, string unit, Func<Fill, double> get, Action<Fill, double> set) =>
                pane.Add(pane.Slider(label, lo, hi, step, unit, () => model.PickedPhrase?.Fill is { } f ? get(f) : 0, v => model.EditFill(pick, f => set(f, v), "relleno" + label)));
            F("Volumen del relleno", -18, 6, 0.5, "dB", f => f.Gain, (f, v) => f.Gain = v);
            F("Corrimiento", -60, 60, 1, "ms", f => f.Shift, (f, v) => f.Shift = v);
            F("Fundido de entrada", 0, 300, 5, "ms", f => f.FadeIn, (f, v) => f.FadeIn = v);
            F("Fundido de salida", 0, 300, 5, "ms", f => f.FadeOut, (f, v) => f.FadeOut = v);
        }
        pane.Add(Ui.Text("Arrastrar mueve (Ctrl sin imán, Shift empuja); doble clic agrega un punto; Alt ← → corre 5 ms.", 11, true));
    }

    void Guides()
    {
        pane.Add(Ui.Text("Guía general", 12, false, true).Margin(0, 10, 0, 0));
        pane.Add(pane.Choice(() => (model.HasGuide ? new List<(int, string)>() : [(-1, "Elegí una guía")]).Concat(model.Tracks.Select(t => (t.Id, t.Name))).ToList(),
            () => model.HasGuide ? model.Guide : -1, id => { if (id >= 0) model.SetGuide(id); }));
        pane.Add(Ui.Text("Guía de cada grupo", 12, false, true));
        foreach (var g in model.Groups)
        {
            pane.Add(Ui.Text(g.Name, 11, false, false, g.Hex));
            var id = g.Id;
            pane.Add(pane.Choice(() => new List<(int, string)> { (-1, "La general") }.Concat(model.Tracks.Where(t => t.Group == id).Select(t => (t.Id, t.Name))).ToList(),
                () => model.Group(id)?.Guide ?? -1, v => model.SetGroupGuides(new() { [id] = v < 0 ? null : v })));
        }
        pane.Act(() => model.align.Suggesting ? "Buscando…" : "Sugerir guías", () => _ = model.SuggestGuides(), () => !model.align.Suggesting, tip: "De cada grupo, la voz que más coincide con la mayoría. Solo propone");
        if (model.align.Suggestion is { } s)
        {
            pane.Add(Ui.Text("Sugerencia", 11, false, true, Theme.GoldInk));
            foreach (var g in model.Groups.Where(g => s.ContainsKey(g.Id)))
                pane.Add(Ui.Text($"{g.Name}: {model.Tracks.Find(t => t.Id == s[g.Id])?.Name}", 12));
            pane.Add(Ui.Wrap(Ui.Button("Usar estas", () => { model.SetGroupGuides(s.ToDictionary(x => x.Key, x => (int?)x.Value)); model.align.Suggestion = null; model.Notify(); }, null, true),
                Ui.Button("No", () => { model.align.Suggestion = null; model.Notify(); })));
        }
        pane.Add(pane.Check("Alinear las guías entre sí", () => model.AlignGuides, model.SetAlignGuides));
    }
}
