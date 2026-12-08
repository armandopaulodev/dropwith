using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Dropwith.Core;

namespace Dropwith.Desktop;

public abstract class Row : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;

    protected void Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    protected void Notify(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// <summary>Pincel do tema actual (Tokens.axaml), por nome.</summary>
    protected static IBrush? Brush(string key) =>
        Application.Current is { } app && app.TryFindResource(key, app.ActualThemeVariant, out var value)
            ? value as IBrush
            : null;
}

/// <summary>Linha de um dispositivo na lista.</summary>
public sealed class PeerRow(string id) : Row
{
    private string _name = "";
    private string _status = "";
    private Geometry? _platformIcon;
    private IBrush? _statusBrush;
    private bool _trusted;
    private bool _canPair;
    private bool _canSend;
    private bool _autoAccept;
    private bool _droppable;
    private bool _dropTarget;
    private string _baseStatus = "";

    public string Id { get; } = id;
    public PeerView? View { get; private set; }

    public string Name { get => _name; private set => Set(ref _name, value); }
    public string Status { get => _status; private set => Set(ref _status, value); }
    public Geometry? PlatformIcon { get => _platformIcon; private set => Set(ref _platformIcon, value); }
    public IBrush? StatusBrush { get => _statusBrush; private set => Set(ref _statusBrush, value); }
    public bool Trusted { get => _trusted; private set => Set(ref _trusted, value); }
    public bool CanPair { get => _canPair; private set => Set(ref _canPair, value); }
    public bool CanSend { get => _canSend; private set => Set(ref _canSend, value); }
    public bool AutoAccept { get => _autoAccept; private set => Set(ref _autoAccept, value); }

    public string AutoLabel => AutoAccept ? "Deixar de aceitar automaticamente" : "Aceitar automaticamente";

    /// <summary>Ha ficheiros a ser arrastados e este dispositivo pode recebe-los.</summary>
    public bool Droppable { get => _droppable; private set => Set(ref _droppable, value); }

    /// <summary>Os ficheiros arrastados estao por cima deste dispositivo.</summary>
    public bool DropTarget { get => _dropTarget; private set => Set(ref _dropTarget, value); }

    public void SetDrag(bool dragging, bool over)
    {
        Droppable = dragging && CanSend;
        DropTarget = Droppable && over;
        Status = DropTarget ? "Largue para enviar para este dispositivo" : _baseStatus;
    }

    public void Update(PeerView view)
    {
        View = view;
        Name = view.Name;
        PlatformIcon = Icon.Named(view.Platform is "android" or "ios" ? "IconSmartphone" : "IconLaptop");
        Trusted = view.Trusted;
        var reachable = view.Online && view.Host is not null && view.Port is not null;
        CanPair = reachable && (!view.Trusted || view.FingerprintMismatch);
        CanSend = view.Trusted && view.Online && !view.FingerprintMismatch;
        if (AutoAccept != view.AutoAccept)
        {
            AutoAccept = view.AutoAccept;
            Notify(nameof(AutoLabel));
        }
        var platform = Format.PlatformLabel(view.Platform);
        var auto = view.AutoAccept ? " · Aceita automaticamente" : "";
        // O estado nunca depende so da cor: ha sempre um texto ao lado.
        (_baseStatus, StatusBrush) = view switch
        {
            { FingerprintMismatch: true } =>
                ("Identidade diferente da emparelhada. Só emparelhe de novo se o reinstalou.", Brush("DwError")),
            { Trusted: true, Online: true } => ($"{platform} · Emparelhado · Disponível{auto}", Brush("DwSuccess")),
            { Trusted: true } => ($"{platform} · Emparelhado · Fora da rede{auto}", Brush("DwDisabled")),
            _ => ($"{platform} · Disponível · Por emparelhar", Brush("DwAccent")),
        };
        if (!DropTarget) Status = _baseStatus;
    }
}

