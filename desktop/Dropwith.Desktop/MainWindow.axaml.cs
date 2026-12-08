using System.Collections.ObjectModel;
using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using Dropwith.Core;

namespace Dropwith.Desktop;

public partial class MainWindow : Window
{
    /// <summary>Um dialogo por cima da janela. Fecha-se por um botao ou por fora.</summary>
    private sealed class Dialog(string title)
    {
        public string Title { get; } = title;
        public List<Control> Body { get; } = [];
        public List<(string Id, string Label, bool Primary)> Buttons { get; } = [];
        public TaskCompletionSource<string?> Result { get; } = new();

        public void Close(string? result = null) => Result.TrySetResult(result);

        public Dialog Text(string text, bool dim = false)
        {
            Body.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Opacity = dim ? 0.7 : 1 });
            return this;
        }

        public Dialog Code(string code)
        {
            Body.Add(new TextBlock
            {
                Text = $"{code[..3]} {code[3..]}",
                FontSize = 40,
                FontWeight = FontWeight.Bold,
                FontFamily = new FontFamily("Consolas, Menlo, monospace"),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 8),
            });
            return this;
        }

        public Dialog Button(string id, string label, bool primary = false)
        {
            Buttons.Add((id, label, primary));
            return this;
        }
    }

    private readonly ObservableCollection<PeerRow> _peers = [];
    private readonly ObservableCollection<TransferRow> _transfers = [];
    private readonly ObservableCollection<TransferRow> _active = [];
    private readonly SemaphoreSlim _dialogTurn = new(1, 1);
    private readonly Dictionary<IncomingPair, Dialog> _pairDialogs = [];
    private readonly Dictionary<IncomingOffer, Dialog> _offerDialogs = [];
    private readonly Func<DropNode> _createNode;
    private DropNode? _node;
    private bool _refreshQueued;

    public MainWindow()
        : this(() => new DropNode(new Store(Path.Combine(Program.DataDir, "state.json")), DefaultSaveDir))
    {
    }

    /// <param name="createNode">Cria o dispositivo desta janela (os testes usam pastas temporarias).</param>
    public MainWindow(Func<DropNode> createNode)
    {
        _createNode = createNode;
        InitializeComponent();
        PeerList.ItemsSource = _peers;
        TransferList.ItemsSource = _transfers;
        ActiveList.ItemsSource = _active;
        AboutVersion.Text = $"DropWith {typeof(MainWindow).Assembly.GetName().Version?.ToString(3)}";
        AddHandler(DragDrop.DragOverEvent, OnDragOver);
        AddHandler(DragDrop.DragEnterEvent, (_, _) => SetDragging(true));
        AddHandler(DragDrop.DragLeaveEvent, (_, _) => SetDragging(false));
        AddHandler(DragDrop.DropEvent, OnDrop);
        var started = false;
        Opened += async (_, _) =>
        {
            // A janela volta a abrir-se depois de escondida; o dispositivo arranca uma vez.
            if (started) return;
            started = true;
            await StartNode();
        };
        Closing += OnClosing;
    }

    /// <summary>
    /// Fechar a janela esconde-a e a app continua a receber (ha um icone na
    /// barra de menus ou na area de notificacao para a reabrir e para sair).
    /// </summary>
    public bool StayInBackground { get; init; }

    /// <summary>O utilizador escolheu sair de vez.</summary>
    public event Action? QuitRequested;

    private bool _shuttingDown;

    private static string TrayHintMarker => Path.Combine(Program.DataDir, "tray-hint-shown");

    private async void OnClosing(object? sender, WindowClosingEventArgs e)
    {
        if (!StayInBackground || _shuttingDown)
        {
            Shutdown();
            return;
        }
        e.Cancel = true;
        if (!File.Exists(TrayHintMarker))
        {
            // So na primeira vez: explica para onde a app foi.
            try
            {
                Directory.CreateDirectory(Program.DataDir);
                File.WriteAllText(TrayHintMarker, "");
            }
            catch (IOException)
            {
                // Volta a explicar da proxima vez.
            }
            var where = OperatingSystem.IsMacOS() ? "na barra de menus" : "na área de notificação";
            var answer = await Show(new Dialog("O DropWith continua a receber")
                .Text($"Com a janela fechada, o DropWith fica {where} e continua a receber ficheiros. Para o terminar, use \"Sair\" nesse ícone.")
                .Button("quit", "Sair agora")
                .Button("stay", "Continuar a receber", primary: true));
            if (answer == "quit")
            {
                QuitRequested?.Invoke();
                return;
            }
        }
        Hide();
    }

    private readonly HashSet<Transfer> _announced = [];
    private Transfer? _toastTransfer;
    private DispatcherTimer? _toastTimer;

    /// <summary>Aviso curto no canto da janela; com [received], oferece abrir a pasta.</summary>
    private void ShowToast(string title, string body, Transfer? received)
    {
        ToastTitle.Text = title;
        ToastBody.Text = body;
        _toastTransfer = received;
        ToastAction.IsVisible = received is { Saved.Count: > 0 };
        ToastIcon.Data = global::Dropwith.Desktop.Icon.Named(received is null ? "IconCircleX" : "IconCircleCheck");
        ToastIcon.Foreground = Brush(received is null ? "DwError" : "DwSuccess");
        Toast.Classes.Add("open");
        _toastTimer?.Stop();
        _toastTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(6) };
        _toastTimer.Tick += (_, _) =>
        {
            _toastTimer?.Stop();
            Toast.Classes.Remove("open");
        };
        _toastTimer.Start();
    }

    private void OnToastAction(object? sender, RoutedEventArgs e)
    {
        Toast.Classes.Remove("open");
        if (_toastTransfer is { } transfer)
        {
            OpenFolder(Path.GetDirectoryName(transfer.Saved.FirstOrDefault()) ?? _node?.SaveDir ?? DefaultSaveDir);
        }
    }

    /// <summary>
    /// Um pedido chegou sem a janela a frente: notificacao do sistema e, se
    /// nao houver (ou nao estiver autorizada), a janela aparece.
    /// </summary>
    private void Alert(string title, string body)
    {
        NativeNotifier.RequestAttention(this);
        if (!NativeNotifier.Show(title, body) && !IsVisible) BringToFront();
    }

    /// <summary>Mostra a janela e passa-a para a frente.</summary>
    public void BringToFront()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    /// <summary>Para o dispositivo (diz "adeus" a rede) antes de a app terminar.</summary>
    public void Shutdown()
    {
        _shuttingDown = true;
        var node = _node;
        _node = null;
        if (node is not null) Task.Run(async () => await node.DisposeAsync()).Wait(TimeSpan.FromSeconds(2));
    }

    public static string DefaultSaveDir { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "Dropwith");

    /// <summary>A zona de largar acende enquanto ha ficheiros a pairar sobre a janela.</summary>
    private void SetDragging(bool dragging)
    {
        DropZone.Classes.Set("dragging", dragging);
        var sendable = _peers.Where(p => p.CanSend).ToList();
        DropTitle.Text = !dragging
            ? "Arraste ficheiros ou pastas para aqui"
            : sendable.Count switch
            {
                0 => "Nenhum dispositivo disponível para receber",
                1 => $"Largue para enviar para {sendable[0].Name}",
                _ => "Largue em cima de um dispositivo",
            };
        DropSubtitle.Text = dragging && sendable.Count > 1
            ? "ou aqui, para escolher a seguir."
            : "ou escolha-os e diga para que dispositivo vão.";
        if (!dragging)
        {
            foreach (var peer in _peers) peer.SetDrag(false, false);
        }
        if (dragging && !PageHome.IsVisible) NavHome.IsChecked = true;
    }

    private void OnNavigate(object? sender, RoutedEventArgs e)
    {
        // Durante a construcao da janela as paginas ainda nao existem.
        if (PageSettings is null) return;
        PageHome.IsVisible = NavHome.IsChecked == true;
        PageTransfers.IsVisible = NavTransfers.IsChecked == true;
        PageSettings.IsVisible = NavSettings.IsChecked == true;
    }

    private async Task StartNode()
    {
        SelfName.Text = "A iniciar…";
        var node = _createNode();
        node.Changed += QueueRefresh;
        try
        {
            await Task.Run(node.StartAsync);
        }
        catch (Exception e)
        {
            SelfName.Text = "Não foi possível iniciar";
            SelfState.Text = $"Não foi possível iniciar: {e.Message}";
            ReadyDot.Fill = Brush("DwError");
            NoPeersTitle.Text = "O DropWith não arrancou";
            NoPeersHint.Text = e.Message;
            return;
        }
        _node = node;
        RenameButton.IsEnabled = true;
        AddButton.IsEnabled = true;
        ChooseFilesButton.IsEnabled = true;
        ChooseFolderButton.IsEnabled = true;
        SaveFolder.Text = node.SaveDir;
        QuitCard.IsVisible = StayInBackground;
        Refresh();
    }

    private void QueueRefresh()
    {
        Dispatcher.UIThread.Post(() =>
        {
            if (_refreshQueued) return;
            _refreshQueued = true;
            Dispatcher.UIThread.Post(
                () =>
                {
                    _refreshQueued = false;
                    Refresh();
                },
                DispatcherPriority.Background);
        });
    }

    // ------------------------------------------------------------- actualizacao

    private void Refresh()
    {
        var node = _node;
        if (node is null) return;

        SelfName.Text = node.Name;
        var addresses = DropNode.LocalAddresses();
        var online = addresses.Count > 0;
        SelfAddress.Text = online
            ? string.Join("  ·  ", addresses.Select(a => $"{a}:{node.Port}"))
            : "Sem ligação à rede";
        SelfState.Text = online ? $"Pronto a transferir · {node.Name}" : "Sem ligação à rede";
        ReadyDot.Fill = Brush(online ? "DwSuccess" : "DwWarning");
        NetIcon.Data = global::Dropwith.Desktop.Icon.Named(online ? "IconWifi" : "IconWifiOff");
        NetState.Text = online ? "Visível na rede" : "Sem rede";
        SelfWarning.IsVisible = node.DiscoveryError is not null;
        SelfWarning.Text = "A procura automática não arrancou. Use \"Adicionar por endereço\".";

        var views = node.Peers;
        if (!views.Select(v => v.Id).SequenceEqual(_peers.Select(p => p.Id)))
        {
            var known = _peers.ToDictionary(p => p.Id);
            _peers.Clear();
            foreach (var view in views) _peers.Add(known.GetValueOrDefault(view.Id) ?? new PeerRow(view.Id));
        }
        for (var i = 0; i < views.Count; i++) _peers[i].Update(views[i]);
        NoPeers.IsVisible = views.Count == 0;
        // O sinal so irradia enquanto a procura esta mesmo activa.
        var searching = online && node.DiscoveryError is null;
        NoPeers.Classes.Set("searching", searching && views.Count == 0);
        NoPeersTitle.Text = searching ? "À procura de dispositivos…" : "Nenhum dispositivo encontrado";
        NoPeersHint.Text = searching
            ? "Abra o DropWith no outro dispositivo, ligado à mesma rede."
            : online
                ? "A procura automática não está disponível nesta rede. Use \"Adicionar por endereço\"."
                : "Ligue este computador à rede para encontrar outros dispositivos.";

        var transfers = node.Transfers;
        if (!transfers.SequenceEqual(_transfers.Select(t => t.Transfer)))
        {
            var known = _transfers.ToDictionary(t => t.Transfer);
            _transfers.Clear();
            foreach (var transfer in transfers)
            {
                _transfers.Add(known.GetValueOrDefault(transfer) ?? new TransferRow(transfer));
            }
        }
        foreach (var row in _transfers) row.Update();
        var active = _transfers.Where(r => r.Active).ToList();
        if (!active.SequenceEqual(_active))
        {
            _active.Clear();
            foreach (var row in active) _active.Add(row);
        }
        ActiveHeader.IsVisible = active.Count > 0;
        ActiveBadge.IsVisible = active.Count > 0;
        ActiveCount.Text = active.Count.ToString();
        NoTransfers.IsVisible = transfers.Count == 0;
        ClearButton.IsVisible = transfers.Any(t => !t.Active);

        var pairs = node.PendingPairs;
        // Com a janela escondida ou atras de outras, o aviso e do sistema.
        var away = StayInBackground && (!IsVisible || !IsActive);
        foreach (var transfer in transfers)
        {
            if (transfer.Outgoing || transfer.Active || !_announced.Add(transfer)) continue;
            if (transfer.State is not (TransferState.Done or TransferState.Failed)) continue;
            var done = transfer.State == TransferState.Done;
            var title = done ? $"Recebido de {transfer.PeerName}" : $"Falhou a receção de {transfer.PeerName}";
            var body = done ? Format.FilesSummary(transfer) : Format.ErrorText(transfer.Error);
            // Dentro da janela sempre; fora dela, tambem pelo sistema.
            ShowToast(title, body, done ? transfer : null);
            if (away) NativeNotifier.Show(title, body);
        }
        if (away)
        {
            foreach (var pair in pairs.Where(p => !_pairDialogs.ContainsKey(p)))
            {
                Alert($"{pair.Device.Name} quer emparelhar", "Abra o DropWith para comparar o código.");
            }
            foreach (var offer in node.PendingOffers.Where(o => !_offerDialogs.ContainsKey(o)))
            {
                Alert($"{offer.Transfer.PeerName} quer enviar", Format.FilesSummary(offer.Transfer));
            }
        }
        foreach (var pair in pairs)
        {
            if (!_pairDialogs.ContainsKey(pair)) _ = AskIncomingPair(node, pair);
        }
        foreach (var (pair, dialog) in _pairDialogs.ToArray())
        {
            // Cancelado ou expirado do outro lado.
            if (!pairs.Contains(pair)) dialog.Close();
        }
        var offers = node.PendingOffers;
        foreach (var offer in offers)
        {
            if (!_offerDialogs.ContainsKey(offer)) _ = AskIncomingOffer(node, offer);
        }
        foreach (var (offer, dialog) in _offerDialogs.ToArray())
        {
            if (!offers.Contains(offer)) dialog.Close();
        }
    }

    // ----------------------------------------------------------------- dialogos

    private async Task<string?> Show(Dialog dialog)
    {
        await _dialogTurn.WaitAsync();
        try
        {
            // Pode ter sido fechado enquanto esperava pela vez.
            if (dialog.Result.Task.IsCompleted) return await dialog.Result.Task;
            DialogTitle.Text = dialog.Title;
            DialogBody.Children.Clear();
            DialogBody.Children.AddRange(dialog.Body);
            DialogButtons.Children.Clear();
            foreach (var (id, label, primary) in dialog.Buttons)
            {
                var button = new Button { Content = label, IsDefault = primary };
                if (primary) button.Classes.Add("primary");
                button.Click += (_, _) => dialog.Close(id);
                DialogButtons.Children.Add(button);
            }
            Overlay.Classes.Add("open");
            dialog.Body.OfType<TextBox>().FirstOrDefault()?.Focus();
            return await dialog.Result.Task;
        }
        finally
        {
            Overlay.Classes.Remove("open");
            DialogTitle.Text = "";
            DialogBody.Children.Clear();
            DialogButtons.Children.Clear();
            _dialogTurn.Release();
        }
    }

    private Task Message(string title, string text) =>
        Show(new Dialog(title).Text(text).Button("ok", "OK", primary: true));

    /// <summary>Dialogo com um campo de texto. Devolve null se for cancelado.</summary>
    private async Task<string?> Prompt(string title, string hint, string initial, string confirm)
    {
        var box = new TextBox { Text = initial, PlaceholderText = hint };
        var dialog = new Dialog(title).Button("cancel", "Cancelar").Button("ok", confirm, primary: true);
        dialog.Body.Add(box);
        return await Show(dialog) == "ok" ? box.Text?.Trim() : null;
    }

    private async Task AskIncomingPair(DropNode node, IncomingPair pair)
    {
        var dialog = new Dialog($"Emparelhar com {pair.Device.Name}?")
            .Text($"{Format.PlatformLabel(pair.Device.Platform)} · {pair.Address}", dim: true)
            .Text("Confirme que o outro dispositivo mostra este código:")
            .Code(pair.Code ?? "000000")
            .Button("no", "Não coincide")
            .Button("yes", "Coincide", primary: true);
        _pairDialogs[pair] = dialog;
        var answer = await Show(dialog);
        if (answer == "yes") node.AcceptPair(pair);
        else if (answer == "no") node.RejectPair(pair);
        // A entrada fica ate o pedido deixar de estar pendente, para nao voltar a perguntar.
        Dispatcher.UIThread.Post(() =>
        {
            if (!node.PendingPairs.Contains(pair)) _pairDialogs.Remove(pair);
        }, DispatcherPriority.Background);
    }

    private async Task AskIncomingOffer(DropNode node, IncomingOffer offer)
    {
        var transfer = offer.Transfer;
        var dialog = new Dialog($"{transfer.PeerName} quer enviar")
            .Text($"{transfer.Files.Count} {(transfer.Files.Count == 1 ? "ficheiro" : "ficheiros")} · {Format.Size(transfer.Total)}");
        foreach (var file in transfer.Files.Take(8))
        {
            dialog.Text($"{file.Name}  ({Format.Size(file.Size)})", dim: true);
        }
        if (transfer.Files.Count > 8) dialog.Text($"… e mais {transfer.Files.Count - 8}", dim: true);
        dialog.Text($"Ficam em {node.SaveDir}", dim: true).Button("no", "Recusar").Button("yes", "Aceitar", primary: true);
        var always = new CheckBox
        {
            Content = "Aceitar automaticamente deste dispositivo",
            Margin = new Thickness(0, 4, 0, 0),
        };
        ToolTip.SetTip(always, "Os próximos envios entram sem perguntar. Pode desligar no menu do dispositivo.");
        dialog.Body.Add(always);
        _offerDialogs[offer] = dialog;
        var answer = await Show(dialog);
        if (answer == "yes" && always.IsChecked == true) node.SetAutoAccept(transfer.PeerId, true);
        if (answer == "yes") node.AcceptOffer(offer);
        else if (answer == "no") node.DeclineOffer(offer);
        _offerDialogs.Remove(offer);
    }

    // -------------------------------------------------------------------- accoes

    private static PeerRow? PeerOf(object? source)
    {
        for (var control = source as StyledElement; control is not null; control = control.Parent)
        {
            if (control.DataContext is PeerRow row) return row;
        }
        return null;
    }

    private async void OnRename(object? sender, RoutedEventArgs e)
    {
        if (_node is not { } node) return;
        var name = await Prompt("Nome deste dispositivo", "Nome", node.Name, "Guardar");
        if (!string.IsNullOrWhiteSpace(name)) node.SetName(name);
    }

    /// <summary>"192.168.1.5" ou "192.168.1.5:48321".</summary>
    public static (string Host, int Port)? ParseAddress(string? text)
    {
        var value = (text ?? "").Trim();
        if (value.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) value = value[8..];
        value = value.TrimEnd('/');
        if (value.Length == 0 || value.Any(char.IsWhiteSpace)) return null;
        var colon = value.LastIndexOf(':');
        if (colon < 0) return (value, DropNode.DefaultPort);
        if (colon == 0 || !int.TryParse(value[(colon + 1)..], out var port) || port is < 1 or > 65535) return null;
        return (value[..colon], port);
    }

    private async void OnAddByAddress(object? sender, RoutedEventArgs e)
    {
        if (_node is not { } node) return;
        var text = await Prompt(
            "Adicionar por endereço", "192.168.1.20:48321", "", "Adicionar");
        if (text is null) return;
        if (ParseAddress(text) is not { } address)
        {
            await Message("Endereço inválido", "Escreva o endereço mostrado no outro dispositivo, por exemplo 192.168.1.20:48321.");
            return;
        }
        try
        {
            await node.AddByAddress(address.Host, address.Port);
        }
        catch (Exception error)
        {
            await Message("Não foi possível adicionar", Format.ErrorText(DropNode.ErrorCode(error)));
        }
    }

    private async void OnPair(object? sender, RoutedEventArgs e)
    {
        if (_node is not { } node || PeerOf(sender)?.View is not { Host: { } host, Port: { } port } view) return;
        OutgoingPair pair;
        try
        {
            pair = await node.StartPairing(host, port);
        }
        catch (Exception error)
        {
            await Message("Não foi possível emparelhar", Format.ErrorText(DropNode.ErrorCode(error)));
            return;
        }
        var compare = new Dialog($"Emparelhar com {view.Name}")
            .Text("Confirme que o outro dispositivo mostra este código:")
            .Code(pair.Code)
            .Button("no", "Não coincide")
            .Button("yes", "Coincide", primary: true);
        if (await Show(compare) != "yes")
        {
            await node.CancelPairing(pair);
            return;
        }
        var waiting = new Dialog($"Emparelhar com {view.Name}")
            .Text("À espera da confirmação no outro dispositivo…")
            .Code(pair.Code)
            .Button("cancel", "Cancelar");
        var confirm = node.ConfirmPairing(pair);
        _ = confirm.ContinueWith(_ => waiting.Close("done"), TaskScheduler.Default);
        if (await Show(waiting) == "cancel")
        {
            await node.CancelPairing(pair);
            return;
        }
        if (!await confirm)
        {
            await Message("Não emparelhado", "O outro dispositivo recusou ou o pedido expirou.");
        }
    }

    private async void OnForget(object? sender, RoutedEventArgs e)
    {
        if (_node is not { } node || PeerOf(sender) is not { } row) return;
        var dialog = new Dialog($"Esquecer {row.Name}?")
            .Text("Deixa de poder enviar e receber deste dispositivo até emparelhar de novo.")
            .Button("no", "Cancelar")
            .Button("yes", "Esquecer", primary: true);
        if (await Show(dialog) == "yes") node.Forget(row.Id);
    }

    private async void OnSendFiles(object? sender, RoutedEventArgs e)
    {
        if (PeerOf(sender) is not { } row) return;
        var picked = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = $"Enviar para {row.Name}",
            AllowMultiple = true,
        });
        await Send(row.Id, picked.Select(f => f.TryGetLocalPath()));
    }

    private async void OnSendFolder(object? sender, RoutedEventArgs e)
    {
        if (PeerOf(sender) is not { } row) return;
        var picked = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
        {
            Title = $"Enviar pasta para {row.Name}",
            AllowMultiple = false,
        });
        await Send(row.Id, picked.Select(f => f.TryGetLocalPath()));
    }

    /// <summary>
    /// Para que dispositivo vao os ficheiros quando nao foi indicado nenhum:
    /// o unico disponivel, ou o que o utilizador escolher.
    /// </summary>
    private async Task<PeerRow?> PickTarget()
    {
        var sendable = _peers.Where(p => p.CanSend).ToList();
        if (sendable.Count == 1) return sendable[0];
        if (sendable.Count == 0)
        {
            await Message(
                "Nenhum dispositivo disponível",
                _peers.Any(p => p.Trusted)
                    ? "Os dispositivos emparelhados estão fora da rede. Abra o DropWith no outro dispositivo."
                    : "Emparelhe primeiro com um dispositivo da lista.");
            return null;
        }
        var dialog = new Dialog("Enviar para…").Button("cancel", "Cancelar");
        foreach (var peer in sendable)
        {
            var choice = new Button
            {
                Content = peer.Name,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
            };
            choice.Click += (_, _) => dialog.Close(peer.Id);
            dialog.Body.Add(choice);
        }
        var id = await Show(dialog);
        return sendable.FirstOrDefault(p => p.Id == id);
    }

    private async void OnChooseFiles(object? sender, RoutedEventArgs e)
    {
        var picked = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Enviar ficheiros",
            AllowMultiple = true,
        });
        if (picked.Count == 0 || await PickTarget() is not { } target) return;
        await Send(target.Id, picked.Select(f => f.TryGetLocalPath()));
    }

    private async void OnChooseFolder(object? sender, RoutedEventArgs e)
    {
        var picked = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
        {
            Title = "Enviar pasta",
            AllowMultiple = false,
        });
        if (picked.Count == 0 || await PickTarget() is not { } target) return;
        await Send(target.Id, picked.Select(f => f.TryGetLocalPath()));
    }

    private void OnQuit(object? sender, RoutedEventArgs e) => QuitRequested?.Invoke();

    private void OnToggleAutoAccept(object? sender, RoutedEventArgs e)
    {
        if (_node is { } node && PeerOf(sender) is { } row) node.SetAutoAccept(row.Id, !row.AutoAccept);
    }

    public const string RepositoryUrl = "https://github.com/armandopaulodev/dropwith";

    private async void OnOpenRepository(object? sender, RoutedEventArgs e)
    {
        try
        {
            if (!await Launcher.LaunchUriAsync(new Uri(RepositoryUrl))) await Message("GitHub", RepositoryUrl);
        }
        catch (Exception)
        {
            await Message("GitHub", RepositoryUrl);
        }
    }

    private void OnOpenSaveFolder(object? sender, RoutedEventArgs e) =>
        OpenFolder(_node?.SaveDir ?? DefaultSaveDir);

    private async void OpenFolder(string folder)
    {
        try
        {
            Directory.CreateDirectory(folder);
            Process.Start(new ProcessStartInfo(folder) { UseShellExecute = true });
        }
        catch (Exception)
        {
            await Message("Pasta", folder);
        }
    }

    private static IBrush? Brush(string key) =>
        Application.Current is { } app && app.TryFindResource(key, app.ActualThemeVariant, out var value)
            ? value as IBrush
            : null;

    private async Task Send(string peerId, IEnumerable<string?> paths)
    {
        if (_node is not { } node) return;
        var local = paths.OfType<string>().ToList();
        if (local.Count == 0) return;
        try
        {
            // Uma pasta grande demora a percorrer: fora da thread da interface.
            var items = await Task.Run(() => SendFiles.Collect(local));
            if (items.Count == 0)
            {
                await Message("Nada para enviar", "A pasta escolhida não tem ficheiros.");
                return;
            }
            node.SendFiles(peerId, items);
        }
        catch (Exception error)
        {
            await Message("Não foi possível enviar", Format.ErrorText(DropNode.ErrorCode(error)));
        }
    }

    private void OnDragOver(object? sender, DragEventArgs e)
    {
        var files = e.DataTransfer.Contains(DataFormat.File);
        e.DragEffects = files ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
        if (!files) return;
        // Os dispositivos que podem receber ficam marcados; o que esta por
        // baixo do cursor acende.
        var over = PeerOf(e.Source);
        foreach (var peer in _peers) peer.SetDrag(true, ReferenceEquals(peer, over));
    }

    private async void OnDrop(object? sender, DragEventArgs e)
    {
        e.Handled = true;
        SetDragging(false);
        var paths = e.DataTransfer.TryGetFiles()?.Select(f => f.TryGetLocalPath()).ToList();
        if (paths is not { Count: > 0 }) return;
        // Largado em cima de um dispositivo vai para esse; senao pergunta-se.
        var target = PeerOf(e.Source);
        if (target is not { CanSend: true }) target = await PickTarget();
        if (target is null) return;
        await Send(target.Id, paths);
    }

    private void OnCancelTransfer(object? sender, RoutedEventArgs e)
    {
        if ((sender as Control)?.DataContext is TransferRow row) _node?.CancelTransfer(row.Transfer);
    }

    private void OnClearFinished(object? sender, RoutedEventArgs e) => _node?.ClearFinished();

    private void OnOpenFolder(object? sender, RoutedEventArgs e)
    {
        if ((sender as Control)?.DataContext is not TransferRow row) return;
        OpenFolder(Path.GetDirectoryName(row.Transfer.Saved.FirstOrDefault()) ?? _node?.SaveDir ?? DefaultSaveDir);
    }
}
