using System.Security.Cryptography;
using System.Text;

namespace Dropwith.Core;

public static class Hex
{
    public static string Random(int bytes) =>
        Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(bytes));

    public static string Sha256(ReadOnlySpan<byte> data) =>
        Convert.ToHexStringLower(SHA256.HashData(data));

    public static string Sha256(string text) => Sha256(Encoding.UTF8.GetBytes(text));
}

/// <summary>
/// Emparelhamento por comparacao de codigo curto. Tem de dar exactamente os
/// mesmos valores que lib/src/core/pairing.dart, byte a byte.
///
/// O iniciador compromete-se com o seu nonce antes de ver o do outro lado, e
/// so depois o revela. O codigo de 6 digitos depende dos dois nonces e das
/// duas impressoes digitais de certificado.
/// </summary>
public static class Pairing
{
    public static string NewNonce() => Hex.Random(32);

    public static string CommitmentOf(string nonce) => Hex.Sha256($"dropwith-commit|{nonce}");

    private static string Transcript(
        string responderFp, string initiatorFp, string responderNonce, string initiatorNonce) =>
        $"{responderFp}|{initiatorFp}|{responderNonce}|{initiatorNonce}";

    /// <summary>Codigo de 6 digitos mostrado nos dois dispositivos.</summary>
    public static string ShortCode(
        string responderFp, string initiatorFp, string responderNonce, string initiatorNonce)
    {
        var b = SHA256.HashData(Encoding.UTF8.GetBytes(
            "dropwith-sas|" + Transcript(responderFp, initiatorFp, responderNonce, initiatorNonce)));
        var value = (((uint)b[0] << 24) | ((uint)b[1] << 16) | ((uint)b[2] << 8) | b[3]) % 1000000;
        return value.ToString("D6");
    }

    /// <summary>Segredo partilhado que autentica os pedidos entre os dois dispositivos.</summary>
    public static string SharedToken(
        string responderFp, string initiatorFp, string responderNonce, string initiatorNonce)
    {
        var key = Encoding.UTF8.GetBytes($"{responderNonce}|{initiatorNonce}");
        var message = Encoding.UTF8.GetBytes(
            "dropwith-token|" + Transcript(responderFp, initiatorFp, responderNonce, initiatorNonce));
        return Convert.ToHexStringLower(HMACSHA256.HashData(key, message));
    }

    /// <summary>Comparacao em tempo constante, para nao revelar o segredo pelo tempo.</summary>
    public static bool ConstantTimeEquals(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(a), Encoding.UTF8.GetBytes(b));
}
