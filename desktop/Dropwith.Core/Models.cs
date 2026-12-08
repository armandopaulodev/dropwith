using System.Net;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Dropwith.Core;

/// <summary>O que um dispositivo anuncia sobre si proprio (na rede e em GET /info).</summary>
public sealed partial record DeviceInfo(string Id, string Name, string Platform, int Port, string Fingerprint)
{
    public JsonObject ToJson() => new()
    {
        ["id"] = Id,
        ["name"] = Name,
        ["platform"] = Platform,
        ["port"] = Port,
        ["fp"] = Fingerprint,
    };

    [GeneratedRegex(@"^[a-f0-9]{32}\z")]
    private static partial Regex Hex32();

    public static DeviceInfo? FromJson(JsonNode? json)
    {
        if (json is not JsonObject map) return null;
        var id = Json.String(map["id"]);
        var fp = Json.String(map["fp"]);
        var port = Json.Int(map["port"]);
        var platform = Json.String(map["platform"]);
        if (id is null || !Hex32().IsMatch(id)) return null;
        if (fp is null || !Names.Hex64().IsMatch(fp)) return null;
        if (port is null or < 1 or > 65535) return null;
        return new DeviceInfo(
            id,
            Names.Clean(Json.String(map["name"]) ?? ""),
            platform is { Length: <= 20 } ? platform : "other",
            (int)port.Value,
            fp);
    }
}

public static partial class Names
{
    [GeneratedRegex(@"^[a-f0-9]{64}\z")]
    public static partial Regex Hex64();

    [GeneratedRegex(@"[\x00-\x1f\x7f]")]
    private static partial Regex Control();

    [GeneratedRegex(@"[\\/]+")]
    private static partial Regex Separators();

    [GeneratedRegex("[<>:\"|?*\\x00-\\x1f\\x7f]")]
    private static partial Regex Forbidden();

    [GeneratedRegex("[. ]+$")]
    private static partial Regex TrailingDots();

    [GeneratedRegex(@"^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$", RegexOptions.IgnoreCase | RegexOptions.Singleline)]
    private static partial Regex ReservedWindows();

    public static string Clean(string raw)
    {
        var name = Control().Replace(raw, " ").Trim();
        if (name.Length == 0) return "Dispositivo";
        return name.Length > 40 ? name[..40] : name;
    }

    /// <summary>
    /// Limpa um caminho relativo recebido de outro dispositivo: sem '..', sem
    /// caracteres ou nomes que o Windows recusa, sem separadores iniciais.
    /// </summary>
    public static string SanitizeRelativePath(string raw)
    {
        var parts = Separators().Split(raw).Select(SanitizeSegment).Where(s => s.Length > 0).ToList();
        return parts.Count == 0 ? "ficheiro" : string.Join('/', parts);
    }

    private static string SanitizeSegment(string segment)
    {
        var s = Forbidden().Replace(segment, "_").Trim();
        s = TrailingDots().Replace(s, "");
        if (s.Length == 0) return "";
        if (ReservedWindows().IsMatch(s)) s = "_" + s;
        if (s.Length > 200)
        {
            var dot = s.LastIndexOf('.');
            var ext = dot > 0 && s.Length - dot <= 12 ? s[dot..] : "";
            s = s[..(200 - ext.Length)] + ext;
        }
        return s;
    }
}

/// <summary>Dispositivo emparelhado, guardado em disco.</summary>
public sealed class TrustedPeer
{
    public required string Id { get; init; }
    public required string Name { get; set; }
    public required string Platform { get; set; }
    public required string Fingerprint { get; init; }

    /// <summary>Segredo partilhado, derivado no emparelhamento. Autentica os pedidos.</summary>
    public required string Token { get; init; }
    public string? Host { get; set; }
    public int? Port { get; set; }

    /// <summary>
    /// Os ficheiros deste dispositivo sao aceites sem perguntar. Decisao so
    /// deste lado; nao e comunicada ao outro dispositivo.
    /// </summary>
    public bool AutoAccept { get; set; }

    public JsonObject ToJson() => new()
    {
        ["id"] = Id,
        ["name"] = Name,
        ["platform"] = Platform,
        ["fp"] = Fingerprint,
        ["token"] = Token,
        ["host"] = Host,
        ["port"] = Port,
        ["auto"] = AutoAccept,
    };

