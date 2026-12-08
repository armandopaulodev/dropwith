using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Media.Imaging;
using Avalonia.Platform;

namespace Dropwith.Desktop;

public partial class App : Application
{
    private MainWindow? _window;

    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            // Fechar a janela nao termina a app: fica na barra de menus (macOS)
            // ou na area de notificacao (Windows) a receber ficheiros.
            desktop.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            _window = new MainWindow { StayInBackground = true };
            _window.QuitRequested += () => Quit(desktop);
            // Clicar numa notificacao do sistema abre a janela no pedido.
            NativeNotifier.Activated += () => _window?.BringToFront();
            NativeNotifier.Start();
            desktop.MainWindow = _window;
            AddTrayIcon(desktop);
            // Clique no icone do Dock com a janela fechada.
            if (TryGetFeature(typeof(IActivatableLifetime)) is IActivatableLifetime activatable)
            {
                activatable.Activated += (_, e) =>
                {
                    if (e.Kind == ActivationKind.Reopen) _window?.BringToFront();
                };
            }
        }
        base.OnFrameworkInitializationCompleted();
    }

    private void AddTrayIcon(IClassicDesktopStyleApplicationLifetime desktop)
    {
        var open = new NativeMenuItem("Abrir o DropWith");
        open.Click += (_, _) => _window?.BringToFront();
        var quit = new NativeMenuItem("Sair");
        quit.Click += (_, _) => Quit(desktop);
        var tray = new TrayIcon
        {
            ToolTipText = "DropWith",
            Menu = new NativeMenu { Items = { open, new NativeMenuItemSeparator(), quit } },
        };
        if (OperatingSystem.IsMacOS())
        {
            // So o traco: o macOS pinta-o conforme a barra de menus.
            tray.Icon = new WindowIcon(new Bitmap(AssetLoader.Open(new Uri("avares://Dropwith/Assets/tray-template.png"))));
            MacOSProperties.SetIsTemplateIcon(tray, true);
        }
        else
        {
            tray.Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Dropwith/Assets/dropwith.ico")));
            tray.Clicked += (_, _) => _window?.BringToFront();
        }
        TrayIcon.SetIcons(this, [tray]);
    }

    private void Quit(IClassicDesktopStyleApplicationLifetime desktop)
    {
        _window?.Shutdown();
        desktop.Shutdown();
    }
}
