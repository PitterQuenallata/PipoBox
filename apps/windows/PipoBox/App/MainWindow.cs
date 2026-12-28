// Ventana principal: menú, barra, mesa, transporte, teclado y archivos.
using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace PipoBox;

public sealed class MainWindow : Window
{
    public readonly DeskModel Model;
    DeskView desk = null!;
    PhraseView phrases = null!;
    Ruler ruler = null!;
    Overview overview = null!;
    ToolsPanel tools = null!;
    DawCard daw = null!;
    ScrollBar vertical = null!, horizontal = null!;
    Pane bar = null!, transport = null!;
    TextBlock clock = null!, empty = null!;
    MeterView meter = null!;
    bool syncing, showingMessage, closingNow;
    bool builtDark;

    public MainWindow(DeskModel model)
    {
        Model = model;
        Width = 1360; Height = 820; MinWidth = 900; MinHeight = 560; WindowStartupLocation = WindowStartupLocation.CenterScreen;
        AllowDrop = true;
        Build();
        model.Changed += Refresh;
        model.Moved += _ => { desk.InvalidateVisual(); phrases.InvalidateVisual(); ruler.InvalidateVisual(); overview.InvalidateVisual(); clock.Text = Clock(); tools.Refresh(); };
        model.MeterChanged += () => meter.InvalidateVisual();
        DragOver += (_, e) => { e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) && Model.Free && !DawCard.Dragging ? DragDropEffects.Copy : DragDropEffects.None; e.Handled = true; };
        Drop += (_, e) => { if (!DawCard.Dragging && e.Data.GetData(DataFormats.FileDrop) is string[] files) Open(files); };
        PreviewKeyDown += KeyDown_;
        PreviewKeyUp += (_, e) =>
        {
            if (e.Key == Key.A && Model.Holding) Model.HoldBefore(false);
            // Soltar Alt (tras Alt+rueda o Alt+arrastrar) no debe llevar el foco al menú.
            if (e.Key == Key.System && e.SystemKey is Key.LeftAlt or Key.RightAlt) e.Handled = true;
        };
        Deactivated += (_, _) => Model.HoldBefore(false);
        Closing += OnClosing;
        Closed += (_, _) => Model.Shutdown();
        Refresh();
    }

    // MARK: Armado
    void Build()
    {
        Theme.Apply(Model.Theme);
        builtDark = Theme.Dark;
        Background = Theme.Brush(Theme.Well);
        desk = new DeskView(Model); phrases = new PhraseView(Model); ruler = new Ruler(Model); overview = new Overview(Model); tools = new ToolsPanel(Model); daw = new DawCard(Model);
        desk.ToDaw = id =>
        {
            if (Model.Daw?.Current is { } ready && Model.Daw.Ready?.Ids is [var one] && one == id) { DawCard.Drag(desk, ready); return; }
            var d = Model.Daw ??= new Daw(Model); d.Card = true; d.Prepare(id); Model.Notify();
        };
        desk.Scrolled += () => { syncing = true; vertical.Value = desk.Scroll; syncing = false; };
        vertical = new ScrollBar { Orientation = Orientation.Vertical, Focusable = false };
        vertical.ValueChanged += (_, e) => { if (!syncing) desk.Scroll = e.NewValue; };
        horizontal = new ScrollBar { Orientation = Orientation.Horizontal, Focusable = false };
        horizontal.ValueChanged += (_, e) => { if (!syncing) Model.SetOffset(e.NewValue); };
        desk.SizeChanged += (_, _) => Model.Notify();

        var root = new DockPanel();
        var menu = BuildMenu(); DockPanel.SetDock(menu, Dock.Top); root.Children.Add(menu);
        bar = Toolbar(); DockPanel.SetDock(bar, Dock.Top); root.Children.Add(bar);
        transport = Transport(); DockPanel.SetDock(transport, Dock.Bottom); root.Children.Add(transport);
        DockPanel.SetDock(tools, Dock.Right); root.Children.Add(tools);
        DockPanel.SetDock(daw, Dock.Bottom); root.Children.Add(daw);

        var center = new Grid();
        foreach (var h in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto })
            center.RowDefinitions.Add(new RowDefinition { Height = h });
        center.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        center.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        void Put(UIElement e, int row, int col = 0) { Grid.SetRow(e, row); Grid.SetColumn(e, col); center.Children.Add(e); }
        Put(overview, 0); Put(ruler, 1); Put(desk, 2); Put(phrases, 2); Put(vertical, 2, 1); Put(horizontal, 3);
        empty = Ui.Text("Arrastrá acá tus audios o usá «Agregar audios…» (Ctrl+O).", 16, true);
        empty.HorizontalAlignment = HorizontalAlignment.Center; empty.IsHitTestVisible = false;
        Put(empty, 2);
        root.Children.Add(center);
        Content = root;
    }
    void Rebuild() { Build(); Refresh(); }

    Menu BuildMenu()
    {
        var m = new Menu();
        MenuItem Top(string title, params (string Title, string Keys, Action? Act)[] items)
        {
            var top = new MenuItem { Header = title };
            foreach (var (t, keys, act) in items)
            {
                if (t == "-") { top.Items.Add(new Separator()); continue; }
                var i = new MenuItem { Header = t, InputGestureText = keys };
                i.Click += (_, _) => act?.Invoke();
                top.Items.Add(i);
            }
            m.Items.Add(top);
            return top;
        }
        Top("_Archivo", ("Nueva sesión", "Ctrl+N", NewSession), ("Abrir sesión…", "Ctrl+Shift+O", ChooseSession), ("Agregar audios…", "Ctrl+O", ChooseAudio), ("-", "", null),
            ("Guardar", "Ctrl+S", () => Save()), ("Guardar como…", "Ctrl+Shift+S", () => SaveAs()), ("-", "", null),
            ("Exportar…", "Ctrl+E", ShowExport), ("Preparar para el DAW", "", Model.StartDaw), ("Ubicar audios que faltan…", "", Locate), ("-", "", null), ("Salir", "Alt+F4", Close));
        Top("_Edición", ("Deshacer", "Ctrl+Z", Model.Undo), ("Rehacer", "Ctrl+Shift+Z", Model.Redo), ("-", "", null), ("Elegir todos los canales", "Ctrl+A", Model.PickAll),
            ("Silenciar la selección", "Supr", () => { if (Model.Range is { } r) Model.SilenceRange([r.Track]); }), ("Ajustes…", "Ctrl+,", Settings));
        Top("_Ver", ("Todos los canales", "Ctrl+1", () => Model.Show(DeskLayout.All)), ("Un canal", "Ctrl+2", () => Model.Show(DeskLayout.One)), ("Vista clásica", "Ctrl+3", () => Model.Classic = !Model.Classic), ("-", "", null),
            ("Mostrar u ocultar herramientas", "Ctrl+T", () => Model.ShowTools = !Model.ShowTools), ("Minimizar o mostrar la barra de canales", "Ctrl+L", () => Model.RailMini = !Model.RailMini), ("-", "", null),
            ("Original o procesado", "Ctrl+B", ToggleListen), ("Acercar", "Ctrl+]", () => Model.Zoom(2)), ("Alejar", "Ctrl+[", () => Model.Zoom(0.5)), ("Ver toda la sesión", "Alt+A", Model.ShowAll));
        Top("A_yuda", ("Atajos de teclado", "F1", HelpDialog.Show), ("Acerca de PipoBox", "", () => MessageBox.Show(this, "PipoBox para Windows\nMesa para preparar voces.", "PipoBox")));
        return m;
    }

    Pane Toolbar()
    {
        var p = new Pane { Background = Theme.Brush(Theme.Surface) };
        var row = new WrapPanel { Margin = new Thickness(6, 3, 6, 3) };
        p.Add(row);
        void Add(UIElement e) { p.Children.Remove(e); row.Children.Add(e); }
        void Gap() => row.Children.Add(new Border { Width = 14 });
        void Act(string t, Action a, Func<bool>? enabled = null, Func<bool>? on = null, string? tip = null) => Add(p.Act(() => t, a, enabled, on, false, tip));
        Act("Agregar audios…", ChooseAudio, () => Model.Free, tip: "Ctrl+O");
        Act("Abrir…", ChooseSession, () => Model.Free, tip: "Ctrl+Shift+O");
        Act("Guardar", () => Save(), () => Model.CanSave, tip: "Ctrl+S");
        Gap();
        Act("↶", Model.Undo, () => Model.CanUndo, tip: "Deshacer (Ctrl+Z)");
        Act("↷", Model.Redo, () => Model.CanRedo, tip: "Rehacer (Ctrl+Shift+Z)");
        Gap();
        Add(p.Segments([(DeskLayout.All, "Todos"), (DeskLayout.One, "Un canal")], () => Model.Layout, Model.Show));
        Gap();
        Add(p.Segments([(ListenMode.Original, "Original"), (ListenMode.Processed, "Procesado")], () => Model.Listen, v => Model.Listen = v));
        Gap();
        Add(p.Segments([(Shown.Wave, "Onda"), (Shown.Spectrum, "Espectro"), (Shown.Both, "Ambas"), (Shown.Classic, "Clásica")], () => Model.Shown, v => Model.Shown = v));
        Gap();
        Act("−", () => Model.Zoom(0.5), tip: "Alejar (R)");
        Act("+", () => Model.Zoom(2), tip: "Acercar (T)");
        Act("Todo", Model.ShowAll, tip: "Alt+A");
        Act("Lupa", () => Model.ZoomTool = !Model.ZoomTool, on: () => Model.ZoomTool, tip: "Z");
        Gap();
        Act("Exportar…", ShowExport, () => Model.CanExport && Model.Free, tip: "Ctrl+E");
        Act("Para el DAW", Model.StartDaw, () => Model.CanExport && Model.Free, tip: "Prepara los canales elegidos para arrastrarlos");
        Act("Herramientas", () => Model.ShowTools = !Model.ShowTools, on: () => Model.ShowTools, tip: "Ctrl+T");
        var activity = p.Note(() => Model.Renderer.Activity ?? "", 12);
        p.Children.Remove(activity); activity.Margin = new Thickness(12, 6, 0, 0); row.Children.Add(activity);
        return p;
    }

    string Clock() => $"{Model.Time.Clock()} / {(Model.Count > 0 ? Model.Duration : 0).Clock()}";
    Pane Transport()
    {
        var p = new Pane { Background = Theme.Brush(Theme.Surface) };
        var dock = new DockPanel { Margin = new Thickness(8, 4, 8, 4) };
        p.Add(dock);
        var left = new StackPanel { Orientation = Orientation.Horizontal };
        void Add(UIElement e) { p.Children.Remove(e); left.Children.Add(e); }
        Add(p.Act(() => "⏮", Model.Rewind, tip: "Al inicio (Enter)"));
        var play = p.Act(() => Model.Playing ? "❚❚  Pausa" : "▶  Reproducir", Model.TogglePlay, () => Model.Count > 0, tip: "Espacio", gold: true);
        play.MinWidth = 120; Add(play);
        clock = Ui.Text(Clock(), 15, false, true); clock.Margin = new Thickness(10, 0, 10, 0); left.Children.Add(clock);
        var before = new RepeatButton { Content = "Antes", Focusable = false, Margin = new Thickness(2), ToolTip = "Mantené apretado para oír y ver el original (A)", Delay = 100000 };
        before.PreviewMouseLeftButtonDown += (_, _) => Model.HoldBefore(true);
        before.PreviewMouseLeftButtonUp += (_, _) => Model.HoldBefore(false);
        before.LostMouseCapture += (_, _) => Model.HoldBefore(false);
        p.OnRefresh(() => before.Visibility = Model.Classic ? Visibility.Visible : Visibility.Collapsed);
        left.Children.Add(before);
        var hear = p.Note(() => Model.Hearing is Tool t ? "Oyendo solo lo que quita: " + t.Title() + " (Esc)" : "", 12, false, true, Theme.GoldInk);
        p.Children.Remove(hear); hear.Margin = new Thickness(10, 4, 0, 0); left.Children.Add(hear);
        var sel = p.Note(() => Model.Range is { } r ? $"Selección {r.Span.Lo.Clock()} a {r.Span.Hi.Clock()} ({(r.Span.Length * 1000).Text(0)} ms)" : "", 12);
        p.Children.Remove(sel); sel.Margin = new Thickness(10, 4, 0, 0); left.Children.Add(sel);
        meter = new MeterView(Model);
        DockPanel.SetDock(meter, Dock.Right); dock.Children.Add(meter); dock.Children.Add(left);
        return p;
    }

    // MARK: Refresco
    void Refresh()
    {
        Title = Model.Title + (Model.Title == "PipoBox" ? "" : " — PipoBox");
        Theme.Apply(Model.Theme);
        if (builtDark != Theme.Dark) { Rebuild(); return; }
        var one = Model.AlignTrack != null;
        desk.Visibility = one ? Visibility.Collapsed : Visibility.Visible;
        phrases.Visibility = one ? Visibility.Visible : Visibility.Collapsed;
        overview.Visibility = Model.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        empty.Visibility = Model.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        tools.Visibility = Model.ShowTools ? Visibility.Visible : Visibility.Collapsed;
        desk.InvalidateVisual(); phrases.InvalidateVisual(); ruler.InvalidateVisual(); overview.InvalidateVisual(); meter.InvalidateVisual();
        syncing = true;
        var extra = Math.Max(0, desk.ContentHeight - desk.ActualHeight);
        vertical.Maximum = extra; vertical.ViewportSize = Math.Max(1, desk.ActualHeight); vertical.LargeChange = Math.Max(1, desk.ActualHeight); vertical.Value = desk.Scroll;
        vertical.Visibility = extra > 0 && !one ? Visibility.Visible : Visibility.Collapsed;
        var span = Model.SpanSeconds; var room = Math.Max(0, Model.Duration - span);
        horizontal.Maximum = room; horizontal.ViewportSize = span; horizontal.LargeChange = span * 0.9; horizontal.SmallChange = span / 20; horizontal.Value = Model.Offset;
        horizontal.Margin = new Thickness(Model.Rail, 0, 0, 0);
        horizontal.Visibility = room > 0 ? Visibility.Visible : Visibility.Collapsed;
        syncing = false;
        clock.Text = Clock();
        bar.Refresh(); transport.Refresh(); daw.Refresh();
        if (Model.ShowTools) tools.Refresh();
        if ((Model.Message != null || Model.AskMissing) && !showingMessage)
        {
            showingMessage = true;
            Dispatcher.BeginInvoke(DispatcherPriority.Background, () =>
            {
                try
                {
                    if (Model.AskMissing)
                    {
                        Model.AskMissing = false;
                        if (MessageBox.Show(this, Model.MissingText + "\n\n¿Buscarlos en otra carpeta?", "PipoBox", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes) Locate();
                    }
                    if (Model.Message is string m) { Model.Message = null; MessageBox.Show(this, m, "PipoBox", MessageBoxButton.OK, MessageBoxImage.Information); }
                }
                finally { showingMessage = false; Model.Notify(); }
            });
        }
    }

    // MARK: Archivos
    public async void Open(IReadOnlyList<string> files)
    {
        var session = files.FirstOrDefault(f => f.EndsWith(SessionFile.Ext, StringComparison.OrdinalIgnoreCase));
        if (session != null) { if (Proceed()) await Model.Open(session); return; }
        var audio = new List<string>();
        foreach (var f in files)
            if (System.IO.Directory.Exists(f)) audio.AddRange(System.IO.Directory.GetFiles(f).Where(Is).Order(StringComparer.CurrentCultureIgnoreCase));
            else if (Is(f)) audio.Add(f);
        static bool Is(string f) => DeskModel.AudioExtensions.Contains(System.IO.Path.GetExtension(f).ToLowerInvariant());
        if (audio.Count > 0) await Model.Add(audio);
        else if (files.Count > 0) Model.Message = "Esos archivos no son audios que PipoBox pueda abrir (WAV, AIFF, FLAC, OGG, MP3, WMA).";
    }
    void ChooseAudio()
    {
        if (!Model.Free) return;
        var d = new OpenFileDialog { Multiselect = true, Title = "Agregar audios", Filter = "Audios|" + string.Join(";", DeskModel.AudioExtensions.Select(e => "*" + e)) + "|Todos los archivos|*.*" };
        if (d.ShowDialog(this) == true) Open(d.FileNames);
    }
    void ChooseSession()
    {
        if (!Model.Free) return;
        var d = new OpenFileDialog { Title = "Abrir sesión", Filter = "Sesiones de PipoBox|*" + SessionFile.Ext };
        if (d.ShowDialog(this) == true) Open([d.FileName]);
    }
    void Locate()
    {
        var d = new OpenFolderDialog { Title = "Carpeta donde están los audios" };
        if (d.ShowDialog(this) == true) _ = Model.Locate(d.FolderName);
    }
    bool Save() => Model.File is { } f ? Model.Save(f) : SaveAs();
    bool SaveAs()
    {
        if (!Model.CanSave) return false;
        var d = new SaveFileDialog { Title = "Guardar sesión", Filter = "Sesiones de PipoBox|*" + SessionFile.Ext, DefaultExt = SessionFile.Ext, AddExtension = true, FileName = Model.File != null ? System.IO.Path.GetFileName(Model.File) : "Sesión" };
        return d.ShowDialog(this) == true && Model.Save(d.FileName);
    }
    /// Antes de perder cambios, pregunta. false: no seguir.
    bool Proceed()
    {
        if (!Model.Dirty) return true;
        return MessageBox.Show(this, "Hay cambios sin guardar. ¿Guardarlos?", "PipoBox", MessageBoxButton.YesNoCancel, MessageBoxImage.Warning) switch
        {
            MessageBoxResult.Yes => Save(),
            MessageBoxResult.No => true,
            _ => false
        };
    }
    void NewSession() { if (Model.Free && Proceed()) Model.Reset(); }
    void OnClosing(object? sender, CancelEventArgs e)
    {
        if (closingNow) return;
        if (!Proceed()) { e.Cancel = true; return; }
        closingNow = true; Model.Discard();
    }
    void ShowExport() { if (Model.CanExport && Model.Free) ExportDialog.Show(Model); }
    void Settings() => SettingsDialog.Show(Model, () => Dispatcher.BeginInvoke(Refresh));
    void ToggleListen() => Model.Listen = Model.Listen == ListenMode.Original ? ListenMode.Processed : ListenMode.Original;

    // MARK: Teclado
    void KeyDown_(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var mods = Keyboard.Modifiers;
        bool ctrl = mods.HasFlag(ModifierKeys.Control), alt = mods.HasFlag(ModifierKeys.Alt), shift = mods.HasFlag(ModifierKeys.Shift);
        var typing = Keyboard.FocusedElement is TextBoxBase or ComboBox;
        var m = Model;
        if (ctrl && alt && typing) return; // AltGr escribe símbolos
        bool Done(Action a) { a(); e.Handled = true; return true; }
        if (ctrl && !alt)
        {
            var handled = key switch
            {
                Key.N => Done(NewSession), Key.O => Done(shift ? ChooseSession : ChooseAudio), Key.S => Done(() => { if (shift) SaveAs(); else Save(); }), Key.E => Done(ShowExport),
                Key.Z when !typing => Done(shift ? m.Redo : m.Undo), Key.Y when !typing => Done(m.Redo), Key.A when !typing => Done(m.PickAll),
                Key.D1 => Done(() => m.Show(DeskLayout.All)), Key.D2 => Done(() => m.Show(DeskLayout.One)), Key.D3 => Done(() => m.Classic = !m.Classic),
                Key.T => Done(() => m.ShowTools = !m.ShowTools), Key.L => Done(() => m.RailMini = !m.RailMini), Key.B => Done(ToggleListen),
                Key.OemOpenBrackets or Key.OemMinus or Key.Subtract => Done(() => m.Zoom(0.5)), Key.OemCloseBrackets or Key.Oem6 or Key.OemPlus or Key.Add => Done(() => m.Zoom(2)),
                Key.OemComma => Done(Settings),
                _ => false
            };
            if (handled) return;
        }
        if (typing) return;
        if (ctrl && alt)
        {
            if (key is Key.OemCloseBrackets or Key.Oem6) Done(() => m.Tall = Math.Min(DeskModel.MaxTall, m.Tall * 1.5));
            else if (key == Key.OemOpenBrackets) Done(() => m.Tall = Math.Max(1, m.Tall / 1.5));
            return;
        }
        if (ctrl) return;
        if (m.AlignOpen)
        {
            if (alt && key is Key.Left or Key.Right && m.PickedPhrase != null) { Done(() => m.Nudge((key == Key.Left ? -1 : 1) * (shift ? 1 : 5))); return; }
            if (!alt)
            {
                if (key == Key.N) { Done(() => m.ReviewStep(shift ? -1 : 1)); return; }
                if (key == Key.B && m.Layout == DeskLayout.One) { Done(m.SplitAtCursor); return; }
                if (key is Key.Delete or Key.Back && m.RemovePickedPoint()) { e.Handled = true; return; }
                if (key == Key.Escape && m.align.Review != null) { Done(m.EndReview); return; }
            }
        }
        if (alt)
        {
            if (key == Key.A) Done(m.ShowAll);
            else if (key == Key.F) Done(() => { if (m.Range?.Span is Span r) m.Go(r, 0); });
            else if (key == Key.Tab) Done(() => m.GoToAttack(false)); // Windows suele quedarse con Alt+Tab: también vale Shift+Tab
            return;
        }
        switch (key)
        {
            case Key.Left or Key.Right: Done(() => m.SetOffset(m.Offset + (key == Key.Left ? -1 : 1) * m.SpanSeconds / 4)); break;
            case Key.Tab: Done(() => m.GoToAttack(!shift)); break;
            case Key.Home: Done(() => { m.Seek(0); m.SetOffset(0); }); break;
            case Key.End: Done(() => { m.Seek(m.Duration); m.SetOffset(m.Duration); }); break;
            case Key.R: Done(() => m.Zoom(0.5)); break;
            case Key.T: Done(() => m.Zoom(2)); break;
            case Key.E: Done(m.ZoomToggle); break;
            case Key.Z: Done(() => m.ZoomTool = !m.ZoomTool); break;
            case Key.F1: Done(HelpDialog.Show); break;
            case Key.OemQuestion or Key.OemMinus when shift: Done(HelpDialog.Show); break;
            case Key.A when m.Classic: Done(() => { if (!e.IsRepeat) m.HoldBefore(true); }); break;
            case Key.Space: Done(() => { if (!e.IsRepeat) m.TogglePlay(); }); break;
            case Key.Enter when Keyboard.FocusedElement is not ButtonBase: Done(m.Rewind); break;
            case Key.Delete or Key.Back:
                if (m.Range is { } r) Done(() => m.SilenceRange([r.Track]));
                else if (m.SilenceOpen && m.ChosenEdits.Count > 0) Done(() => m.DeleteEdits(m.ChosenEdits));
                break;
            case Key.Up or Key.Down:
                if (m.SilenceOpen && m.EditTrack?.Edits.Count > 0) Done(() => m.Step(key == Key.Down ? 1 : -1));
                break;
            case Key.Escape:
                if (m.ZoomTool) Done(() => m.ZoomTool = false);
                else if (m.Hearing != null) Done(() => m.Hearing = null);
                else if (m.Range != null) Done(() => m.Range = null);
                else if (m.SilenceOpen && m.ChosenEdits.Count > 0) Done(() => { m.ChosenEdits = []; m.Notify(); });
                break;
            default:
                var n = key is >= Key.D0 and <= Key.D4 ? key - Key.D0 : key is >= Key.NumPad0 and <= Key.NumPad4 ? key - Key.NumPad0 : -1;
                if (n >= 0 && m.OpenTool == Tool.Dynamics && m.Workspace == Workspace.Classic && m.ShowTools && m.Count > 0) Done(() => m.Compare(Models.Compared[n]));
                break;
        }
    }
}

/// Medidor maestro y marca de saturación.
public sealed class MeterView : FrameworkElement
{
    readonly DeskModel model;
    public MeterView(DeskModel m) { model = m; Width = 190; Height = 18; ToolTip = "Nivel de salida. Clic borra la marca de saturación."; }
    protected override void OnRender(DrawingContext g)
    {
        g.DrawRoundedRectangle(Theme.Wash(0.1), null, new Rect(0, 4, 150, 10), 3, 3);
        var db = model.MeterDb ?? -240;
        var w = Math.Clamp((db + 60) / 60, 0, 1) * 150;
        if (w > 0) g.DrawRoundedRectangle(Theme.Brush(db > 0 ? Theme.Alert : Theme.Meter), null, new Rect(0, 4, w, 10), 3, 3);
        g.DrawEllipse(model.MeterOver ? Theme.Brush(Theme.Alert) : Theme.Wash(0.15), null, new Point(170, 9), 7, 7);
    }
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) { model.MeterOver = false; InvalidateVisual(); }
}
