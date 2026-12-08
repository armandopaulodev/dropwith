using Dropwith.Core;

namespace Dropwith.Desktop;

internal static class Format
{
    public static string Size(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        string[] units = ["KB", "MB", "GB", "TB"];
        var value = bytes / 1024.0;
        var unit = 0;
        while (value >= 1024 && unit < units.Length - 1)
        {
            value /= 1024;
            unit++;
        }
        return $"{(value >= 100 ? Math.Round(value).ToString("0") : value.ToString("0.0"))} {units[unit]}";
    }

    public static string FilesSummary(Transfer transfer)
    {
        var label = transfer.Files.Count == 1 ? transfer.Files[0].Name : $"{transfer.Files.Count} ficheiros";
        return $"{label} · {Size(transfer.Total)}";
    }

    public static string PlatformLabel(string platform) => platform switch
    {
        "android" => "Android",
        "ios" => "iOS",
        "macos" => "Mac",
        "windows" => "Windows",
        "linux" => "Linux",
        _ => "Dispositivo",
    };

    /// <summary>Texto para o utilizador a partir do codigo de erro do nucleo.</summary>
    public static string ErrorText(string? code) => code switch
    {
        "unauthorized" => "O outro dispositivo já não reconhece este. Emparelhe novamente.",
        "connection" or "timeout" or "offline" =>
            "Não foi possível ligar ao dispositivo. Confirme que está na mesma rede e com a app aberta.",
        "bad_certificate" =>
            "O dispositivo que respondeu não é o emparelhado. Emparelhe novamente se o reinstalou.",
        "hash_mismatch" => "O ficheiro chegou corrompido. Envie novamente.",
        "storage" => "O dispositivo de destino não conseguiu guardar os ficheiros.",
        "file_read" => "Não foi possível ler um dos ficheiros.",
        "busy" => "O dispositivo tem demasiados pedidos pendentes. Tente daqui a pouco.",
        "self" => "Esse endereço é deste dispositivo.",
        "bad_device" or "bad_reply" => "A resposta não veio de um dispositivo Dropwith.",
        _ => "A transferência falhou.",
    };
}
