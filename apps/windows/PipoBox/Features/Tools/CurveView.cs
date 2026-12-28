// Gráfico de la curva de compresión: arrastrar puntos, doble clic agrega, clic derecho quita.
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public sealed class CurveView : FrameworkElement
{
    readonly DeskModel model;
    int grabbed = -1;
    public CurveView(DeskModel m) { model = m; Width = 250; Height = 250; Margin = new Thickness(0, 4, 26, 16); HorizontalAlignment = HorizontalAlignment.Left; }
    Point At(double x, double y) => new((x + 100) / 100 * ActualWidth, -y / 100 * ActualHeight);
    (double X, double Y) Value(Point p) => (Math.Clamp(Math.Round((p.X / ActualWidth * 100 - 100) * 10) / 10, -100, 0), Math.Clamp(Math.Round(-p.Y / ActualHeight * 1000) / 10, -100, 0));
    protected override void OnRender(DrawingContext g)
    {
        double w = ActualWidth, h = ActualHeight;
        g.DrawRoundedRectangle(Theme.Brush(Theme.Well), null, new Rect(0, 0, w, h), 8, 8);
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        for (var d = -90; d <= -10; d += 10)
        {
            g.DrawLine(Theme.Pen(Theme.Soft, 1, 0.15), At(d, -100), At(d, 0));
            g.DrawLine(Theme.Pen(Theme.Soft, 1, 0.15), At(-100, d), At(0, d));
        }
        foreach (var d in new[] { -80, -60, -40, -20, 0 })
        {
            var t = new FormattedText(d.ToString(), System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Theme.Font, 9, Theme.Brush(Theme.Soft), dpi);
            g.DrawText(t, new Point(w + 4, -d / 100.0 * h - 6));
            g.DrawText(t, new Point((d + 100) / 100.0 * w - t.Width / 2, h + 2));
        }
        g.DrawLine(Theme.Pen(Theme.Soft, 1, 0.4, true), At(-100, -100), At(0, 0));
        var x = Enumerable.Range(0, 201).Select(i => -100 + i * 0.5).ToArray();
        var y = model.Engine != null ? AudioEngine.DynamicsCurve(model.Chain, x) : x;
        var geo = new StreamGeometry();
        using (var c = geo.Open())
        {
            c.BeginFigure(At(x[0], Math.Clamp(y[0], -100, 0)), false, false);
            for (var i = 1; i < x.Length; i++) c.LineTo(At(x[i], Math.Clamp(y[i], -100, 0)), true, true);
        }
        g.DrawGeometry(null, Theme.Pen(Theme.GoldInk, 2.5), geo);
        foreach (var p in model.Chain.Curve.Points) g.DrawEllipse(Theme.Brush(Theme.Gold), Theme.Pen(Theme.OnGold), At(p.X, p.Y), 5, 5);
    }
    int Near(Point p) => model.Chain.Curve.Points.FindIndex(q => (At(q.X, q.Y) - p).Length < 9);
    void Put(List<CurvePoint> pts) => model.Tune(c => c.Curve.Points = new(pts), "curva");
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var p = e.GetPosition(this);
        grabbed = Near(p);
        if (grabbed < 0 && e.ClickCount == 2)
        {
            var v = Value(p); var pts = model.Chain.Curve.Points.ToList();
            var i = pts.FindIndex(q => q.X > v.X);
            if (i > 0 && pts.Count < 64 && v.X - pts[i - 1].X >= 0.5 && pts[i].X - v.X >= 0.5) { pts.Insert(i, new(v.X, v.Y)); Put(pts); }
        }
        else if (grabbed >= 0) { model.NewStep(); CaptureMouse(); }
        e.Handled = true;
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (!IsMouseCaptured || grabbed < 0) return;
        var pts = model.Chain.Curve.Points.ToList();
        if (grabbed >= pts.Count) return;
        var v = Value(e.GetPosition(this));
        var x = grabbed == 0 || grabbed == pts.Count - 1 ? pts[grabbed].X : Math.Clamp(v.X, pts[grabbed - 1].X + 0.5, Math.Max(pts[grabbed - 1].X + 0.5, pts[grabbed + 1].X - 0.5));
        pts[grabbed] = new(x, v.Y);
        Put(pts);
    }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) { grabbed = -1; ReleaseMouseCapture(); }
    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e)
    {
        var i = Near(e.GetPosition(this));
        var pts = model.Chain.Curve.Points.ToList();
        if (i > 0 && i < pts.Count - 1) { pts.RemoveAt(i); Put(pts); }
        e.Handled = true;
    }
}
