using System.ComponentModel;
using System.Runtime.CompilerServices;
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
}

/// <summary>Linha de um dispositivo na lista.</summary>
public sealed class PeerRow(string id) : Row
{
    private string _name = "";
    private string _platform = "";
    private string _status = "";
    private bool _trusted;
    private bool _canPair;
    private bool _canSend;

    public string Id { get; } = id;
    public PeerView? View { get; private set; }

    public string Name { get => _name; private set => Set(ref _name, value); }
    public string Platform { get => _platform; private set => Set(ref _platform, value); }
    public string Status { get => _status; private set => Set(ref _status, value); }
    public bool Trusted { get => _trusted; private set => Set(ref _trusted, value); }
    public bool CanPair { get => _canPair; private set { Set(ref _canPair, value); Raise(); } }
    public bool CanSend { get => _canSend; private set { Set(ref _canSend, value); Raise(); } }
    public bool HasActions => CanPair || CanSend;

    private bool _hadActions;

    private void Raise()
    {
        var has = HasActions;
        Set(ref _hadActions, has, nameof(HasActions));
    }

    public void Update(PeerView view)
    {
        View = view;
        Name = view.Name;
        Platform = Format.PlatformLabel(view.Platform);
        Trusted = view.Trusted;
        var reachable = view.Online && view.Host is not null && view.Port is not null;
        CanPair = reachable && (!view.Trusted || view.FingerprintMismatch);
        CanSend = view.Trusted && !view.FingerprintMismatch;
        Status = view switch
        {
            { FingerprintMismatch: true } =>
                "Atenção: este dispositivo mudou de identidade. Só emparelhe de novo se o reinstalou.",
            { Trusted: true, Online: true } => "Emparelhado · na rede",
            { Trusted: true } => "Emparelhado · fora da rede",
            _ => "Na rede · por emparelhar",
        };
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

    public Transfer Transfer { get; } = transfer;
    public string Arrow { get; } = transfer.Outgoing ? "↑" : "↓";
    public string Title { get; } = Format.FilesSummary(transfer);

    public string Status { get => _status; private set => Set(ref _status, value); }
    public double Progress { get => _progress; private set => Set(ref _progress, value); }
    public bool Active { get => _active; private set => Set(ref _active, value); }
    public bool Waiting { get => _waiting; private set => Set(ref _waiting, value); }
    public bool CanOpen { get => _canOpen; private set => Set(ref _canOpen, value); }

    public void Update()
    {
        var t = Transfer;
        var direction = t.Outgoing ? $"Para {t.PeerName}" : $"De {t.PeerName}";
        Active = t.Active;
        Waiting = t.State == TransferState.Waiting;
        Progress = t.Progress;
        CanOpen = !t.Outgoing && t.State == TransferState.Done && t.Saved.Count > 0;
        Status = direction + " · " + t.State switch
        {
            TransferState.Waiting => t.Outgoing ? "à espera de ser aceite" : "à espera da sua resposta",
            TransferState.Transferring => $"{Format.Size(t.BytesDone)} de {Format.Size(t.Total)}",
            TransferState.Done => t.Outgoing ? "enviado" : "recebido",
            TransferState.Declined => t.Outgoing ? "recusado pelo destino" : "recusado",
            TransferState.Cancelled => "cancelado",
            _ => Format.ErrorText(t.Error),
        };
    }
}