    public static TrustedPeer? FromJson(JsonNode? json)
    {
        if (json is not JsonObject map) return null;
        var id = Json.String(map["id"]);
        var fp = Json.String(map["fp"]);
        var token = Json.String(map["token"]);
        if (id is null || fp is null || token is null) return null;
        return new TrustedPeer
        {
            Id = id,
            Name = Names.Clean(Json.String(map["name"]) ?? ""),
            Platform = Json.String(map["platform"]) ?? "other",
            Fingerprint = fp,
            Token = token,
            Host = Json.String(map["host"]),
            Port = (int?)Json.Int(map["port"]),
            AutoAccept = Json.Bool(map["auto"]) == true,
        };
    }
}

/// <summary>Dispositivo visto na rede (ou adicionado por endereco) nesta sessao.</summary>
internal sealed class SeenPeer
{
    public required DeviceInfo Info { get; set; }
    public required IPAddress Address { get; set; }
    public DateTime LastSeen { get; set; } = DateTime.UtcNow;

    /// <summary>Adicionado manualmente por endereco: nao expira com o tempo.</summary>
    public bool Manual { get; init; }
}

/// <summary>Vista combinada para a interface: visto na rede e/ou emparelhado.</summary>
/// <param name="FingerprintMismatch">
/// Um dispositivo anuncia o id de um emparelhado mas com outro certificado.
/// </param>
public sealed record PeerView(
    string Id,
    string Name,
    string Platform,
    bool Online,
    bool Trusted,
    bool FingerprintMismatch,
    string? Host,
    int? Port,
    bool AutoAccept = false);

/// <param name="Name">Caminho relativo com '/' como separador (permite enviar pastas).</param>
public sealed record FileMeta(string Id, string Name, long Size)
{
    public JsonObject ToJson() => new() { ["id"] = Id, ["name"] = Name, ["size"] = Size };

    public static FileMeta? FromJson(JsonNode? json)
    {
        if (json is not JsonObject map) return null;
        var id = Json.String(map["id"]);
        var name = Json.String(map["name"]);
        var size = Json.Int(map["size"]);
        if (id is null || id.Length == 0 || id.Length > 40) return null;
        if (name is null || name.Length == 0 || name.Length > 2000) return null;
        if (size is null or < 0) return null;
        return new FileMeta(id, name, size.Value);
    }
}

/// <summary>Ficheiro local a enviar, com o nome (caminho relativo) a mostrar ao destino.</summary>
public sealed record SendItem(string Path, string Name);

public enum TransferState { Waiting, Transferring, Done, Declined, Cancelled, Failed }

public sealed class Transfer
{
    private long _bytesDone;
    private volatile TransferState _state = TransferState.Waiting;
    private long _lastActivity = DateTime.UtcNow.Ticks;
    private readonly List<string> _saved = [];

    public Transfer(string tid, string peerId, string peerName, bool outgoing, IReadOnlyList<FileMeta> files)
    {
        Tid = tid;
        PeerId = peerId;
        PeerName = peerName;
        Outgoing = outgoing;
        Files = files;
        Total = files.Sum(f => f.Size);
    }

    public string Tid { get; }
    public string PeerId { get; }
    public string PeerName { get; }
    public bool Outgoing { get; }
    public IReadOnlyList<FileMeta> Files { get; }
    public long Total { get; }

    public TransferState State
    {
        get => _state;
        internal set => _state = value;
    }

    public long BytesDone
    {
        get => Interlocked.Read(ref _bytesDone);
        internal set => Interlocked.Exchange(ref _bytesDone, value);
    }

    public string? Error { get; internal set; }

    internal DateTime LastActivity => new(Interlocked.Read(ref _lastActivity), DateTimeKind.Utc);

    internal void Touch() => Interlocked.Exchange(ref _lastActivity, DateTime.UtcNow.Ticks);

    internal void AddBytes(long count) => Interlocked.Add(ref _bytesDone, count);

    /// <summary>Onde ficaram os ficheiros recebidos.</summary>
    public IReadOnlyList<string> Saved
    {
        get
        {
            lock (_saved) return _saved.ToArray();
        }
    }

    internal void AddSaved(string path)
    {
        lock (_saved) _saved.Add(path);
    }

    public bool Active => State is TransferState.Waiting or TransferState.Transferring;

    public double Progress
    {
        get
        {
            if (State == TransferState.Done) return 1;
            if (Total == 0) return 0;
            return Math.Clamp((double)BytesDone / Total, 0, 1);
        }
    }
}
