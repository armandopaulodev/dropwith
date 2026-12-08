using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.DependencyInjection;

namespace Dropwith.Core;

public enum PairStatus { Started, AwaitingUser, Accepted, Rejected }

/// <summary>Pedido de emparelhamento recebido de outro dispositivo.</summary>
public sealed class IncomingPair
{
    internal IncomingPair(DeviceInfo device, IPAddress address, string commit, string nonce)
    {
        Device = device;
        Address = address;
        Commit = commit;
        Nonce = nonce;
    }

    public DeviceInfo Device { get; }
    public IPAddress Address { get; }
    public PairStatus Status { get; internal set; } = PairStatus.Started;

    /// <summary>Codigo de 6 digitos a comparar com o outro ecra.</summary>
    public string? Code { get; internal set; }

    internal string Commit { get; }
    internal string Nonce { get; }
    internal string? Token { get; set; }
    internal DateTime Created { get; } = DateTime.UtcNow;
}

/// <summary>Emparelhamento iniciado por este dispositivo.</summary>
public sealed class OutgoingPair
{
    internal OutgoingPair(DeviceInfo device, string host, string code, string token, PeerClient client)
    {
        Device = device;
        Host = host;
        Code = code;
        Token = token;
        Client = client;
    }

    public DeviceInfo Device { get; }
    public string Host { get; }
    public string Code { get; }
    internal string Token { get; }
    internal PeerClient Client { get; }
    internal CancellationTokenSource Cancel { get; } = new();
}

/// <summary>Oferta de ficheiros recebida, a espera de aceitar ou recusar.</summary>
public sealed class IncomingOffer
{
    internal IncomingOffer(Transfer transfer) => Transfer = transfer;

    public Transfer Transfer { get; }

    internal TaskCompletionSource<bool> Decision { get; } =
        new(TaskCreationOptions.RunContinuationsAsynchronously);
}

public sealed class NodeException(string code) : Exception($"NodeException({code})")
{
    public string Code { get; } = code;
}

/// <summary>
/// Um dispositivo Dropwith: anuncia-se na rede, escuta pedidos HTTPS e envia
/// ficheiros a dispositivos emparelhados. Fala o mesmo protocolo que
/// lib/src/core/node.dart (a app Android); qualquer alteracao ao protocolo
/// tem de ser feita nos dois lados.
/// </summary>
public sealed partial class DropNode : IAsyncDisposable
{
    public const int DefaultPort = Discovery.DefaultPort;
    private const string TmpName = ".dropwith-tmp";
    private static readonly TimeSpan PeerExpiry = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan Stale = TimeSpan.FromMinutes(2);

    [GeneratedRegex(@"^[a-z0-9]{8,40}\z")]
    private static partial Regex TidPattern();

    private sealed class Fail(int status, string code, JsonObject? extra = null) : Exception(code)
    {
        public int Status { get; } = status;
        public string Code { get; } = code;
        public JsonObject? Extra { get; } = extra;
    }

    private sealed class CancelledSignal : Exception;

    private sealed class IncomingFile(FileMeta meta, string part)
    {
        public FileMeta Meta { get; } = meta;
        public string Part { get; } = part;
        public IncrementalHash Hash { get; } = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        public long Received;
        public bool Busy;
    }

    private sealed class Incoming(Transfer transfer, TrustedPeer peer, string dir)
    {
        public Transfer Transfer { get; } = transfer;
        public TrustedPeer Peer { get; } = peer;
        public string Dir { get; } = dir;
        public Dictionary<string, IncomingFile> Files { get; } = [];
        public volatile bool Cancelled;
        public bool Finishing;
    }

    private sealed class Outgoing(Transfer transfer, TrustedPeer peer, IReadOnlyList<SendItem> items)
    {
        public Transfer Transfer { get; } = transfer;
        public TrustedPeer Peer { get; } = peer;
        public IReadOnlyList<SendItem> Items { get; } = items;
        public CancellationTokenSource Cancel { get; } = new();
        public bool Cancelled => Cancel.IsCancellationRequested;
    }

    private readonly Lock _gate = new();
    private readonly Store _store;
    private readonly string? _defaultName;
    private readonly List<Transfer> _transfers = [];
    private readonly Dictionary<string, SeenPeer> _seen = [];
    private readonly Dictionary<string, IncomingPair> _pairs = [];
    private readonly Dictionary<string, IncomingOffer> _offers = [];
    private readonly Dictionary<string, Incoming> _incoming = [];
    private readonly Dictionary<string, Outgoing> _outgoing = [];

    private Identity? _identity;
    private X509Certificate2? _certificate;
    private WebApplication? _server;
    private Discovery? _discovery;
    private Timer? _janitor;
    private int _notifyPending;
    private volatile bool _disposed;

    public DropNode(Store store, string saveDir, string? defaultName = null, string? platform = null)
    {
        _store = store;
        SaveDir = saveDir;
        _defaultName = defaultName;
        Platform = platform ?? CurrentPlatform();
    }

    public string SaveDir { get; }
    public string Platform { get; }
    public int PreferredPort { get; init; } = DefaultPort;
    public int DiscoveryPort { get; init; } = DefaultPort;
    public bool EnableDiscovery { get; init; } = true;

    /// <summary>Tempo que o destino tem para aceitar ou recusar uma oferta.</summary>
    public TimeSpan OfferTimeout { get; init; } = TimeSpan.FromSeconds(120);

    public string Name { get; private set; } = "Dispositivo";
    public int Port { get; private set; }
    public bool Started { get; private set; }

    /// <summary>Motivo pelo qual a descoberta automatica nao arrancou, se for o caso.</summary>
    public string? DiscoveryError { get; private set; }

    /// <summary>
    /// Algo mudou (dispositivos, pedidos, transferencias). Chamado em threads
    /// de trabalho: a interface tem de passar para a sua propria thread.
    /// </summary>
    public event Action? Changed;

    public Identity Identity => _identity ?? throw new InvalidOperationException("not started");

    public DeviceInfo Info => new(Identity.Id, Name, Platform, Port, Identity.Fingerprint);

