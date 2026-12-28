// Arranque de la app.
using System.Windows;
using System.Windows.Threading;

namespace PipoBox;

public static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        var app = new Application();
        SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(app.Dispatcher));
        app.DispatcherUnhandledException += (_, e) =>
        {
            var log = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PipoBox", "errores.log");
            try { System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(log)!); System.IO.File.AppendAllText(log, $"{DateTime.Now:s} {e.Exception}\n"); } catch (Exception) { }
            MessageBox.Show("Algo falló: " + e.Exception.Message + "\n\nConviene guardar y volver a abrir PipoBox.\nDetalle en " + log, "PipoBox", MessageBoxButton.OK, MessageBoxImage.Error);
            e.Handled = true;
        };
        var model = new DeskModel(new Prefs(Prefs.DefaultPath), PresetLibrary.Path);
        Theme.Apply(model.Theme);
        var window = new MainWindow(model);
        window.Loaded += (_, _) => { if (args.Length > 0) window.Open(args); };
        app.Run(window);
    }
}
