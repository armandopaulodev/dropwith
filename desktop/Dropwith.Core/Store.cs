using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dropwith.Core;

/// <summary>
/// Estado persistente: identidade, nome do dispositivo e emparelhados.
/// Um unico ficheiro JSON na pasta de dados da aplicacao, com o mesmo formato
/// do lado Dart.
/// </summary>
public sealed class Store(string path)
{
    private readonly Lock _writing = new();

    public string Path { get; } = path;
    public Identity? Identity { get; set; }
    public string? Name { get; set; }
    public Dictionary<string, TrustedPeer> Trusted { get; } = [];

    public void Load()
    {
        if (!File.Exists(Path)) return;
        JsonNode? json;
        try
        {
            json = JsonNode.Parse(File.ReadAllText(Path, Encoding.UTF8));
        }
        catch (JsonException)
        {
            return;
        }
        if (json is not JsonObject map) return;
        Identity = Identity.FromJson(map["identity"]);
        var storedName = Json.String(map["name"]);
        if (!string.IsNullOrWhiteSpace(storedName)) Name = Names.Clean(storedName);
        if (map["trusted"] is JsonArray list)
        {
            foreach (var item in list)
            {
                var peer = TrustedPeer.FromJson(item);
                if (peer is not null) Trusted[peer.Id] = peer;
            }
        }
    }

    /// <summary>Grava de forma atomica (ficheiro temporario + substituicao).</summary>
    public void Save()
    {
        var json = new JsonObject
        {
            ["identity"] = Identity?.ToJson(),
            ["name"] = Name,
            ["trusted"] = new JsonArray([.. Trusted.Values.Select(JsonNode (p) => p.ToJson())]),
        };
        lock (_writing)
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(System.IO.Path.GetFullPath(Path))!);
            var tmp = Path + ".tmp";
            File.WriteAllText(tmp, json.ToJsonString(), new UTF8Encoding(false));
            File.Move(tmp, Path, overwrite: true);
        }
    }
}
