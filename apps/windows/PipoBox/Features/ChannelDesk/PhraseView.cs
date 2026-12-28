// Frases de Alinear sobre la onda: guía arriba, bloques en el medio y el canal abajo.
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public sealed record PhraseLook(uint Color, string Name, bool Dashed = false)
{
    public static PhraseLook Of(Phrase q)
    {
        if (q.Muted) return new(Theme.Soft, "Silenciada");
        if (q.Pinned) return new(Theme.Soft, "No se mueve");
        if (q.Fill != null) return new(Theme.Proposal, "Relleno");
        if (q.Touched) return new(Theme.Proposal, "A mano");
        if (q.Approved) return new(Theme.Meter, "Revisada");
        return q.State switch
        {
            PhraseState.Doubt => new(Theme.GoldInk, "Dudosa", true),
            PhraseState.NoMatch => new(Theme.Alert, "No coincide", true),
            PhraseState.Missing => new(Theme.Alert, "Falta", true),
            PhraseState.Extra => new(Theme.Soft, "De más", true),
            PhraseState.Manual => new(Theme.Proposal, "A mano"),
            _ => new(Theme.Meter, "Acomodada")
        };
    }
}

public sealed class PhraseView : TimeCanvas
{
    enum Drag { None, Select, Move, StartEdge, EndEdge, Point }
    Drag drag;
    int phrase, point;
    double grab, anchor, pressX;
    public PhraseView(DeskModel m) : base(m) { Focusable = true; FocusVisualStyle = null; }
    double LaneTop => ActualHeight * 0.34;
    double LaneHeight => Math.Max(40, ActualHeight * 0.18);
    Rect Block(Phrase q) => new(new Point(XAt(q.At.Start), LaneTop), new Point(Math.Max(XAt(q.At.Start) + 2, XAt(q.At.End)), LaneTop + LaneHeight));

    void Wave(DrawingContext g, double top, double h, Rendered r, Peaks p, uint color, Func<double, double> source)
    {
        var mid = top + h / 2;
        var geo = new StreamGeometry();
        using (var c = geo.Open())
        {
            var upper = new List<Point>(); var lower = new List<Point>();
            for (var x = Left; x <= ActualWidth; x += 1)
            {
                double a = source(TimeAt(x)), b = source(TimeAt(x + 1));
                if (a < 0 || a > p.Duration) continue;
                upper.Add(new(x, mid - Math.Max(0.4, Peaks.Sample(r.Up, a * p.Rate, b * p.Rate) * h / 2)));
                lower.Add(new(x, mid + Math.Max(0.4, Peaks.Sample(r.Down, a * p.Rate, b * p.Rate) * h / 2)));
            }
            if (upper.Count < 2) return;
            c.BeginFigure(upper[0], true, true);
            c.PolyLineTo(upper, false, false);
            lower.Reverse();
            c.PolyLineTo(lower, false, false);
        }
        g.DrawGeometry(Theme.Brush(color, 0.85), null, geo);
    }

    protected override void OnRender(DrawingContext g)
    {
        double w = ActualWidth, h = ActualHeight;
        Rect(g, 0, 0, w, h, Theme.Brush(Theme.Well));
        if (model.CurrentTrack is not { } t) return;
        Rect(g, 0, 0, Left, h, Theme.Brush(Theme.Surface));
        Label(g, t.Name, 10, LaneTop + LaneHeight + 8, Theme.Ink, 12, true, Left - 16);
        var guide = model.ShownGuide(t);
        if (guide != null)
        {
            Label(g, "Guía: " + guide.Name, 10, 8, Theme.GoldInk, 12, true, Left - 16);
            var gr = model.Rendered(guide);
            Wave(g, 0, LaneTop - 4, new Rendered(guide.Peaks) { Up = gr.Up, Down = gr.Down }, guide.Peaks, Theme.Soft, x => x);
        }
        else Label(g, "Sin guía", 10, 8, Theme.Soft, 12);
        var r = model.Rendered(t);
        // La onda ya llega acomodada desde el motor.
        var top = LaneTop + LaneHeight + 4;
        Wave(g, top, h - top - 4, r, t.Peaks, model.Hex(t), x => x);
        if (model.Range is { } sel && sel.Track == t.Id) Rect(g, Math.Max(Left, XAt(sel.Span.Lo)), 0, Math.Max(1, XAt(sel.Span.Hi) - Math.Max(Left, XAt(sel.Span.Lo))), h, Theme.Brush(Theme.Gold, 0.18));
        g.PushClip(new RectangleGeometry(new Rect(Left, 0, WaveWidth, h)));
        if (t.Phrasing is { } p)
            foreach (var q in p.Sorted)
            {
                var box = Block(q);
                if (box.Right < Left || box.Left > w) continue;
                var look = PhraseLook.Of(q);
                var chosen = model.align.Pick?.Track == t.Id && model.align.Pick.Phrase == q.Id;
                g.DrawRoundedRectangle(Theme.Brush(look.Color, chosen ? 0.34 : 0.14), Theme.Pen(look.Color, chosen ? 2 : 1, 1, look.Dashed), box, 4, 4);
                if (box.Width > 26) Label(g, look.Name, box.Left + 4, box.Top + 2, look.Color, 10, true, box.Width - 6);
                foreach (var k in q.At.Points.Select((v, i) => (v, i)))
                {
                    var on = chosen && model.align.Pick!.Point == k.i;
                    g.DrawEllipse(Theme.Brush(on ? Theme.Gold : look.Color), null, new Point(XAt(k.v.Dst), box.Bottom - 10), on ? 6 : 4, on ? 6 : 4);
                }
            }
        g.Pop();
        var c = XAt(model.Time);
        if (c >= Left) g.DrawLine(Theme.Pen(Theme.Ink, 1.2), new Point(c, 0), new Point(c, h));
    }

