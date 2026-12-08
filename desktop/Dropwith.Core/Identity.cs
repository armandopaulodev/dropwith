using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json.Nodes;

namespace Dropwith.Core;

/// <summary>
/// Identidade permanente de um dispositivo: um id aleatorio e um certificado
/// TLS auto-assinado. A impressao digital (SHA-256 do certificado em DER) e o
/// que os outros dispositivos fixam depois do emparelhamento.
/// </summary>
public sealed class Identity
{
    public Identity(string id, string certPem, string keyPem)
    {
        Id = id;
        CertPem = certPem;
        KeyPem = keyPem;
        using var cert = X509Certificate2.CreateFromPem(certPem);
        Fingerprint = Hex.Sha256(cert.RawData);
    }

    public string Id { get; }
    public string CertPem { get; }
    public string KeyPem { get; }
    public string Fingerprint { get; }

    public JsonObject ToJson() => new() { ["id"] = Id, ["cert"] = CertPem, ["key"] = KeyPem };

    public static Identity? FromJson(JsonNode? json)
    {
        if (json is not JsonObject map) return null;
        var id = Json.String(map["id"]);
        var cert = Json.String(map["cert"]);
        var key = Json.String(map["key"]);
        if (id is null || cert is null || key is null) return null;
        try
        {
            return new Identity(id, cert, key);
        }
        catch (CryptographicException)
        {
            return null;
        }
    }

    public static Identity Generate()
    {
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var request = new CertificateRequest("CN=dropwith", key, HashAlgorithmName.SHA256);
        var now = DateTimeOffset.UtcNow;
        using var cert = request.CreateSelfSigned(now.AddDays(-1), now.AddDays(3650));
        return new Identity(Hex.Random(16), cert.ExportCertificatePem(), key.ExportECPrivateKeyPem());
    }

    /// <summary>
    /// Certificado com chave privada pronto para o servidor TLS. A passagem por
    /// PKCS#12 e necessaria: no Windows e no macOS o TLS do sistema nao aceita
    /// chaves que so existem em memoria.
    /// </summary>
    public X509Certificate2 LoadServerCertificate()
    {
        using var ephemeral = X509Certificate2.CreateFromPem(CertPem, KeyPem);
        return X509CertificateLoader.LoadPkcs12(ephemeral.Export(X509ContentType.Pkcs12), null);
    }
}

internal static class Json
{
    public static string? String(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    /// <summary>Numero inteiro (sem parte decimal), como o `is int` do Dart.</summary>
    public static long? Int(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == System.Text.Json.JsonValueKind.Number
            && value.TryGetValue<long>(out var number)
            ? number
            : null;

    public static bool? Bool(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<bool>(out var flag) ? flag : null;
}
