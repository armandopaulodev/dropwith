using System.Text.Json.Nodes;
using Dropwith.Core;
using Xunit;

namespace Dropwith.Tests;

/// <summary>Dois dispositivos .NET reais a falar em loopback.</summary>
public sealed class NodeTests : IAsyncLifetime
{
    private readonly string _root = Directory.CreateTempSubdirectory("dropwith_net_").FullName;
    private readonly List<DropNode> _nodes = [];

    public Task InitializeAsync() => Task.CompletedTask;

    public async Task DisposeAsync()
    {
        foreach (var node in _nodes) await node.DisposeAsync();
        Directory.Delete(_root, recursive: true);
    }

    private async Task<DropNode> MakeNode(string name, TimeSpan? offerTimeout = null)
    {
        var dir = Path.Combine(_root, name);
        var node = new DropNode(new Store(Path.Combine(dir, "state.json")), Path.Combine(dir, "recebidos"), name)
        {
            PreferredPort = 0,
            EnableDiscovery = false,
            OfferTimeout = offerTimeout ?? TimeSpan.FromSeconds(120),
        };
        await node.StartAsync();
        _nodes.Add(node);
        return node;
    }

    private static async Task Until(Func<bool> condition, int seconds = 10)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "condicao nao cumprida a tempo");
            await Task.Delay(20);
        }
    }

    /// <summary>Emparelha a (iniciador) com b, confirmando nos dois lados.</summary>
    private static async Task Pair(DropNode a, DropNode b)
    {
        var outgoing = await a.StartPairing("127.0.0.1", b.Port);
        await Until(() => b.PendingPairs.Count > 0);
        var incoming = b.PendingPairs.Single();
        Assert.Equal(outgoing.Code, incoming.Code);
        Assert.Matches("^[0-9]{6}$", outgoing.Code);
        b.AcceptPair(incoming);
        Assert.True(await a.ConfirmPairing(outgoing));
    }

    private string MakeFile(string name, int size, int seed = 1)
    {
        var path = Path.Combine(_root, "origem", name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var bytes = new byte[size];
        new Random(seed).NextBytes(bytes);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    [Fact]
    public async Task Emparelha_e_envia_nos_dois_sentidos_sem_substituir()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b");
        await Pair(a, b);

        var big = MakeFile("grande.bin", 6 * 1024 * 1024 + 5);
        var small = MakeFile("pasta/nota.txt", 12, seed: 2);
        MakeFile("vazio.txt", 0);
        var items = SendFiles.Collect([big, Path.Combine(_root, "origem", "pasta"), Path.Combine(_root, "origem", "vazio.txt")]);
        Assert.Equal(["grande.bin", "pasta/nota.txt", "vazio.txt"], items.Select(i => i.Name));

        for (var round = 0; round < 2; round++)
        {
            var sent = a.SendFiles(b.Identity.Id, items);
            await Until(() => b.PendingOffers.Count > 0);
            b.AcceptOffer(b.PendingOffers.Single());
            await Until(() => !sent.Active, 30);
            Assert.True(sent.State == TransferState.Done, sent.Error);
        }
        var saved = b.SaveDir;
        Assert.Equal(File.ReadAllBytes(big), File.ReadAllBytes(Path.Combine(saved, "grande.bin")));
        Assert.Equal(File.ReadAllBytes(big), File.ReadAllBytes(Path.Combine(saved, "grande (1).bin")));
        Assert.Equal(File.ReadAllBytes(small), File.ReadAllBytes(Path.Combine(saved, "pasta", "nota.txt")));
        Assert.True(File.Exists(Path.Combine(saved, "pasta", "nota (1).txt")));
        Assert.Equal(0, new FileInfo(Path.Combine(saved, "vazio.txt")).Length);
        var received = b.Transfers.First(t => !t.Outgoing);
        Assert.Equal(TransferState.Done, received.State);
        Assert.Equal(3, received.Saved.Count);

        // No sentido contrario, com o mesmo emparelhamento.
        var back = b.SendFiles(a.Identity.Id, [new SendItem(small, "volta.txt")]);
        await Until(() => a.PendingOffers.Count > 0);
        a.AcceptOffer(a.PendingOffers.Single());
        await Until(() => !back.Active);
        Assert.Equal(TransferState.Done, back.State);
        Assert.Equal(File.ReadAllBytes(small), File.ReadAllBytes(Path.Combine(a.SaveDir, "volta.txt")));
        await Until(() => !Directory.Exists(Path.Combine(a.SaveDir, ".dropwith-tmp", back.Tid)));
    }

    [Fact]
    public async Task Recusar_expirar_e_cancelar()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b", offerTimeout: TimeSpan.FromSeconds(1));
        await Pair(a, b);
        var file = MakeFile("a.txt", 100);

        var declined = a.SendFiles(b.Identity.Id, [new SendItem(file, "a.txt")]);
        await Until(() => b.PendingOffers.Count > 0);
        b.DeclineOffer(b.PendingOffers.Single());
        await Until(() => !declined.Active);
        Assert.Equal(TransferState.Declined, declined.State);

        var expired = a.SendFiles(b.Identity.Id, [new SendItem(file, "a.txt")]);
        await Until(() => !expired.Active);
        Assert.Equal(TransferState.Declined, expired.State);

        await Pair(b, a);
        var cancelled = b.SendFiles(a.Identity.Id, [new SendItem(file, "a.txt")]);
        await Until(() => a.PendingOffers.Count > 0);
        var offer = a.PendingOffers.Single();
        b.CancelTransfer(cancelled);
        Assert.Equal(TransferState.Cancelled, cancelled.State);
        await Until(() => offer.Transfer.State == TransferState.Cancelled);
        Assert.Empty(Directory.EnumerateFiles(a.SaveDir, "*", SearchOption.AllDirectories));
    }

    [Fact]
    public async Task Aceitar_automaticamente_vale_so_para_quem_o_ligou()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b");
        await Pair(a, b);
        b.SetAutoAccept(a.Identity.Id, true);
        Assert.True(b.Peers.Single().AutoAccept);
        Assert.False(a.Peers.Single().AutoAccept);

        var asked = false;
        b.Changed += () => asked |= b.PendingOffers.Count > 0;
        var sent = a.SendFiles(b.Identity.Id, [new SendItem(MakeFile("auto.txt", 500), "auto.txt")]);
        await Until(() => !sent.Active);
        Assert.Equal(TransferState.Done, sent.State);
        Assert.False(asked);
        Assert.Equal(500, new FileInfo(Path.Combine(b.SaveDir, "auto.txt")).Length);

        // b -> a: a nao ligou nada, continua a perguntar.
        var back = b.SendFiles(a.Identity.Id, [new SendItem(MakeFile("volta.txt", 50), "volta.txt")]);
        await Until(() => a.PendingOffers.Count > 0);
        a.DeclineOffer(a.PendingOffers.Single());
        await Until(() => !back.Active);
        Assert.Equal(TransferState.Declined, back.State);

        b.SetAutoAccept(a.Identity.Id, false);
        var again = a.SendFiles(b.Identity.Id, [new SendItem(MakeFile("n2.txt", 50), "n2.txt")]);
        await Until(() => b.PendingOffers.Count > 0);
        b.DeclineOffer(b.PendingOffers.Single());
        await Until(() => !again.Active);
    }

    [Fact]
    public async Task Sem_emparelhamento_ou_com_outro_certificado_e_recusado()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b");
        var c = await MakeNode("c");
        await Pair(a, b);

        using (var stranger = new PeerClient("127.0.0.1", b.Port, selfId: a.Identity.Id, token: new string('a', 64)))
        {
            var error = await Assert.ThrowsAsync<PeerHttpException>(
                () => stranger.Post("/offer", new JsonObject { ["tid"] = "abcdefgh12" }));
            Assert.Equal(401, error.Status);
        }

        // O endereco de b passa a ser o de c: o certificado fixado nao coincide.
        b.Forget(a.Identity.Id);
        await b.DisposeAsync();
        _nodes.Remove(b);
        using var pinned = new PeerClient("127.0.0.1", c.Port, pin: b.Identity.Fingerprint);
        var failure = await Assert.ThrowsAnyAsync<Exception>(() => pinned.Get("/info"));
        Assert.Equal("bad_certificate", DropNode.ErrorCode(failure));
    }

    [Fact]
    public async Task Servidor_valida_nomes_offset_e_hash()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b");
        await Pair(a, b);
        string token;
        {
            var state = JsonNode.Parse(File.ReadAllText(Path.Combine(_root, "a", "state.json")))!;
            token = state["trusted"]![0]!["token"]!.GetValue<string>();
        }
        using var client = new PeerClient("127.0.0.1", b.Port, b.Identity.Fingerprint, a.Identity.Id, token);
        var data = new byte[1000];
        new Random(7).NextBytes(data);

        async Task<string> Offer(string name)
        {
            var tid = Hex.Random(8);
            var offer = client.Post("/offer", new JsonObject
            {
                ["tid"] = tid,
                ["files"] = new JsonArray(new JsonObject { ["id"] = "f0", ["name"] = name, ["size"] = data.Length }),
            }, TimeSpan.FromSeconds(30));
            await Until(() => b.PendingOffers.Count > 0);
            b.AcceptOffer(b.PendingOffers.Single());
            Assert.True((await offer)["accepted"]!.GetValue<bool>());
            return tid;
        }

        Task<JsonObject> Put(string tid, int offset, byte[] bytes) => client.Put(
            "/file",
            new Dictionary<string, string> { ["tid"] = tid, ["fid"] = "f0", ["offset"] = offset.ToString() },
            new ByteArrayContent(bytes),
            CancellationToken.None);

        // Retoma: metade, offset errado, o resto.
        var tid = await Offer("../../fora/CON.txt");
        Assert.Equal(400, (await Put(tid, 0, data[..400]))["received"]!.GetValue<int>());
        var wrong = await Assert.ThrowsAsync<PeerHttpException>(() => Put(tid, 0, data));
        Assert.Equal("offset", wrong.Code);
        Assert.Equal(400, wrong.Body["received"]!.GetValue<int>());
        await Put(tid, 400, data[400..]);
        var tooMuch = await Assert.ThrowsAsync<PeerHttpException>(() => Put(tid, 1000, [1]));
        Assert.Equal("too_much", tooMuch.Code);

        tid = await Offer("../../fora/CON.txt");
        await Put(tid, 0, data);
        await client.Post("/finish", new JsonObject
        {
            ["tid"] = tid,
            ["hashes"] = new JsonObject { ["f0"] = Hex.Sha256(data) },
        });
        // O nome malicioso ficou dentro da pasta de destino.
        Assert.Equal(data, File.ReadAllBytes(Path.Combine(b.SaveDir, "fora", "_CON.txt")));
        Assert.False(Directory.Exists(Path.Combine(_root, "fora")));

        tid = await Offer("mau.bin");
        await Put(tid, 0, data);
        var mismatch = await Assert.ThrowsAsync<PeerHttpException>(() => client.Post("/finish", new JsonObject
        {
            ["tid"] = tid,
            ["hashes"] = new JsonObject { ["f0"] = new string('0', 64) },
        }));
        Assert.Equal("hash_mismatch", mismatch.Code);
        Assert.False(File.Exists(Path.Combine(b.SaveDir, "mau.bin")));
    }

    [Fact]
    public async Task O_emparelhamento_sobrevive_a_reinicio()
    {
        var a = await MakeNode("a");
        var b = await MakeNode("b");
        await Pair(a, b);
        var fingerprint = b.Identity.Fingerprint;
        await b.DisposeAsync();
        _nodes.Remove(b);

        var again = await MakeNode("b");
        Assert.Equal(fingerprint, again.Identity.Fingerprint);
        Assert.Equal("b", again.Name);
        Assert.Contains(again.Peers, p => p.Id == a.Identity.Id && p.Trusted);

        // A porta mudou: a adicionar por endereco actualiza o caminho.
        Assert.Equal(again.Identity.Id, await a.AddByAddress("127.0.0.1", again.Port));
        var file = MakeFile("depois.txt", 50);
        var sent = a.SendFiles(again.Identity.Id, [new SendItem(file, "depois.txt")]);
        await Until(() => again.PendingOffers.Count > 0);
        again.AcceptOffer(again.PendingOffers.Single());
        await Until(() => !sent.Active);
        Assert.Equal(TransferState.Done, sent.State);
        await Assert.ThrowsAsync<NodeException>(() => a.AddByAddress("127.0.0.1", a.Port));
    }

    [Fact]
    public void Nomes_sao_limpos_como_no_lado_Dart()
    {
        Assert.Equal("a/b.txt", Names.SanitizeRelativePath("/a//..\\b.txt"));
        Assert.Equal("ficheiro", Names.SanitizeRelativePath("../.."));
        Assert.Equal("_nul.txt/x_y", Names.SanitizeRelativePath("nul.txt/x:y. "));
        Assert.Equal("Dispositivo", Names.Clean(" \n "));
        Assert.Equal(40, Names.Clean(new string('x', 90)).Length);
    }
}