    /// Imán: al ataque de la guía más cercano.
    double Snap(double t)
    {
        if (Ctrl || model.CurrentTrack is not { } track || model.ShownGuide(track) is not { } g) return t;
        var key = g.Path ?? g.Name;
        if (!model.align.Lines.TryGetValue(key, out var list)) model.align.Lines[key] = list = Events.Onsets(g.Peaks.Up, g.Peaks.Down, g.Peaks.Rate);
        var reach = 8 * model.SpanSeconds / WaveWidth;
        var near = list.Where(x => Math.Abs(x - t) <= reach).OrderBy(x => Math.Abs(x - t)).ToList();
        return near.Count > 0 ? near[0] : t;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        var at = e.GetPosition(this);
        if (at.X < Left || model.CurrentTrack is not { } t) return;
        var time = TimeAt(at.X); pressX = at.X; drag = Drag.None;
        var hit = t.Phrasing?.Sorted.FirstOrDefault(q => at.Y >= LaneTop && at.Y <= LaneTop + LaneHeight && at.X >= XAt(q.At.Start) - 4 && at.X <= Math.Max(XAt(q.At.End), XAt(q.At.Start) + 2) + 4);
        if (hit != null)
        {
            phrase = hit.Id;
            var box = Block(hit);
            var k = hit.At.Points.FindIndex(v => Math.Abs(XAt(v.Dst) - at.X) < 7 && Math.Abs(box.Bottom - 10 - at.Y) < 8);
            if (e.ClickCount == 2 && k < 0)
            {
                model.EditPhrases(t.Id, (p, d) => PhrasePlan.AddPoint(p, hit.Id, time, d));
                model.align.Pick = new(t.Id, hit.Id); model.Notify(); return;
            }
            model.align.Pick = new(t.Id, hit.Id, k >= 0 ? k : null);
            model.NewStep();
            if (k >= 0) { drag = Drag.Point; point = k; }
            else if (Math.Abs(at.X - box.Left) < 5) drag = Drag.StartEdge;
            else if (Math.Abs(at.X - box.Right) < 5) drag = Drag.EndEdge;
            else { drag = Drag.Move; grab = time - hit.At.Start; }
            model.Notify();
        }
        else { drag = Drag.Select; anchor = time; }
        CaptureMouse();
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        var at = e.GetPosition(this);
        if (!IsMouseCaptured || model.CurrentTrack is not { } t || Math.Abs(at.X - pressX) < 3) return;
        var time = Math.Max(0, TimeAt(at.X));
        var key = $"frase{drag}{phrase}";
        switch (drag)
        {
            case Drag.Select: model.Range = new(t.Id, PipoBox.Span.Of(anchor, time)); break;
            case Drag.Move:
                if (t.Phrasing?.Phrases.Find(x => x.Id == phrase) is { } q) model.MovePhrase(new(t.Id, phrase), Snap(time - grab) - q.At.Start, Shift, key);
                break;
            case Drag.StartEdge or Drag.EndEdge:
                var end = drag == Drag.EndEdge;
                model.EditPhrases(t.Id, (p, d) => PhrasePlan.Stretch(p, phrase, end, Snap(time), d), key);
                break;
            case Drag.Point: model.EditPhrases(t.Id, (p, _) => PhrasePlan.MovePoint(p, phrase, point, Snap(time)), key); break;
        }
    }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (!IsMouseCaptured) return;
        ReleaseMouseCapture();
        if (drag == Drag.Select && Math.Abs(e.GetPosition(this).X - pressX) < 3) { model.Range = null; model.align.Pick = null; model.Seek(TimeAt(pressX)); model.Notify(); }
        drag = Drag.None;
    }
    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        e.Handled = true;
        if (!TimeWheel(e.Delta, e.GetPosition(this).X)) model.SetOffset(model.Offset - e.Delta / 120.0 * model.SpanSeconds / 12);
    }
}
