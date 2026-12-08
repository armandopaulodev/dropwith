using System.Net;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dropwith.Core;

public sealed class PeerHttpException(int status, string code, JsonObject body)
    : Exception($"PeerHttpException({status}, {code})")
{
    public int Status { get; } = status;
    public string Code { get; } = code;
    public JsonObject Body { get; } = body;
}

/// <summary>
/// Cliente HTTPS para outro dispositivo.
///
/// Nenhuma autoridade de certificacao conta: todos os certificados passam por
/// <see cref="CheckCertificate"/>, que so aceita a impressao digital fixada em
/// <see cref="Pin"/>. Sem Pin (primeiro contacto, antes de emparelhar) aceita
/// o certificado e regista-o em <see cref="SeenFingerprint"/>.
/// </summary>
public sealed class PeerClient : IDisposable
{
    private static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(15);
    private readonly HttpClient _http;

    public PeerClient(string host, int port, string? pin = null, string? selfId = null, string? token = null)
    {
        Host = host;
        Port = port;
        Pin = pin;
        SelfId = selfId;
        Token = token;
        var handler = new SocketsHttpHandler
        {
            ConnectTimeout = TimeSpan.FromSeconds(8),
            UseProxy = false,
            UseCookies = false,
            AllowAutoRedirect = false,
            SslOptions = new SslClientAuthenticationOptions
            {
                RemoteCertificateValidationCallback = (_, cert, _, _) => CheckCertificate(cert?.GetRawCertData()),
            },
        };
        _http = new HttpClient(handler, disposeHandler: true) { Timeout = Timeout.InfiniteTimeSpan };
    }

    public string Host { get; }
    public int Port { get; }
    public string? Pin { get; set; }
    public string? SelfId { get; set; }
    public string? Token { get; set; }

    /// <summary>Impressao digital do certificado apresentado pelo outro lado.</summary>
    public string? SeenFingerprint { get; private set; }

    private bool CheckCertificate(byte[]? der)
    {
        if (der is null) return false;
        var fingerprint = Hex.Sha256(der);
        SeenFingerprint = fingerprint;
        return Pin is null || Pin == fingerprint;
    }

    private Uri UriFor(string path, IReadOnlyDictionary<string, string>? query)
    {
        var builder = new UriBuilder("https", Host, Port, path);
        if (query is { Count: > 0 })
        {
            builder.Query = string.Join(
                '&', query.Select(p => $"{WebUtility.UrlEncode(p.Key)}={WebUtility.UrlEncode(p.Value)}"));
        }
        return builder.Uri;
    }

    private HttpRequestMessage Request(HttpMethod method, string path, IReadOnlyDictionary<string, string>? query)
    {
        var request = new HttpRequestMessage(method, UriFor(path, query))
        {
            Version = HttpVersion.Version11,
            VersionPolicy = HttpVersionPolicy.RequestVersionExact,
        };
        if (SelfId is not null) request.Headers.TryAddWithoutValidation("x-dw-id", SelfId);
        if (Token is not null) request.Headers.TryAddWithoutValidation("x-dw-auth", Token);
        return request;
    }

    private static async Task<JsonObject> Decode(HttpResponseMessage response, CancellationToken cancel)
    {
        var text = await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false);
        JsonObject body = [];
        try
        {
            if (JsonNode.Parse(text) is JsonObject map) body = map;
        }
        catch (JsonException)
        {
            // Corpo invalido: tratado abaixo pelo codigo de estado.
        }
        var status = (int)response.StatusCode;
        if (status != 200)
        {
            throw new PeerHttpException(status, Json.String(body["error"]) ?? $"http_{status}", body);
        }
        return body;
    }

    public Task<JsonObject> Get(
        string path,
        IReadOnlyDictionary<string, string>? query = null,
        TimeSpan? timeout = null,
        CancellationToken cancel = default) =>
        Send(HttpMethod.Get, path, query, null, timeout ?? DefaultTimeout, cancel);

    public Task<JsonObject> Post(
        string path,
        JsonObject? body = null,
        TimeSpan? timeout = null,
        CancellationToken cancel = default) =>
        Send(HttpMethod.Post, path, null, body ?? [], timeout ?? DefaultTimeout, cancel);

    private async Task<JsonObject> Send(
        HttpMethod method,
        string path,
        IReadOnlyDictionary<string, string>? query,
        JsonObject? body,
        TimeSpan timeout,
        CancellationToken cancel)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(timeout);
        using var request = Request(method, path, query);
        if (body is not null)
        {
            request.Content = new ByteArrayContent(Encoding.UTF8.GetBytes(body.ToJsonString()));
            request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        }
        try
        {
            using var response = await _http
                .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, limit.Token)
                .ConfigureAwait(false);
            return await Decode(response, limit.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
        {
            throw new TimeoutException();
        }
    }

    /// <summary>Envia <paramref name="content"/> como corpo de um PUT. Cancela-se pelo token.</summary>
    public async Task<JsonObject> Put(
        string path,
        IReadOnlyDictionary<string, string> query,
        HttpContent content,
        CancellationToken cancel)
    {
        using var request = Request(HttpMethod.Put, path, query);
        content.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
        request.Content = content;
        using var response = await _http
            .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancel)
            .ConfigureAwait(false);
        return await Decode(response, cancel).ConfigureAwait(false);
    }

    public void Dispose() => _http.Dispose();
}

/// <summary>
/// Corpo de um PUT lido directamente do ficheiro, a partir de um offset, sem
/// o carregar para a memoria. A rede trava a leitura.
/// </summary>
internal sealed class FileRangeContent(string path, long offset, long length, Action<ReadOnlyMemory<byte>> onChunk)
    : HttpContent
{
    /// <summary>Erro ao ler o ficheiro local (distinto de um erro de rede).</summary>
    public Exception? FileError { get; private set; }

    protected override bool TryComputeLength(out long computed)
    {
        computed = length;
        return true;
    }

    protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) =>
        SerializeToStreamAsync(stream, context, CancellationToken.None);

    protected override async Task SerializeToStreamAsync(
        Stream stream, TransportContext? context, CancellationToken cancel)
    {
        if (length <= 0) return;
        var buffer = new byte[64 * 1024];
        var remaining = length;
        FileStream file;
        try
        {
            file = new FileStream(
                path, FileMode.Open, FileAccess.Read, FileShare.Read, 1, FileOptions.Asynchronous | FileOptions.SequentialScan);
            file.Seek(offset, SeekOrigin.Begin);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            FileError = e;
            throw;
        }
        await using (file)
        {
            while (remaining > 0)
            {
                int read;
                try
                {
                    read = await file
                        .ReadAsync(buffer.AsMemory(0, (int)Math.Min(buffer.Length, remaining)), cancel)
                        .ConfigureAwait(false);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    FileError = e;
                    throw;
                }
                if (read == 0)
                {
                    // O ficheiro encolheu depois de ser oferecido.
                    FileError = new EndOfStreamException();
                    throw FileError;
                }
                var chunk = buffer.AsMemory(0, read);
                await stream.WriteAsync(chunk, cancel).ConfigureAwait(false);
                onChunk(chunk);
                remaining -= read;
            }
        }
    }
}