    public static string CurrentPlatform() =>
        OperatingSystem.IsWindows() ? "windows"
        : OperatingSystem.IsMacOS() ? "macos"
        : OperatingSystem.IsLinux() ? "linux"
        : "other";

    /// <summary>Enderecos IPv4 deste computador na rede local.</summary>
    public static IReadOnlyList<string> LocalAddresses()
    {
        var list = new List<string>();
        try
        {
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.OperationalStatus != OperationalStatus.Up) continue;
                if (nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                foreach (var unicast in nic.GetIPProperties().UnicastAddresses)
                {
                    var address = unicast.Address;
                    if (address.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (IPAddress.IsLoopback(address)) continue;
                    // 169.254.x.x: sem DHCP, nao serve para outro dispositivo ligar.
                    if (address.GetAddressBytes() is [169, 254, ..]) continue;
                    list.Add(address.ToString());
                }
            }
        }
        catch (NetworkInformationException)
        {
            // Sem lista de interfaces.
        }
        return list;
    }

    public IReadOnlyList<Transfer> Transfers
    {
        get
        {
            lock (_gate) return _transfers.ToArray();
        }
    }

    public IReadOnlyList<IncomingPair> PendingPairs
    {
        get
        {
            lock (_gate) return _pairs.Values.Where(p => p.Status == PairStatus.AwaitingUser).ToArray();
        }
    }

    public IReadOnlyList<IncomingOffer> PendingOffers
    {
        get
        {
            lock (_gate) return _offers.Values.Where(o => !o.Decision.Task.IsCompleted).ToArray();
        }
    }

