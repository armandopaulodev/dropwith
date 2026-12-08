using Avalonia;

namespace Dropwith.Desktop;

internal static class Program
{
    /// <summary>Pasta de dados da aplicacao (identidade e emparelhados).</summary>
    public static string DataDir { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dropwith");

    [STAThread]
    public static int Main(string[] args)
    {
        // Duas instancias partilhariam a identidade e disputariam a porta.
        using var single = new Mutex(true, "com.aptrue.dropwith", out var first);
        if (!first) return 0;

        var crashLog = Path.Combine(DataDir, "crash.log");
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            try
            {
                Directory.CreateDirectory(DataDir);
                File.AppendAllText(crashLog, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}]\n{e.ExceptionObject}\n\n");
            }
            catch (Exception)
            {
                // Sem onde escrever.
            }
        };
        return BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont().LogToTrace();
}