/// <summary>Linha de uma transferencia.</summary>
public sealed class TransferRow(Transfer transfer) : Row
{
    private string _status = "";
    private double _progress;
    private bool _active;
    private bool _waiting;
    private bool _canOpen;
    private bool _settled;
    private Geometry? _stateIcon;
    private IBrush? _stateBrush;
    private IBrush? _stateSoftBrush;

    // Velocidade medida a partir dos bytes realmente transferidos.
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private long _sampleBytes;
    private double _sampleSeconds;
    private double _speed;

    public Transfer Transfer { get; } = transfer;
    public string Title { get; } = Format.FilesSummary(transfer);

    public string Status { get => _status; private set => Set(ref _status, value); }
    public double Progress { get => _progress; private set => Set(ref _progress, value); }
    public bool Active { get => _active; private set => Set(ref _active, value); }
    public bool Waiting { get => _waiting; private set => Set(ref _waiting, value); }
    public bool CanOpen { get => _canOpen; private set => Set(ref _canOpen, value); }

    /// <summary>Terminou: o icone de estado entra com uma animacao curta.</summary>
    public bool Settled { get => _settled; private set => Set(ref _settled, value); }
    public Geometry? StateIcon { get => _stateIcon; private set => Set(ref _stateIcon, value); }
    public IBrush? StateBrush { get => _stateBrush; private set => Set(ref _stateBrush, value); }
    public IBrush? StateSoftBrush { get => _stateSoftBrush; private set => Set(ref _stateSoftBrush, value); }

    private void MeasureSpeed(long bytes)
    {
        var now = _clock.Elapsed.TotalSeconds;
        var elapsed = now - _sampleSeconds;
        if (elapsed < 0.5) return;
        var current = (bytes - _sampleBytes) / elapsed;
        // Media movel para o valor nao saltar a cada actualizacao.
        _speed = _speed <= 0 ? current : _speed * 0.6 + current * 0.4;
        _sampleBytes = bytes;
        _sampleSeconds = now;
    }

    public void Update()
    {
        var t = Transfer;
        var peer = t.PeerName;
        Active = t.Active;
        Waiting = t.State == TransferState.Waiting;
        Progress = t.Progress;
        CanOpen = !t.Outgoing && t.State == TransferState.Done && t.Saved.Count > 0;
        Settled = !t.Active;

        var (icon, brush) = t.State switch
        {
            TransferState.Done => ("IconCircleCheck", "DwSuccess"),
            TransferState.Failed => ("IconCircleX", "DwError"),
            TransferState.Declined or TransferState.Cancelled => ("IconX", "DwDisabled"),
            _ => (t.Outgoing ? "IconUpload" : "IconDownload", "DwAccent"),
        };
        StateIcon = Icon.Named(icon);
        StateBrush = Brush(brush);
        StateSoftBrush = Brush(t.State == TransferState.Done ? "DwGhost" : "DwAccentSoft");

        switch (t.State)
        {
            case TransferState.Waiting:
                Status = t.Outgoing ? $"À espera de {peer}…" : $"De {peer} · À espera da sua resposta";
                break;
            case TransferState.Transferring:
                var done = t.BytesDone;
                MeasureSpeed(done);
                var percent = t.Total == 0 ? 0 : (int)Math.Floor(100.0 * done / t.Total);
                var speed = _speed > 0 ? $" · {Format.Size((long)_speed)}/s" : "";
                Status = $"{(t.Outgoing ? $"A enviar para {peer}…" : $"A receber de {peer}…")} "
                    + $"{Format.Size(done)} de {Format.Size(t.Total)} · {percent}%{speed}";
                break;
            case TransferState.Done:
                Status = $"Transferência concluída · {(t.Outgoing ? $"Enviado para {peer}" : $"Recebido de {peer}")}";
                break;
            case TransferState.Declined:
                Status = t.Outgoing ? $"Recusada por {peer}" : $"De {peer} · Recusada";
                break;
            case TransferState.Cancelled:
                Status = $"Transferência cancelada · {(t.Outgoing ? $"Para {peer}" : $"De {peer}")}";
                break;
            default:
                Status = $"Transferência falhou · {Format.ErrorText(t.Error)}";
                break;
        }
    }
}
