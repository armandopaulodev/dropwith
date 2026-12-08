using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dropwith.Core;

public sealed record Announcement(DeviceInfo Info, IPAddress Address, bool Bye = false);

/// <summary>
/// Descoberta na rede local por UDP multicast, compativel com
/// lib/src/core/discovery.dart.
///
/// Cada dispositivo anuncia-se periodicamente no grupo e responde
/// directamente a quem acabou de chegar. As mensagens nao sao autenticadas:
/// servem so para encontrar dispositivos. A confianca vem do emparelhamento e
/// do certificado fixado.
/// </summary>
public sealed class Discovery(Func<DeviceInfo> self, int port = Discovery.DefaultPort, TimeSpan? interval = null)
    : IDisposable
{
    public const string Group = "239.255.77.77";
    public const int DefaultPort = 48321;

    private static readonly IPAddress GroupAddress = IPAddress.Parse(Group);
    private readonly TimeSpan _interval = interval ?? TimeSpan.FromSeconds(3);
    private readonly Lock _gate = new();
    private readonly List<Socket> _senders = [];
    private readonly HashSet<string> _greeted = [];
    private readonly HashSet<IPAddress> _joined = [];
    private Socket? _listener;
    private Timer? _timer;
    private CancellationTokenSource? _stop;
    private int _ticks;

    public event Action<Announcement>? Received;

    /// <exception cref="SocketException">A porta de descoberta nao esta disponivel.</exception>
    public void Start()
    {
        if (_listener is not null) return;
        var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        try
        {
            // Varias aplicacoes (ou instancias) partilham a porta do grupo.
            socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            socket.Bind(new IPEndPoint(IPAddress.Any, port));
            socket.MulticastLoopback = true;
            socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
        _listener = socket;
        _stop = new CancellationTokenSource();
        BindInterfaces();
        _ = ReceiveLoop(socket, _stop.Token);
        _timer = new Timer(_ => Tick(), null, _interval, _interval);
        Announce();
    }

    private void Tick()
    {
        // As interfaces mudam (Wi-Fi liga/desliga): volta a associar de vez em quando.
        if (Interlocked.Increment(ref _ticks) % 10 == 0) BindInterfaces();
        Announce();
    }

    private static List<IPAddress> LocalAddresses()
    {
        var list = new List<IPAddress>();
        try
        {
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.OperationalStatus != OperationalStatus.Up) continue;
                foreach (var unicast in nic.GetIPProperties().UnicastAddresses)
                {
                    if (unicast.Address.AddressFamily == AddressFamily.InterNetwork)
                    {
                        list.Add(unicast.Address);
                    }
                }
            }
        }
        catch (NetworkInformationException)
        {
            // Sem lista de interfaces: fica so o socket de escuta.
        }
        return list;
    }

    private void BindInterfaces()
    {
        var addresses = LocalAddresses();
        lock (_gate)
        {
            var listener = _listener;
            if (listener is null) return;
            foreach (var sender in _senders) sender.Dispose();
            _senders.Clear();
            foreach (var address in addresses)
            {
                if (_joined.Add(address))
                {
                    try
                    {
                        listener.SetSocketOption(
                            SocketOptionLevel.IP,
                            SocketOptionName.AddMembership,
                            new MulticastOption(GroupAddress, address));
                    }
                    catch (SocketException)
                    {
                        // Ja associado, ou a interface nao suporta multicast.
                    }
                }
                // Um socket de envio por interface, para o anuncio sair por todas
                // e nao so pela rota por omissao.
                var sender = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                try
                {
                    sender.Bind(new IPEndPoint(address, 0));
                    sender.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
                    sender.MulticastLoopback = true;
                    sender.SetSocketOption(
                        SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                    _senders.Add(sender);
                }
                catch (SocketException)
                {
                    sender.Dispose();
                }
            }
        }
    }

    private byte[] Packet(string type)
    {
        var json = self().ToJson();
        json["v"] = 1;
        json["t"] = type;
        return Encoding.UTF8.GetBytes(json.ToJsonString());
    }

    public void Announce() => Multicast(Packet("announce"));

    private void Multicast(byte[] packet)
    {
        var target = new IPEndPoint(GroupAddress, port);
        lock (_gate)
        {
            if (_listener is null) return;
            IEnumerable<Socket> sockets = _senders.Count == 0 ? [_listener] : _senders;
            foreach (var socket in sockets)
            {
                try
                {
                    socket.SendTo(packet, target);
                }
                catch (SocketException)
                {
                    // Interface em baixo: o proximo ciclo volta a tentar.
                }
                catch (ObjectDisposedException)
                {
                    // Idem.
                }
            }
        }
    }

    private async Task ReceiveLoop(Socket socket, CancellationToken stop)
    {
        var buffer = new byte[4096];
        while (!stop.IsCancellationRequested)
        {
            SocketReceiveFromResult result;
            try
            {
                result = await socket.ReceiveFromAsync(
                    buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stop);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (ObjectDisposedException)
            {
                return;
            }
            catch (SocketException)
            {
                // Datagrama maior que o buffer ou erro passageiro: ignora.
                continue;
            }
            if (result.ReceivedBytes > 2048) continue;
            try
            {
                OnDatagram(buffer.AsSpan(0, result.ReceivedBytes), ((IPEndPoint)result.RemoteEndPoint).Address);
            }
            catch (Exception)
            {
                // Um pacote estranho nunca pode parar a descoberta.
            }
        }
    }

    private void OnDatagram(ReadOnlySpan<byte> data, IPAddress from)
    {
        JsonNode? json;
        try
        {
            json = JsonNode.Parse(data);
        }
        catch (JsonException)
        {
            return;
        }
        if (json is not JsonObject map || Json.Int(map["v"]) != 1) return;
        var info = DeviceInfo.FromJson(map);
        if (info is null || info.Id == self().Id) return;
        var type = Json.String(map["t"]);
        if (type == "bye")
        {
            lock (_gate) _greeted.Remove(info.Id);
            Received?.Invoke(new Announcement(info, from, Bye: true));
            return;
        }
        if (type != "announce" && type != "here") return;
        Received?.Invoke(new Announcement(info, from));
        // Responde directamente a quem aparece pela primeira vez, para que nos
        // veja ja e nao so no proximo anuncio periodico.
        if (type != "announce") return;
        bool first;
        lock (_gate) first = _greeted.Add(info.Id);
        if (!first) return;
        try
        {
            _listener?.SendTo(Packet("here"), new IPEndPoint(from, port));
        }
        catch (SocketException)
        {
            // Sem rota de volta: o anuncio periodico trata disso.
        }
        catch (ObjectDisposedException)
        {
            // A parar.
        }
    }

    public void Stop()
    {
        _timer?.Dispose();
        _timer = null;
        if (_listener is null) return;
        Multicast(Packet("bye"));
        _stop?.Cancel();
        lock (_gate)
        {
            foreach (var sender in _senders) sender.Dispose();
            _senders.Clear();
            _listener.Dispose();
            _listener = null;
            _greeted.Clear();
            _joined.Clear();
        }
    }

    public void Dispose() => Stop();
}
