// Dispositivo Dropwith sem interface, comandado por linhas de texto. Serve
// para o teste de compatibilidade com o lado Dart (test/interop_test.dart):
// aceita sozinho os pedidos que recebe e escreve o que acontece em JSON, uma
// linha por evento.
//
//   dotnet Dropwith.Peer.dll --data <pasta> --save <pasta> [--discovery-port N]
//
// Comandos (stdin):  pair <host> <porta> | send <peerId> <caminho>... | quit

using System.Text.Json.Nodes;
using Dropwith.Core;

string? Arg(string name)
{
    var index = Array.IndexOf(args, name);
    return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
}

var output = new Lock();
void Emit(JsonObject line)
{
    lock (output)
    {
        Console.Out.WriteLine(line.ToJsonString());
        Console.Out.Flush();
    }
}

var data = Arg("--data") ?? throw new ArgumentException("--data");
var save = Arg("--save") ?? throw new ArgumentException("--save");
var discoveryPort = Arg("--discovery-port");

await using var node = new DropNode(new Store(Path.Combine(data, "state.json")), save, Arg("--name") ?? "Peer .NET")
{
    PreferredPort = 0,
    EnableDiscovery = discoveryPort is not null,
    DiscoveryPort = discoveryPort is null ? DropNode.DefaultPort : int.Parse(discoveryPort),
};

var reported = new HashSet<string>();
node.Changed += () =>
{
    foreach (var pair in node.PendingPairs)
    {
        Emit(new JsonObject { ["event"] = "pair-request", ["id"] = pair.Device.Id, ["code"] = pair.Code });
        node.AcceptPair(pair);
    }
    foreach (var offer in node.PendingOffers) node.AcceptOffer(offer);
    foreach (var peer in node.Peers)
    {
        lock (reported)
        {
            if (!peer.Online || !reported.Add("peer:" + peer.Id)) continue;
        }
        Emit(new JsonObject { ["event"] = "peer", ["id"] = peer.Id, ["name"] = peer.Name, ["port"] = peer.Port });
    }
    foreach (var transfer in node.Transfers)
    {
        if (transfer.Active) continue;
        lock (reported)
        {
            if (!reported.Add("transfer:" + transfer.Tid)) continue;
        }
        Emit(new JsonObject
        {
            ["event"] = "transfer",
            ["tid"] = transfer.Tid,
            ["outgoing"] = transfer.Outgoing,
            ["state"] = transfer.State.ToString().ToLowerInvariant(),
            ["error"] = transfer.Error,
            ["saved"] = new JsonArray([.. transfer.Saved.Select(JsonNode (p) => p)]),
        });
    }
};

await node.StartAsync();
Emit(new JsonObject
{
    ["event"] = "started",
    ["id"] = node.Identity.Id,
    ["fp"] = node.Identity.Fingerprint,
    ["port"] = node.Port,
    ["discoveryError"] = node.DiscoveryError,
});

while (await Console.In.ReadLineAsync() is { } line)
{
    var parts = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
    if (parts.Length == 0) continue;
    try
    {
        switch (parts[0])
        {
            case "quit":
                return;
            case "pair":
                var pair = await node.StartPairing(parts[1], int.Parse(parts[2]));
                Emit(new JsonObject { ["event"] = "pair-code", ["code"] = pair.Code });
                var ok = await node.ConfirmPairing(pair);
                Emit(new JsonObject { ["event"] = "paired", ["ok"] = ok, ["id"] = pair.Device.Id });
                break;
            case "send":
                node.SendFiles(parts[1], SendFiles.Collect(parts[2..]));
                break;
        }
    }
    catch (Exception e)
    {
        Emit(new JsonObject { ["event"] = "error", ["code"] = DropNode.ErrorCode(e), ["detail"] = e.Message });
    }
}