    public IReadOnlyList<PeerView> Peers
    {
        get
        {
            var list = new List<PeerView>();
            lock (_gate)
            {
                foreach (var id in _store.Trusted.Keys.Union(_seen.Keys).ToArray())
                {
                    _store.Trusted.TryGetValue(id, out var trusted);
                    _seen.TryGetValue(id, out var seen);
                    var mismatch = trusted is not null && seen is not null
                        && seen.Info.Fingerprint != trusted.Fingerprint;
                    var live = mismatch ? null : seen;
                    list.Add(new PeerView(
                        id,
                        live?.Info.Name ?? trusted?.Name ?? seen!.Info.Name,
                        live?.Info.Platform ?? trusted?.Platform ?? seen!.Info.Platform,
                        Online: seen is not null,
                        Trusted: trusted is not null,
                        FingerprintMismatch: mismatch,
                        live?.Address.ToString() ?? trusted?.Host,
                        live?.Info.Port ?? trusted?.Port,
                        AutoAccept: trusted?.AutoAccept ?? false));
                }
            }
            list.Sort((a, b) => a.Online != b.Online
                ? (a.Online ? -1 : 1)
                : string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
            return list;
        }
    }

    // ----------------------------------------------------------------- arranque

    public async Task StartAsync()
    {
        if (Started) return;
        _store.Load();
        if (_store.Identity is null)
        {
            _store.Identity = Identity.Generate();
            _store.Save();
        }
        _identity = _store.Identity;
        if (_store.Name is null)
        {
            // Guarda o nome inicial para que nao mude entre arranques.
            _store.Name = Names.Clean(_defaultName ?? Environment.MachineName);
            _store.Save();
        }
        Name = _store.Name;

        try
        {
            Directory.CreateDirectory(SaveDir);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Sem pasta de destino as transferencias recebidas falham com "storage".
        }
        DeleteQuietly(Path.Combine(SaveDir, TmpName));

        _certificate = _identity.LoadServerCertificate();
        try
        {
            _server = await StartServer(PreferredPort).ConfigureAwait(false);
        }
        catch (IOException)
        {
            // Porta ocupada: usa uma livre. A porta real vai no anuncio.
            _server = await StartServer(0).ConfigureAwait(false);
        }
        var address = _server.Services.GetRequiredService<IServer>()
            .Features.Get<IServerAddressesFeature>()!.Addresses.First();
        Port = new Uri(address).Port;

        if (EnableDiscovery)
        {
            var discovery = new Discovery(() => Info, DiscoveryPort);
            discovery.Received += OnAnnouncement;
            try
            {
                discovery.Start();
                _discovery = discovery;
            }
            catch (SocketException e)
            {
                DiscoveryError = e.Message;
            }
        }

        _janitor = new Timer(_ => Cleanup(), null, TimeSpan.FromSeconds(3), TimeSpan.FromSeconds(3));
        Started = true;
        Notify();
    }

    private async Task<WebApplication> StartServer(int port)
    {
        var builder = WebApplication.CreateEmptyBuilder(new WebApplicationOptions());
        builder.WebHost.UseKestrelCore().ConfigureKestrel(options =>
        {
            options.AddServerHeader = false;
            // Os ficheiros nao tem limite de tamanho nem de lentidao.
            options.Limits.MaxRequestBodySize = null;
            options.Limits.MinRequestBodyDataRate = null;
            options.Limits.MinResponseDataRate = null;
            options.Listen(IPAddress.Any, port, listen =>
            {
                listen.Protocols = HttpProtocols.Http1;
                listen.UseHttps(_certificate!);
            });
        });
        var app = builder.Build();
        app.Run(Handle);
        try
        {
            await app.StartAsync().ConfigureAwait(false);
        }
        catch
        {
            await app.DisposeAsync().ConfigureAwait(false);
            throw;
        }
        return app;
    }

    public async Task StopAsync()
    {
        if (!Started) return;
        Started = false;
        _janitor?.Dispose();
        _janitor = null;
        _discovery?.Dispose();
        _discovery = null;
        lock (_gate)
        {
            foreach (var outgoing in _outgoing.Values) outgoing.Cancel.Cancel();
            foreach (var offer in _offers.Values) offer.Decision.TrySetResult(false);
        }
        if (_server is not null)
        {
            // Ha pedidos longos (/offer): nao esperar por eles.
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(1));
            try
            {
                await _server.StopAsync(limit.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                // Ligacoes abortadas pelo limite.
            }
            await _server.DisposeAsync().ConfigureAwait(false);
            _server = null;
        }
        _certificate?.Dispose();
        _certificate = null;
    }

    public async ValueTask DisposeAsync()
    {
        _disposed = true;
        await StopAsync().ConfigureAwait(false);
    }

    private void Notify()
    {
        if (_disposed) return;
        try
        {
            Changed?.Invoke();
        }
        catch (Exception)
        {
            // Um erro na interface nunca pode parar o protocolo.
        }
    }

    /// <summary>Junta varias alteracoes rapidas (progresso) numa so notificacao.</summary>
    private void NotifySoon()
    {
        if (_disposed || Interlocked.Exchange(ref _notifyPending, 1) == 1) return;
        _ = Task.Delay(120).ContinueWith(_ =>
        {
            Interlocked.Exchange(ref _notifyPending, 0);
            Notify();
        }, TaskScheduler.Default);
    }

    public void SetName(string value)
    {
        lock (_gate)
        {
            Name = Names.Clean(value);
            _store.Name = Name;
            _store.Save();
        }
        _discovery?.Announce();
        Notify();
    }

    /// <summary>Tira da lista as transferencias que ja terminaram.</summary>
    public void ClearFinished()
    {
        lock (_gate) _transfers.RemoveAll(t => !t.Active);
        Notify();
    }

    /// <summary>Aceitar sem perguntar os ficheiros de um dispositivo emparelhado.</summary>
    public void SetAutoAccept(string peerId, bool enabled)
    {
        lock (_gate)
        {
            if (!_store.Trusted.TryGetValue(peerId, out var peer) || peer.AutoAccept == enabled) return;
            peer.AutoAccept = enabled;
            _store.Save();
        }
        Notify();
    }

    public void Forget(string peerId)
    {
        lock (_gate)
        {
            if (!_store.Trusted.Remove(peerId)) return;
            _store.Save();
        }
        Notify();
    }

    // --------------------------------------------------------------- descoberta

    private void OnAnnouncement(Announcement e)
    {
        var id = e.Info.Id;
        lock (_gate)
        {
            _seen.TryGetValue(id, out var known);
            if (e.Bye)
            {
                if (known is null || known.Manual) return;
                _seen.Remove(id);
            }
            else
            {
                var changed = known is null
                    || known.Info.Name != e.Info.Name
                    || known.Info.Port != e.Info.Port
                    || known.Info.Fingerprint != e.Info.Fingerprint
                    || !known.Address.Equals(e.Address);
                if (known is null)
                {
                    _seen[id] = new SeenPeer { Info = e.Info, Address = e.Address };
                }
                else
                {
                    known.Info = e.Info;
                    known.Address = e.Address;
                    known.LastSeen = DateTime.UtcNow;
                }
                if (!changed) return;
                if (_store.Trusted.TryGetValue(id, out var trusted)
                    && trusted.Fingerprint == e.Info.Fingerprint)
                {
                    trusted.Name = e.Info.Name;
                    trusted.Platform = e.Info.Platform;
                    trusted.Host = e.Address.ToString();
                    trusted.Port = e.Info.Port;
                    _store.Save();
                }
            }
        }
        Notify();
    }

    /// <summary>
    /// Adiciona um dispositivo pelo endereco, para redes onde o multicast esta
    /// bloqueado. Devolve o id do dispositivo encontrado.
    /// </summary>
    public async Task<string> AddByAddress(string host, int port)
    {
        using var client = new PeerClient(host, port);
        var device = DeviceInfo.FromJson(await client.Get("/info").ConfigureAwait(false));
        if (device is null || device.Fingerprint != client.SeenFingerprint)
        {
            throw new NodeException("bad_device");
        }
        if (device.Id == Identity.Id) throw new NodeException("self");
        if (!IPAddress.TryParse(host, out var address))
        {
            var resolved = await Dns.GetHostAddressesAsync(host, AddressFamily.InterNetwork).ConfigureAwait(false);
            address = resolved.FirstOrDefault() ?? throw new NodeException("connection");
        }
        lock (_gate)
        {
            _seen[device.Id] = new SeenPeer { Info = device, Address = address, Manual = true };
        }
        Notify();
        return device.Id;
    }

    private void Cleanup()
    {
        var now = DateTime.UtcNow;
        var changed = false;
        lock (_gate)
        {
            foreach (var (id, peer) in _seen.ToArray())
            {
                if (peer.Manual || now - peer.LastSeen <= PeerExpiry) continue;
                _seen.Remove(id);
                changed = true;
            }
            foreach (var (id, pair) in _pairs.ToArray())
            {
                if (now - pair.Created <= Stale) continue;
                _pairs.Remove(id);
                changed |= pair.Status == PairStatus.AwaitingUser;
            }
            foreach (var incoming in _incoming.Values.ToArray())
            {
                if (now - incoming.Transfer.LastActivity <= Stale) continue;
                FailIncoming(incoming, "timeout");
                changed = true;
            }
        }
        if (changed) Notify();
    }

    // ------------------------------------------------------------ emparelhamento

    /// <summary>
    /// Inicia o emparelhamento com o dispositivo em host:port. O resultado traz
    /// o codigo a comparar; depois chama-se <see cref="ConfirmPairing"/>.
    /// </summary>
    public async Task<OutgoingPair> StartPairing(string host, int port)
    {
        var client = new PeerClient(host, port);
        try
        {
            var nonce = Pairing.NewNonce();
            var reply = await client.Post("/pair/start", new JsonObject
            {
                ["device"] = Info.ToJson(),
                ["commit"] = Pairing.CommitmentOf(nonce),
            }).ConfigureAwait(false);
            var device = DeviceInfo.FromJson(reply["device"]);
            var theirNonce = Json.String(reply["nonce"]);
            var seen = client.SeenFingerprint;
            if (device is null || theirNonce is null || !Names.Hex64().IsMatch(theirNonce) || seen is null)
            {
                throw new NodeException("bad_reply");
            }
            // Conta o certificado visto na ligacao, nao o que o JSON afirma.
            if (device.Fingerprint != seen) throw new NodeException("bad_device");
            client.Pin = seen;
            await client.Post("/pair/reveal", new JsonObject
            {
                ["id"] = Identity.Id,
                ["nonce"] = nonce,
            }).ConfigureAwait(false);
            var token = Pairing.SharedToken(seen, Identity.Fingerprint, theirNonce, nonce);
            client.SelfId = Identity.Id;
            client.Token = token;
            return new OutgoingPair(
                device,
                host,
                Pairing.ShortCode(seen, Identity.Fingerprint, theirNonce, nonce),
                token,
                client);
        }
        catch
        {
            client.Dispose();
            throw;
        }
    }

    /// <summary>
    /// O utilizador confirmou que o codigo coincide. Espera que o outro lado
    /// confirme tambem e guarda o dispositivo. Devolve false se foi recusado.
    /// </summary>
    public async Task<bool> ConfirmPairing(OutgoingPair pair)
    {
        var deadline = DateTime.UtcNow + Stale;
        var cancel = pair.Cancel.Token;
        try
        {
            while (!cancel.IsCancellationRequested && DateTime.UtcNow < deadline)
            {
                var reply = await pair.Client
                    .Get("/pair/status", new Dictionary<string, string> { ["id"] = Identity.Id }, cancel: cancel)
                    .ConfigureAwait(false);
                var status = Json.String(reply["status"]);
                if (status == "accepted")
                {
                    lock (_gate)
                    {
                        _store.Trusted[pair.Device.Id] = new TrustedPeer
                        {
                            Id = pair.Device.Id,
                            Name = pair.Device.Name,
                            Platform = pair.Device.Platform,
                            Fingerprint = pair.Device.Fingerprint,
                            Token = pair.Token,
                            Host = pair.Host,
                            Port = pair.Device.Port,
                        };
                        _store.Save();
                    }
                    Notify();
                    return true;
                }
                if (status == "rejected") return false;
                await Task.Delay(700, cancel).ConfigureAwait(false);
            }
            return false;
        }
        catch (PeerHttpException)
        {
            return false;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        finally
        {
            // Depois de um cancelamento, quem fecha o cliente e CancelPairing.
            if (!cancel.IsCancellationRequested) pair.Client.Dispose();
        }
    }

    public async Task CancelPairing(OutgoingPair pair)
    {
        pair.Cancel.Cancel();
        try
        {
            await pair.Client
                .Post("/pair/cancel", new JsonObject { ["id"] = Identity.Id }, TimeSpan.FromSeconds(4))
                .ConfigureAwait(false);
        }
        catch (Exception)
        {
            // O outro lado expira o pedido sozinho.
        }
        finally
        {
            pair.Client.Dispose();
        }
    }

    public void AcceptPair(IncomingPair pair)
    {
        lock (_gate)
        {
            if (pair.Status != PairStatus.AwaitingUser) return;
            pair.Status = PairStatus.Accepted;
            _store.Trusted[pair.Device.Id] = new TrustedPeer
            {
                Id = pair.Device.Id,
                Name = pair.Device.Name,
                Platform = pair.Device.Platform,
                Fingerprint = pair.Device.Fingerprint,
                Token = pair.Token!,
                Host = pair.Address.ToString(),
                Port = pair.Device.Port,
            };
            _store.Save();
        }
        Notify();
    }

    public void RejectPair(IncomingPair pair)
    {
        lock (_gate)
        {
            if (pair.Status != PairStatus.AwaitingUser) return;
            pair.Status = PairStatus.Rejected;
        }
        Notify();
    }

    // -------------------------------------------------------------------- envio

    /// <summary>Oferece os ficheiros ao dispositivo emparelhado e, se aceitar, envia.</summary>
    public Transfer SendFiles(string peerId, IReadOnlyList<SendItem> items)
    {
        if (items.Count == 0) throw new NodeException("no_files");
        var files = new List<FileMeta>();
        try
        {
            for (var i = 0; i < items.Count; i++)
            {
                files.Add(new FileMeta(
                    $"f{i}", Names.SanitizeRelativePath(items[i].Name), new FileInfo(items[i].Path).Length));
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new NodeException("file_read");
        }
        Outgoing outgoing;
        lock (_gate)
        {
            if (!_store.Trusted.TryGetValue(peerId, out var peer)) throw new NodeException("not_paired");
            var transfer = new Transfer(Hex.Random(8), peerId, peer.Name, outgoing: true, files);
            outgoing = new Outgoing(transfer, peer, items);
            _outgoing[transfer.Tid] = outgoing;
            _transfers.Insert(0, transfer);
        }
        Notify();
        _ = Task.Run(() => RunSend(outgoing));
        return outgoing.Transfer;
    }

    private PeerClient ClientFor(TrustedPeer peer)
    {
        string? host;
        int? port;
        lock (_gate)
        {
            if (_seen.TryGetValue(peer.Id, out var seen) && seen.Info.Fingerprint == peer.Fingerprint)
            {
                host = seen.Address.ToString();
                port = seen.Info.Port;
            }
            else
            {
                host = peer.Host;
                port = peer.Port;
            }
        }
        if (host is null || port is null) throw new NodeException("offline");
        return new PeerClient(host, port.Value, peer.Fingerprint, Identity.Id, peer.Token);
    }

    private async Task RunSend(Outgoing outgoing)
    {
        var transfer = outgoing.Transfer;
        var cancel = outgoing.Cancel.Token;
        PeerClient? client = null;
        try
        {
            client = ClientFor(outgoing.Peer);
            var reply = await client.Post(
                "/offer",
                new JsonObject
                {
                    ["tid"] = transfer.Tid,
                    ["files"] = new JsonArray([.. transfer.Files.Select(JsonNode (f) => f.ToJson())]),
                },
                OfferTimeout + TimeSpan.FromSeconds(10),
                cancel).ConfigureAwait(false);
            if (outgoing.Cancelled) throw new CancelledSignal();
            if (Json.Bool(reply["accepted"]) != true)
            {
                transfer.State = TransferState.Declined;
                return;
            }
            transfer.State = TransferState.Transferring;
            Notify();
            var hashes = new JsonObject();
            long done = 0;
            for (var i = 0; i < transfer.Files.Count; i++)
            {
                var meta = transfer.Files[i];
                hashes[meta.Id] = await SendOne(outgoing, client, meta, outgoing.Items[i].Path, done)
                    .ConfigureAwait(false);
                done += meta.Size;
            }
            if (outgoing.Cancelled) throw new CancelledSignal();
            await client.Post(
                "/finish",
                new JsonObject { ["tid"] = transfer.Tid, ["hashes"] = hashes },
                // O destino pode demorar a mover ficheiros grandes para a pasta
                // final (no Android e uma copia).
                TimeSpan.FromMinutes(10),
                cancel).ConfigureAwait(false);
            transfer.BytesDone = transfer.Total;
            transfer.State = TransferState.Done;
        }
        catch (CancelledSignal)
        {
            transfer.State = TransferState.Cancelled;
        }
        catch (Exception e)
        {
            if (outgoing.Cancelled)
            {
                transfer.State = TransferState.Cancelled;
            }
            else
            {
                transfer.Error = ErrorCode(e);
                transfer.State = TransferState.Failed;
            }
        }
        finally
        {
            client?.Dispose();
            lock (_gate) _outgoing.Remove(transfer.Tid);
            Notify();
        }
    }

    /// <summary>Codigo de erro (o mesmo vocabulario do lado Dart) para uma excepcao.</summary>
    public static string ErrorCode(Exception error)
    {
        switch (error)
        {
            case PeerHttpException http: return http.Code;
            case NodeException node: return node.Code;
            case TimeoutException: return "timeout";
        }
        for (var inner = error; inner is not null; inner = inner.InnerException)
        {
            if (inner is AuthenticationException) return "bad_certificate";
        }
        return error is HttpRequestException or IOException or SocketException ? "connection" : "other";
    }

    /// <summary>
    /// Envia um ficheiro, retomando do ponto onde o destino ficou se a ligacao
    /// cair. Devolve o SHA-256 do ficheiro.
    /// </summary>
    private async Task<string> SendOne(Outgoing outgoing, PeerClient client, FileMeta meta, string path, long done)
    {
        var transfer = outgoing.Transfer;
        var cancel = outgoing.Cancel.Token;
        var query = new Dictionary<string, string> { ["tid"] = transfer.Tid, ["fid"] = meta.Id };
        long offset = 0;
        var attempt = 0;
        using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        // O hash so e calculado durante o envio se nao houver retomas; com
        // retomas ha bytes repetidos, e o ficheiro e lido outra vez no fim.
        var clean = true;
        while (true)
        {
            if (outgoing.Cancelled) throw new CancelledSignal();
            transfer.BytesDone = done + offset;
            var hashing = clean;
            using var content = new FileRangeContent(path, offset, Math.Max(0, meta.Size - offset), chunk =>
            {
                if (hashing) hasher.AppendData(chunk.Span);
                transfer.AddBytes(chunk.Length);
                transfer.Touch();
                NotifySoon();
            });
            try
            {
                await client.Put(
                    "/file",
                    new Dictionary<string, string>(query) { ["offset"] = offset.ToString() },
                    content,
                    cancel).ConfigureAwait(false);
                if (clean) return Convert.ToHexStringLower(hasher.GetHashAndReset());
                return await HashFile(path, meta.Size, cancel).ConfigureAwait(false);
            }
            catch (Exception e)
            {
                if (outgoing.Cancelled) throw new CancelledSignal();
                if (content.FileError is not null) throw new NodeException("file_read");
                if (e is PeerHttpException http)
                {
                    if (http.Code == "cancelled") throw new CancelledSignal();
                    if (http.Code is not ("offset" or "busy")) throw;
                }
                if (++attempt > 4) throw;
                clean = false;
                await Task.Delay(TimeSpan.FromSeconds(attempt), cancel).ConfigureAwait(false);
                try
                {
                    var progress = await client.Get("/progress", query, cancel: cancel).ConfigureAwait(false);
                    var received = Json.Int(progress["received"]);
                    if (received is >= 0 && received <= meta.Size) offset = received.Value;
                }
                catch (PeerHttpException pe)
                {
                    if (pe.Code == "cancelled") throw new CancelledSignal();
                    throw;
                }
                catch (Exception) when (!outgoing.Cancelled)
                {
                    // Ainda sem ligacao: a proxima tentativa volta a perguntar.
                }
            }
        }
    }

    private static async Task<string> HashFile(string path, long size, CancellationToken cancel)
    {
        try
        {
            using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using var file = new FileStream(
                path, FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.Asynchronous | FileOptions.SequentialScan);
            var buffer = new byte[64 * 1024];
            var remaining = size;
            while (remaining > 0)
            {
                var read = await file
                    .ReadAsync(buffer.AsMemory(0, (int)Math.Min(buffer.Length, remaining)), cancel)
                    .ConfigureAwait(false);
                if (read == 0) break;
                hasher.AppendData(buffer, 0, read);
                remaining -= read;
            }
            return Convert.ToHexStringLower(hasher.GetHashAndReset());
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new NodeException("file_read");
        }
    }

    // ------------------------------------------------------- accoes do recetor

    public void AcceptOffer(IncomingOffer offer) => offer.Decision.TrySetResult(true);

    public void DeclineOffer(IncomingOffer offer) => offer.Decision.TrySetResult(false);

    /// <summary>
    /// Cancela uma transferencia em curso (enviada ou recebida) e avisa o outro
    /// dispositivo.
    /// </summary>
    public void CancelTransfer(Transfer transfer)
    {
        TrustedPeer? peer = null;
        lock (_gate)
        {
            if (!transfer.Active) return;
            if (_outgoing.TryGetValue(transfer.Tid, out var outgoing))
            {
                // Cancela tambem um /offer ainda a espera de resposta.
                outgoing.Cancel.Cancel();
                peer = outgoing.Peer;
            }
            else if (_offers.TryGetValue(transfer.Tid, out var offer) && !offer.Decision.Task.IsCompleted)
            {
                offer.Decision.TrySetResult(false);
                return;
            }
            else if (_incoming.TryGetValue(transfer.Tid, out var incoming))
            {
                peer = incoming.Peer;
                EndIncoming(incoming, TransferState.Cancelled);
            }
            transfer.State = TransferState.Cancelled;
        }
        Notify();
        if (peer is not null) _ = TellCancel(peer, transfer.Tid);
    }

    private async Task TellCancel(TrustedPeer peer, string tid)
    {
        try
        {
            using var client = ClientFor(peer);
            await client.Post("/cancel", new JsonObject { ["tid"] = tid }, TimeSpan.FromSeconds(5))
                .ConfigureAwait(false);
        }
        catch (Exception)
        {
            // O outro lado da pela falta quando a ligacao cair.
        }
    }

    /// <summary>Chamar com o _gate tomado.</summary>
    private void EndIncoming(Incoming incoming, TransferState state, string? error = null)
    {
        incoming.Cancelled = true;
        incoming.Transfer.Error = error;
        incoming.Transfer.State = state;
        _incoming.Remove(incoming.Transfer.Tid);
        // Um PUT ainda a escrever liberta o ficheiro pouco depois; no Windows nao
        // se apaga um ficheiro aberto, por isso a limpeza espera um momento.
        _ = Task.Delay(TimeSpan.FromSeconds(2))
            .ContinueWith(_ => DeleteQuietly(incoming.Dir), TaskScheduler.Default);
    }

    private void FailIncoming(Incoming incoming, string error)
    {
        lock (_gate) EndIncoming(incoming, TransferState.Failed, error);
    }

    // ----------------------------------------------------------------- servidor

    private async Task Handle(HttpContext context)
    {
        JsonObject result;
        var status = 200;
        try
        {
            result = await Route(context).ConfigureAwait(false);
        }
        catch (Fail e)
        {
            status = e.Status;
            result = e.Extra ?? [];
            result["error"] = e.Code;
        }
        catch (Exception)
        {
            status = 500;
            result = new JsonObject { ["error"] = "internal" };
        }
        try
        {
            var response = context.Response;
            response.StatusCode = status;
            response.ContentType = "application/json; charset=utf-8";
            // Depois de um erro pode haver corpo por ler: nao reutilizar a ligacao.
            if (status != 200) response.Headers.Connection = "close";
            var bytes = Encoding.UTF8.GetBytes(result.ToJsonString());
            response.ContentLength = bytes.Length;
            await response.Body.WriteAsync(bytes).ConfigureAwait(false);
        }
        catch (Exception)
        {
            // O cliente ja desligou.
        }
    }

    private Task<JsonObject> Route(HttpContext context)
    {
        var request = context.Request;
        return $"{request.Method} {request.Path.Value}" switch
        {
            "GET /info" => Task.FromResult(Info.ToJson()),
            "POST /pair/start" => OnPairStart(context),
            "POST /pair/reveal" => OnPairReveal(context),
            "GET /pair/status" => Task.FromResult(OnPairStatus(context)),
            "POST /pair/cancel" => OnPairCancel(context),
            "POST /offer" => OnOffer(context),
            "PUT /file" => OnFile(context),
            "GET /progress" => Task.FromResult(OnProgress(context)),
            "POST /finish" => OnFinish(context),
            "POST /cancel" => OnCancel(context),
            _ => throw new Fail(404, "not_found"),
        };
    }

    private static async Task<JsonObject> ReadJson(HttpContext context)
    {
        using var bytes = new MemoryStream();
        var buffer = new byte[16 * 1024];
        while (true)
        {
            var read = await context.Request.Body.ReadAsync(buffer, context.RequestAborted).ConfigureAwait(false);
            if (read == 0) break;
            bytes.Write(buffer, 0, read);
            if (bytes.Length > 1 << 20) throw new Fail(413, "too_large");
        }
        try
        {
            if (JsonNode.Parse(bytes.ToArray()) is JsonObject map) return map;
        }
        catch (JsonException)
        {
            // Tratado abaixo.
        }
        throw new Fail(400, "bad_json");
    }

    private static string? Header(HttpContext context, string name)
    {
        var values = context.Request.Headers[name];
        return values.Count == 0 ? null : values[0];
    }

    private static string? Query(HttpContext context, string name)
    {
        var values = context.Request.Query[name];
        return values.Count == 0 ? null : values[0];
    }

    /// <summary>Identifica o dispositivo emparelhado que fez o pedido.</summary>
    private TrustedPeer Authenticate(HttpContext context)
    {
        var id = Header(context, "x-dw-id");
        var token = Header(context, "x-dw-auth");
        TrustedPeer? peer = null;
        if (id is not null)
        {
            lock (_gate) _store.Trusted.TryGetValue(id, out peer);
        }
        if (peer is null || token is null || !Pairing.ConstantTimeEquals(peer.Token, token))
        {
            throw new Fail(401, "unauthorized");
        }
        return peer;
    }

    private async Task<JsonObject> OnPairStart(HttpContext context)
    {
        var body = await ReadJson(context).ConfigureAwait(false);
        var device = DeviceInfo.FromJson(body["device"]);
        var commit = Json.String(body["commit"]);
        if (device is null || commit is null || !Names.Hex64().IsMatch(commit))
        {
            throw new Fail(400, "bad_request");
        }
        if (device.Id == Identity.Id) throw new Fail(400, "self");
        var address = context.Connection.RemoteIpAddress ?? IPAddress.Loopback;
        if (address.IsIPv4MappedToIPv6) address = address.MapToIPv4();
        IncomingPair pair;
        lock (_gate)
        {
            var waiting = _pairs.Values.Count(p => p.Status != PairStatus.Accepted && p.Device.Id != device.Id);
            if (waiting >= 3) throw new Fail(429, "busy");
            pair = new IncomingPair(device, address, commit, Pairing.NewNonce());
            _pairs[device.Id] = pair;
        }
        Notify();
        return new JsonObject { ["device"] = Info.ToJson(), ["nonce"] = pair.Nonce };
    }

    private async Task<JsonObject> OnPairReveal(HttpContext context)
    {
        var body = await ReadJson(context).ConfigureAwait(false);
        var id = Json.String(body["id"]);
        var nonce = Json.String(body["nonce"]);
        lock (_gate)
        {
            IncomingPair? pair = null;
            if (id is not null) _pairs.TryGetValue(id, out pair);
            if (pair is null || pair.Status != PairStatus.Started || nonce is null)
            {
                throw new Fail(404, "no_pairing");
            }
            if (Pairing.CommitmentOf(nonce) != pair.Commit)
            {
                _pairs.Remove(id!);
                throw new Fail(403, "bad_commit");
            }
            pair.Code = Pairing.ShortCode(Identity.Fingerprint, pair.Device.Fingerprint, pair.Nonce, nonce);
            pair.Token = Pairing.SharedToken(Identity.Fingerprint, pair.Device.Fingerprint, pair.Nonce, nonce);
            pair.Status = PairStatus.AwaitingUser;
        }
        Notify();
        return new JsonObject { ["ok"] = true };
    }

    /// <summary>Chamar com o _gate tomado.</summary>
    private IncomingPair PairOf(HttpContext context, string? id)
    {
        IncomingPair? pair = null;
        if (id is not null) _pairs.TryGetValue(id, out pair);
        var token = Header(context, "x-dw-auth");
        var expected = pair?.Token;
        if (pair is null || expected is null || token is null || !Pairing.ConstantTimeEquals(expected, token))
        {
            throw new Fail(404, "no_pairing");
        }
        return pair;
    }

    private JsonObject OnPairStatus(HttpContext context)
    {
        lock (_gate)
        {
            var pair = PairOf(context, Query(context, "id"));
            return new JsonObject { ["status"] = StatusName(pair.Status) };
        }
    }

    /// <summary>Os nomes que vao na rede sao os do enum Dart (camelCase).</summary>
    private static string StatusName(PairStatus status) => status switch
    {
        PairStatus.Started => "started",
        PairStatus.AwaitingUser => "awaitingUser",
        PairStatus.Accepted => "accepted",
        _ => "rejected",
    };

    private async Task<JsonObject> OnPairCancel(HttpContext context)
    {
        var body = await ReadJson(context).ConfigureAwait(false);
        lock (_gate)
        {
            var pair = PairOf(context, Json.String(body["id"]));
            var wasAccepted = pair.Status == PairStatus.Accepted;
            pair.Status = PairStatus.Rejected;
            if (wasAccepted
                && _store.Trusted.TryGetValue(pair.Device.Id, out var trusted)
                && trusted.Token == pair.Token)
            {
                _store.Trusted.Remove(pair.Device.Id);
                _store.Save();
            }
        }
        Notify();
        return new JsonObject { ["ok"] = true };
    }

    private async Task<JsonObject> OnOffer(HttpContext context)
    {
        var peer = Authenticate(context);
        var body = await ReadJson(context).ConfigureAwait(false);
        var tid = Json.String(body["tid"]);
        if (tid is null || !TidPattern().IsMatch(tid)
            || body["files"] is not JsonArray rawFiles || rawFiles.Count == 0 || rawFiles.Count > 5000)
        {
            throw new Fail(400, "bad_request");
        }
        var files = new List<FileMeta>();
        var ids = new HashSet<string>();
        foreach (var raw in rawFiles)
        {
            var meta = FileMeta.FromJson(raw);
            if (meta is null || !ids.Add(meta.Id)) throw new Fail(400, "bad_request");
            files.Add(meta with { Name = Names.SanitizeRelativePath(meta.Name) });
        }
        var transfer = new Transfer(tid, peer.Id, peer.Name, outgoing: false, files);
        var offer = new IncomingOffer(transfer);
        lock (_gate)
        {
            if (_transfers.Any(t => t.Tid == tid)) throw new Fail(409, "duplicate");
            if (_offers.Values.Count(o => !o.Decision.Task.IsCompleted) >= 5) throw new Fail(429, "busy");
            _offers[tid] = offer;
            _transfers.Insert(0, transfer);
            // Aceite a partida: nunca chega a ser um pedido pendente.
            if (peer.AutoAccept) offer.Decision.TrySetResult(true);
        }
        Notify();

        var finished = await Task.WhenAny(offer.Decision.Task, Task.Delay(OfferTimeout)).ConfigureAwait(false);
        offer.Decision.TrySetResult(false);
        var accepted = finished == offer.Decision.Task && await offer.Decision.Task.ConfigureAwait(false);
        lock (_gate)
        {
            _offers.Remove(tid);
            if (transfer.State == TransferState.Cancelled) accepted = false;
            else if (!accepted) transfer.State = TransferState.Declined;
        }
        if (!accepted)
        {
            Notify();
            return new JsonObject { ["accepted"] = false };
        }
        var dir = Path.Combine(SaveDir, TmpName, tid);
        try
        {
            Directory.CreateDirectory(dir);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            transfer.Error = "storage";
            transfer.State = TransferState.Failed;
            Notify();
            throw new Fail(507, "storage");
        }
        var incoming = new Incoming(transfer, peer, dir);
        foreach (var meta in files)
        {
            incoming.Files[meta.Id] = new IncomingFile(meta, Path.Combine(dir, $"{incoming.Files.Count}.part"));
        }
        lock (_gate)
        {
            _incoming[tid] = incoming;
            transfer.Touch();
            transfer.State = TransferState.Transferring;
        }
        Notify();
        return new JsonObject { ["accepted"] = true };
    }

    private Incoming IncomingOf(HttpContext context, string? tid)
    {
        var peer = Authenticate(context);
        lock (_gate)
        {
            Incoming? incoming = null;
            if (tid is not null) _incoming.TryGetValue(tid, out incoming);
            if (incoming is not null && incoming.Peer.Id == peer.Id) return incoming;
            var known = _transfers.FirstOrDefault(t => t.Tid == tid && t.PeerId == peer.Id);
            if (known?.State == TransferState.Cancelled) throw new Fail(409, "cancelled");
            throw new Fail(404, "no_transfer");
        }
    }

    private async Task<JsonObject> OnFile(HttpContext context)
    {
        var incoming = IncomingOf(context, Query(context, "tid"));
        var fid = Query(context, "fid");
        IncomingFile? file;
        lock (_gate)
        {
            file = fid is null ? null : incoming.Files.GetValueOrDefault(fid);
            if (file is null || !long.TryParse(Query(context, "offset"), out var offset))
            {
                throw new Fail(400, "bad_request");
            }
            if (file.Busy) throw new Fail(409, "busy");
            if (offset != file.Received)
            {
                throw new Fail(409, "offset", new JsonObject { ["received"] = file.Received });
            }
            file.Busy = true;
        }
        var transfer = incoming.Transfer;
        FileStream? output = null;
        try
        {
            try
            {
                // Sem buffer proprio: o que foi contado como recebido esta no ficheiro.
                output = new FileStream(
                    file.Part, FileMode.Append, FileAccess.Write, FileShare.Read, 1, FileOptions.Asynchronous);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                FailIncoming(incoming, "storage");
                Notify();
                throw new Fail(507, "storage");
            }
            var buffer = new byte[64 * 1024];
            while (true)
            {
                var read = await context.Request.Body.ReadAsync(buffer, context.RequestAborted).ConfigureAwait(false);
                if (read == 0) break;
                if (incoming.Cancelled) throw new Fail(409, "cancelled");
                if (file.Received + read > file.Meta.Size)
                {
                    FailIncoming(incoming, "too_much");
                    Notify();
                    throw new Fail(413, "too_much");
                }
                try
                {
                    // Escrever antes de ler mais: o disco trava a rede, nao a memoria.
                    await output.WriteAsync(buffer.AsMemory(0, read)).ConfigureAwait(false);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    FailIncoming(incoming, "storage");
                    Notify();
                    throw new Fail(507, "storage");
                }
                file.Hash.AppendData(buffer, 0, read);
                Interlocked.Add(ref file.Received, read);
                transfer.AddBytes(read);
                transfer.Touch();
                NotifySoon();
            }
        }
        finally
        {
            try
            {
                if (output is not null) await output.DisposeAsync().ConfigureAwait(false);
            }
            catch (IOException)
            {
                // Nada a fazer.
            }
            lock (_gate) file.Busy = false;
        }
        if (incoming.Cancelled) throw new Fail(409, "cancelled");
        return new JsonObject { ["received"] = Interlocked.Read(ref file.Received) };
    }

    private JsonObject OnProgress(HttpContext context)
    {
        var incoming = IncomingOf(context, Query(context, "tid"));
        var fid = Query(context, "fid");
        var file = fid is null ? null : incoming.Files.GetValueOrDefault(fid);
        if (file is null) throw new Fail(400, "bad_request");
        incoming.Transfer.Touch();
        return new JsonObject { ["received"] = Interlocked.Read(ref file.Received) };
    }

    private async Task<JsonObject> OnFinish(HttpContext context)
    {
        // O corpo so pode ser lido uma vez, por isso autentica-se primeiro.
        Authenticate(context);
        var body = await ReadJson(context).ConfigureAwait(false);
        var incoming = IncomingOf(context, Json.String(body["tid"]));
        if (body["hashes"] is not JsonObject hashes) throw new Fail(400, "bad_request");
        var transfer = incoming.Transfer;
        lock (_gate)
        {
            if (incoming.Finishing || incoming.Files.Values.Any(f => f.Busy || f.Received != f.Meta.Size))
            {
                throw new Fail(409, "incomplete");
            }
            incoming.Finishing = true;
        }
        foreach (var file in incoming.Files.Values)
        {
            var actual = Convert.ToHexStringLower(file.Hash.GetHashAndReset());
            if (actual != Json.String(hashes[file.Meta.Id]))
            {
                FailIncoming(incoming, "hash_mismatch");
                Notify();
                throw new Fail(422, "hash_mismatch");
            }
        }
        try
        {
            foreach (var file in incoming.Files.Values)
            {
                // Um ficheiro vazio pode nunca ter sido criado pelo PUT.
                if (!File.Exists(file.Part)) File.WriteAllBytes(file.Part, []);
                var target = UniqueTarget(file.Meta.Name);
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                File.Move(file.Part, target);
                transfer.AddSaved(target);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            FailIncoming(incoming, "storage");
            Notify();
            throw new Fail(507, "storage");
        }
        transfer.BytesDone = transfer.Total;
        lock (_gate) EndIncoming(incoming, TransferState.Done);
        Notify();
        return new JsonObject { ["ok"] = true };
    }

    private async Task<JsonObject> OnCancel(HttpContext context)
    {
        var peer = Authenticate(context);
        var body = await ReadJson(context).ConfigureAwait(false);
        var tid = Json.String(body["tid"]) ?? throw new Fail(400, "bad_request");
        lock (_gate)
        {
            if (_outgoing.TryGetValue(tid, out var outgoing) && outgoing.Peer.Id == peer.Id)
            {
                outgoing.Transfer.State = TransferState.Cancelled;
                outgoing.Cancel.Cancel();
            }
            else if (_offers.TryGetValue(tid, out var offer) && offer.Transfer.PeerId == peer.Id)
            {
                offer.Transfer.State = TransferState.Cancelled;
                offer.Decision.TrySetResult(false);
            }
            else if (_incoming.TryGetValue(tid, out var incoming) && incoming.Peer.Id == peer.Id)
            {
                EndIncoming(incoming, TransferState.Cancelled);
            }
        }
        Notify();
        return new JsonObject { ["ok"] = true };
    }

    // ---------------------------------------------------------------- ficheiros

    /// <summary>Destino final que nao substitui nada: "nome (1).ext" se ja existir.</summary>
    private string UniqueTarget(string relativeName)
    {
        var parts = relativeName.Split('/');
        var fileName = parts[^1];
        var dir = Path.Combine([SaveDir, .. parts[..^1]]);
        var dot = fileName.LastIndexOf('.');
        var stem = dot > 0 ? fileName[..dot] : fileName;
        var ext = dot > 0 ? fileName[dot..] : "";
        var candidate = Path.Combine(dir, fileName);
        for (var n = 1; File.Exists(candidate) || Directory.Exists(candidate); n++)
        {
            candidate = Path.Combine(dir, $"{stem} ({n}){ext}");
        }
        return candidate;
    }

    private static void DeleteQuietly(string dir)
    {
        try
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Fica para a limpeza do proximo arranque.
        }
    }
}
