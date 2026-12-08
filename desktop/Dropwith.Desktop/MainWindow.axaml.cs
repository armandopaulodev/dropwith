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
        AddHandler(DragDrop.DragOverEvent, OnDragOver);
        AddHandler(DragDrop.DropEvent, OnDrop);
        Opened += async (_, _) => await StartNode();
        Closing += (_, _) =>
        {
            var node = _node;
            _node = null;
            // Diz "adeus" a rede sem prender o fecho da janela.
            if (node is not null) Task.Run(async () => await node.DisposeAsync()).Wait(TimeSpan.FromSeconds(2));
        };
    }

    public static string DefaultSaveDir { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "Dropwith");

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
            SelfAddress.Text = e.Message;
            return;
        }
        _node = node;
        RenameButton.IsEnabled = true;
        AddButton.IsEnabled = true;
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
        SelfAddress.Text = addresses.Count == 0
            ? "Sem ligação à rede"
            : "Endereço: " + string.Join("  ·  ", addresses.Select(a => $"{a}:{node.Port}"));
        SelfWarning.IsVisible = node.DiscoveryError is not null;
        SelfWarning.Text = "A descoberta automática não arrancou. Use \"Adicionar por endereço\".";

        var views = node.Peers;
        if (!views.Select(v => v.Id).SequenceEqual(_peers.Select(p => p.Id)))
        {
            var known = _peers.ToDictionary(p => p.Id);
            _peers.Clear();
            foreach (var view in views) _peers.Add(known.GetValueOrDefault(view.Id) ?? new PeerRow(view.Id));
        }
        for (var i = 0; i < views.Count; i++) _peers[i].Update(views[i]);
        NoPeers.IsVisible = views.Count == 0;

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
        TransfersHeader.IsVisible = transfers.Count > 0;
        ClearButton.IsEnabled = transfers.Any(t => !t.Active);

        var pairs = node.PendingPairs;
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
                if (primary) button.Classes.Add("accent");
                button.Click += (_, _) => dialog.Close(id);
                DialogButtons.Children.Add(button);
            }
            Overlay.IsVisible = true;
            dialog.Body.OfType<TextBox>().FirstOrDefault()?.Focus();
            return await dialog.Result.Task;
        }
        finally
        {
            Overlay.IsVisible = false;
            DialogBody.Children.Clear();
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
        _offerDialogs[offer] = dialog;
        var answer = await Show(dialog);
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
        e.DragEffects = e.DataTransfer.Contains(DataFormat.File) ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    private async void OnDrop(object? sender, DragEventArgs e)
    {
        e.Handled = true;
        var paths = e.DataTransfer.TryGetFiles()?.Select(f => f.TryGetLocalPath()).ToList();
        if (paths is not { Count: > 0 }) return;
        // Largado em cima de um dispositivo, ou em qualquer lado se so houver um emparelhado.
        var target = PeerOf(e.Source);
        if (target is not { CanSend: true })
        {
            var sendable = _peers.Where(p => p.CanSend).ToList();
            target = sendable.Count == 1 ? sendable[0] : null;
        }
        if (target is null)
        {
            await Message("Para quem?", "Largue os ficheiros em cima de um dispositivo emparelhado.");
            return;
        }
        await Send(target.Id, paths);
    }

    private void OnCancelTransfer(object? sender, RoutedEventArgs e)
    {
        if ((sender as Control)?.DataContext is TransferRow row) _node?.CancelTransfer(row.Transfer);
    }

    private void OnClearFinished(object? sender, RoutedEventArgs e) => _node?.ClearFinished();

    private async void OnOpenFolder(object? sender, RoutedEventArgs e)
    {
        if ((sender as Control)?.DataContext is not TransferRow row) return;
        var folder = Path.GetDirectoryName(row.Transfer.Saved.FirstOrDefault()) ?? _node?.SaveDir ?? DefaultSaveDir;
        try
        {
            Process.Start(new ProcessStartInfo(folder) { UseShellExecute = true });
        }
        catch (Exception)
        {
            await Message("Pasta", folder);
        }
    }
}
