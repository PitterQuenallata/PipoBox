// Exportar, «Para el DAW», Ajustes y Ayuda.
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;

namespace PipoBox;

public static class Explorer
{
    public static void Reveal(IReadOnlyList<string> files)
    {
        if (files.Count == 0) return;
        Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{files[0]}\"") { UseShellExecute = true });
    }
    public static void Open(string folder) => Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
}

static class Dialog
{
    public static Window Make(string title, double width) => new()
    {
        Title = title, Width = width, SizeToContent = SizeToContent.Height, MaxHeight = 640, ResizeMode = ResizeMode.NoResize,
        WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = Application.Current.MainWindow, ShowInTaskbar = false
    };
}

public static class ExportDialog
{
    public static void Show(DeskModel model)
    {
        model.StartExport();
        if (model.Export is not { } export) return;
        var w = Dialog.Make("Exportar", 480);
        var pane = new Pane { Margin = new Thickness(16) };
        w.Content = new ScrollViewer { Content = pane, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        ExportPhase? shown = null;
        void Build()
        {
            if (shown != export.Phase)
            {
                shown = export.Phase; pane = new Pane { Margin = new Thickness(16) }; ((ScrollViewer)w.Content).Content = pane;
                if (export.Phase == ExportPhase.Setup) Setup();
                else if (export.Phase == ExportPhase.Running) Running();
                else Finished();
            }
            pane.Refresh();
        }
        void Setup()
        {
            pane.Add(pane.Segments([(ExportWhich.All, "Todos los canales"), (ExportWhich.Chosen, "Los elegidos"), (ExportWhich.Audible, "Los que suenan")], () => export.Which, v => { export.Which = v; Build(); }, "Qué"));
            pane.Add(pane.Segments([(16, "16 bits"), (24, "24 bits"), (32, "32 bits flotante")], () => export.Bits, v => { export.Bits = v; Build(); }, "WAV"));
            pane.Note(() => export.Chosen.Count == 1 ? "1 archivo" : $"{export.Chosen.Count} archivos");
            pane.Note(() => export.Folder ?? "Elegí dónde guardarlos.", 12, false);
            pane.Note(() => export.Proposed ? "Es la carpeta de tus originales: se guardan en la subcarpeta PipoBox para no pisarlos." : "", 11);
            pane.Act(() => "Elegir carpeta…", () =>
            {
                var d = new OpenFolderDialog { Title = "Dónde guardar" };
                if (d.ShowDialog(w) == true) { export.SetFolder(d.FolderName); Build(); }
            });
            pane.Note(() => model.PendingCount > 0 ? model.PendingNote : "", 11, false, false, Theme.GoldInk);
            var ok = pane.Act(() => "Exportar", () =>
            {
                var keep = false; var clash = export.Clash();
                if (clash > 0)
                {
                    var r = MessageBox.Show(w, $"{(clash == 1 ? "Ya existe 1 archivo" : $"Ya existen {clash} archivos")} con esos nombres.\n\nSí: conservar los dos (nombres nuevos).\nNo: reemplazar.", "PipoBox", MessageBoxButton.YesNoCancel, MessageBoxImage.Warning, MessageBoxResult.Yes);
                    if (r == MessageBoxResult.Cancel) return;
                    keep = r == MessageBoxResult.Yes;
                }
                _ = export.Start(keep); Build();
            }, () => export.Folder != null && export.Chosen.Count > 0, gold: true);
            ok.IsDefault = true;
        }
        void Running()
        {
            var bar = new ProgressBar { Maximum = 1, Height = 10, Margin = new Thickness(0, 0, 0, 8) };
            pane.OnRefresh(() => bar.Value = export.Total);
            pane.Add(bar); Rows();
            pane.Act(() => "Cancelar", export.Cancel, () => !export.Cancelled);
        }
        void Finished()
        {
            pane.Add(Ui.Text(export.Written.Count == 1 ? "Se exportó 1 archivo." : $"Se exportaron {export.Written.Count} archivos.", 14, false, true));
            Rows();
            foreach (var (name, db) in export.Clipped) pane.Add(Ui.Text($"{name} saturó {db.Text()} dB: bajá el volumen o exportá en 32 bits.", 12, false, false, Theme.Alert));
            pane.Act(() => "Mostrar en Explorador", () => Explorer.Reveal(export.Written), () => export.Written.Count > 0);
            pane.Act(() => "Cerrar", w.Close, gold: true).IsDefault = true;
        }
        void Rows()
        {
            foreach (var i in export.Items)
                pane.Note(() => i.Name + i.State switch { "ok" => "  ✓", "failed" => "  — " + i.Why, "cancelled" => "  cancelado", _ => $"  {(i.Done * 100).Text(0)} %" }, 12);
        }
        void Changed() => Build();
        model.Changed += Changed;
        w.Closing += (_, e) => { if (export.Phase == ExportPhase.Running) { export.Cancel(); e.Cancel = true; } };
        Build();
        w.ShowDialog();
        model.Changed -= Changed;
        model.Export = null; model.Notify();
    }
}

/// Barra con los audios listos para arrastrar al DAW.
public sealed class DawCard : Border
{
    readonly DeskModel model;
    readonly Pane pane = new() { Margin = new Thickness(12, 8, 12, 8) };
    Point press;
    public DawCard(DeskModel m)
    {
        model = m; Child = pane; Visibility = Visibility.Collapsed;
        var head = new DockPanel();
        var close = Ui.Button("✕", () => { if (model.Daw is { } d) { d.Cancel(); d.Card = false; model.Notify(); } }, "Cerrar");
        DockPanel.SetDock(close, Dock.Right); head.Children.Add(close); head.Children.Add(Ui.Text("Para el DAW", 14, false, true));
        pane.Add(head);
        pane.Add(pane.Segments([(24, "24 bits"), (16, "16 bits (Cool Edit)")], () => model.Daw?.Bits ?? 24, v => { if (model.Daw is { Progress: null } d) { d.Bits = v; d.Prepare(); } }));
        var bar = new ProgressBar { Maximum = 1, Height = 8 };
        pane.OnRefresh(() => { bar.Value = model.Daw?.Progress?.Done ?? 0; bar.Visibility = model.Daw?.Progress != null ? Visibility.Visible : Visibility.Collapsed; });
        pane.Add(bar);
        pane.Note(() => model.Daw?.Progress is { } p ? $"Preparando {(p.Total == 1 ? "1 audio" : $"{p.Total} audios")} en WAV de {model.Daw.Bits} bits" : "");
        pane.Note(() => model.Daw?.Error ?? "", 12, false, false, Theme.Alert);
        var grip = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 10, 14, 10), Margin = new Thickness(0, 4, 0, 4), Cursor = Cursors.Hand, Background = Theme.Brush(Theme.Gold) };
        var label = Ui.Text("", 13, false, true, Theme.OnGold); grip.Child = label;
        grip.PreviewMouseLeftButtonDown += (_, e) => press = e.GetPosition(grip);
        grip.MouseMove += (_, e) =>
        {
            if (e.LeftButton != MouseButtonState.Pressed || model.Daw?.Current is not { } files) return;
            var at = e.GetPosition(grip);
            if (Math.Abs(at.X - press.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(at.Y - press.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            Drag(grip, files);
        };
        pane.OnRefresh(() =>
        {
            var files = model.Daw?.Current;
            grip.Visibility = files != null ? Visibility.Visible : Visibility.Collapsed;
            if (files != null) label.Text = files.Count == 1 ? $"⠿  Arrastrar «{System.IO.Path.GetFileName(files[0])}» al DAW" : $"⠿  Arrastrar {files.Count} audios al DAW";
        });
        pane.Add(grip);
        pane.Note(() => model.Daw is { Ready: not null, Progress: null } d && d.Current == null ? "Cambió algo: prepará de nuevo." : "");
        pane.Note(() => model.PendingCount > 0 ? model.PendingNote : "", 11, false, false, Theme.GoldInk);
        pane.Add(Ui.Wrap(Ui.Button("Preparar de nuevo", () => model.Daw?.Prepare()),
            Ui.Button("Mostrar en Explorador", () => { if (model.Daw?.Current is { } f) Explorer.Reveal(f); else if (model.Daw != null && System.IO.Directory.Exists(model.Daw.Folder)) Explorer.Open(model.Daw.Folder); })));
        pane.Add(Ui.Text("Reaper y Cubase: soltá sobre la zona de pistas. Pro Tools: sobre la línea de tiempo o la lista de clips, con la sesión abierta. Cakewalk/Sonar: sobre la vista de pistas. Cool Edit: sobre la multipista o la lista de archivos (conviene 16 bits). Todos los archivos empiezan en cero: ponelos en el inicio para que queden alineados.", 11, true));
    }
    /// Mientras dura, la propia ventana no acepta lo que se arrastra.
    public static bool Dragging;
    public static void Drag(DependencyObject source, IReadOnlyList<string> files)
    {
        Dragging = true;
        try { DragDrop.DoDragDrop(source, new DataObject(DataFormats.FileDrop, files.ToArray()), DragDropEffects.Copy); }
        finally { Dragging = false; }
    }
    public void Refresh()
    {
        Background = Theme.Brush(Theme.Raised);
        Visibility = model.Daw is { Card: true } ? Visibility.Visible : Visibility.Collapsed;
        if (Visibility == Visibility.Visible) pane.Refresh();
    }
}

public static class SettingsDialog
{
    public static void Show(DeskModel model, Action themed)
    {
        var w = Dialog.Make("Ajustes", 460);
        var pane = new Pane { Margin = new Thickness(16) };
        pane.Add(pane.Segments([(ThemeChoice.Dark, "Oscuro"), (ThemeChoice.Light, "Claro"), (ThemeChoice.System, "Sistema")], () => model.Theme, v => { model.Theme = v; themed(); pane.Refresh(); }, "Tema"));
        pane.Add(pane.Segments([(false, "Detallada"), (true, "Clásica")], () => model.Classic, v => { model.Classic = v; pane.Refresh(); }, "Vista de onda"));
        pane.Add(pane.Segments([(RulerUnit.Db, "dB"), (RulerUnit.Percent, "%")], () => model.RulerUnit, v => { model.RulerUnit = v; pane.Refresh(); }, "Unidad de la regla Clásica"));
        var close = Ui.Button("Cerrar", w.Close, null, true); close.IsCancel = true; close.HorizontalAlignment = HorizontalAlignment.Right;
        pane.Add(close);
        w.Content = pane; pane.Refresh();
        w.ShowDialog();
    }
}

public static class HelpDialog
{
    static readonly (string, (string, string)[])[] Table =
    [
        ("Zoom", [("Ctrl + rueda", "Acercar y alejar en el puntero"), ("R  y  T", "Alejar y acercar"), ("Ctrl+[  y  Ctrl+]", "Alejar y acercar"), ("Ctrl+Alt+]  y  Ctrl+Alt+[", "Agrandar y achicar la onda"), ("E", "Acercar a la selección, y volver"),
            ("Alt+A", "Toda la sesión"), ("Alt+F", "La selección"), ("Z", "Lupa: arrastrar acerca a ese tramo"), ("Arrastrar en la regla", "Acercar a ese tramo"), ("Doble clic en la regla", "Todo")]),
        ("Moverse", [("← →", "Mover la vista"), ("Shift + rueda", "Izquierda y derecha"), ("Tab  y  Alt+Tab (o Shift+Tab)", "Siguiente y anterior ataque"), ("Inicio  y  Fin", "Principio y final"), ("Clic en una marca roja", "Ir a lo que se quitó")]),
        ("Mesa", [("Espacio", "Reproducir o pausar"), ("Enter", "Al inicio"), ("A (mantener)", "Clásica: ver y oír el original"), ("Supr", "Silenciar la selección, o borrar la edición"), ("↑ ↓", "Edición anterior y siguiente"), ("Esc", "Salir o soltar la selección"), ("0 a 4", "Comparar compresores"),
            ("N  y  Shift+N", "Alinear: revisar la siguiente o anterior"), ("Alt ← →", "Alinear: correr la frase 5 ms (con Shift, 1 ms)"), ("B", "Alinear: dividir en el cursor"), ("Ctrl+B", "Original o procesado"), ("Ctrl+3  y  Ctrl+,", "Vista clásica y Ajustes"), ("Ctrl+1  y  Ctrl+2", "Todos o un canal"),
            ("Ctrl+L", "Minimizar la barra de canales"), ("Ctrl+T", "Herramientas"), ("Alt + rueda", "Alto de los canales"), ("Alt + arrastrar un nombre", "Llevar ese canal al DAW"), ("? o F1", "Esta ayuda")])
    ];
    public static void Show()
    {
        var w = Dialog.Make("Atajos", 560);
        var list = new StackPanel { Margin = new Thickness(16) };
        foreach (var (title, rows) in Table)
        {
            list.Children.Add(Ui.Text(title, 14, false, true, Theme.GoldInk).Margin(0, 10, 0, 4));
            foreach (var (keys, what) in rows)
            {
                var row = new DockPanel();
                var k = Ui.Text(keys, 12, false, true); k.Width = 210;
                row.Children.Add(k); row.Children.Add(Ui.Text(what, 12, true));
                list.Children.Add(row);
            }
        }
        w.Content = new ScrollViewer { Content = list, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        w.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) w.Close(); };
        w.ShowDialog();
    }
}
