// Regla de tiempo y vista general.
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

/// Clic mueve el cursor, arrastrar acerca a ese tramo, doble clic muestra todo.
public sealed class Ruler : TimeCanvas
{
    double? from, to;
    public Ruler(DeskModel m) : base(m) { Height = 24; Cursor = Cursors.Hand; }
    protected override void OnRender(DrawingContext g)
    {
        double w = ActualWidth, h = ActualHeight;
        Rect(g, 0, 0, w, h, Theme.Brush(Theme.Surface));
        Label(g, model.Time.Clock(), 10, 4, Theme.GoldInk, 13, true);
        if (model.Count == 0) return;
        var step = TimeMap.Step(model.SpanSeconds, WaveWidth);
        for (var t = Math.Ceiling(model.Offset / step) * step; t <= model.Offset + model.SpanSeconds; t += step)
        {
            var x = XAt(t);
            g.DrawLine(Theme.Pen(Theme.Soft, 1, 0.5), new Point(x, h - 8), new Point(x, h));
            Label(g, TimeMap.Label(t, step), x + 3, 4, Theme.Soft, 10);
        }
        if (from is double a && to is double b) Rect(g, Math.Min(a, b), 0, Math.Abs(b - a), h, Theme.Brush(Theme.Gold, 0.35));
        var c = XAt(model.Time);
        if (c >= Left) g.DrawLine(Theme.Pen(Theme.Ink, 1), new Point(c, 0), new Point(c, h));
    }
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var x = e.GetPosition(this).X;
        if (x < Left || model.Count == 0) return;
        if (e.ClickCount == 2) { model.ShowAll(); return; }
        from = to = x; CaptureMouse();
    }
    protected override void OnMouseMove(MouseEventArgs e) { if (IsMouseCaptured) { to = Math.Max(Left, e.GetPosition(this).X); InvalidateVisual(); } }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (!IsMouseCaptured) return;
        ReleaseMouseCapture();
        if (from is double a && to is double b) { if (Math.Abs(b - a) < 4) model.Seek(TimeAt(a)); else model.Go(Span.Of(TimeAt(a), TimeAt(b)), 0); }
        from = to = null; InvalidateVisual();
    }
    protected override void OnMouseWheel(MouseWheelEventArgs e) { if (!TimeWheel(e.Delta, e.GetPosition(this).X)) model.SetOffset(model.Offset - e.Delta / 120.0 * model.SpanSeconds / 12); e.Handled = true; }
}

/// Toda la sesión del canal elegido y la ventana a la vista.
public sealed class Overview : TimeCanvas
{
    ImageSource? image;
    (object?, int, bool) key;
    double grab;
    public Overview(DeskModel m) : base(m) { Height = 30; Cursor = Cursors.Hand; }
    protected override void OnRender(DrawingContext g)
    {
        double w = ActualWidth, h = ActualHeight;
        Rect(g, 0, 0, w, h, Theme.Brush(Theme.Surface));
        if (model.CurrentTrack is not { } t || WaveWidth < 2) return;
        Label(g, "Vista general", 10, 7, Theme.Soft, 10);
        var now = (model.Rendered(t) as object, (int)WaveWidth, Theme.Dark);
        if (now != key || image == null)
        {
            key = now;
            var r = model.Rendered(t); var rate = t.Peaks.Rate;
            image = WavePaint.Wave((int)WaveWidth, (int)h, new Span(0, model.Duration), t.Peaks.Duration,
                (a, b) => (-Peaks.Sample(r.Down, a * rate, b * rate), Peaks.Sample(r.Up, a * rate, b * rate), 0), null, Theme.Soft, 0.8, 1, null, Theme.Well);
        }
        g.DrawImage(image, new Rect(Left, 0, WaveWidth, h));
        double x = Left + model.Offset / model.Duration * WaveWidth, ww = Math.Min(WaveWidth, model.SpanSeconds / model.Duration * WaveWidth);
        Rect(g, x, 0.5, Math.Max(3, ww), h - 1, Theme.Brush(Theme.Gold, 0.14), Theme.Pen(Theme.GoldInk));
        var c = Left + model.Time / model.Duration * WaveWidth;
        g.DrawLine(Theme.Pen(Theme.Ink), new Point(c, 0), new Point(c, h));
    }
    double Time(double x) => (x - Left) / WaveWidth * model.Duration;
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var x = e.GetPosition(this).X;
        if (x < Left || model.Count == 0) return;
        var t = Time(x);
        grab = model.Visible.Contains(t) ? t - model.Offset : model.SpanSeconds / 2;
        model.SetOffset(t - grab); CaptureMouse();
    }
    protected override void OnMouseMove(MouseEventArgs e) { if (IsMouseCaptured) model.SetOffset(Time(e.GetPosition(this).X) - grab); }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => ReleaseMouseCapture();
    protected override void OnMouseWheel(MouseWheelEventArgs e) { if (!TimeWheel(e.Delta, e.GetPosition(this).X)) model.SetOffset(model.Offset - e.Delta / 120.0 * model.SpanSeconds / 12); e.Handled = true; }
}
