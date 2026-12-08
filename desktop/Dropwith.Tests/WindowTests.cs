using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using Dropwith.Core;
using Dropwith.Desktop;
using Xunit;

namespace Dropwith.Tests;

public static class HeadlessApp
{
    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>()
        .UseSkia()
        .WithInterFont()
        .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false });
}

/// <summary>
/// A janela verdadeira, sem ecra, ligada a um dispositivo real. Outro
/// dispositivo emparelha e envia; a janela mostra os dialogos e o resultado.
/// As imagens ficam em DROPWITH_SHOTS, se estiver definido.
/// </summary>
public sealed class WindowTests
{
    private static readonly string? Shots = Environment.GetEnvironmentVariable("DROPWITH_SHOTS");

    private static async Task Until(Func<bool> condition, int seconds = 15)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "condicao nao cumprida a tempo");
            await Task.Delay(30);
        }
    }

    private static List<string> Texts(Window window) => window.GetVisualDescendants()
        .OfType<TextBlock>().Where(t => t.IsEffectivelyVisible).Select(t => t.Text ?? "").ToList();

    private static void Click(Window window, string label)
    {
        var button = window.GetVisualDescendants().OfType<Button>()
            .Single(b => b.IsEffectivelyVisible && (b.Content as string) == label);
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }

    private static void Shot(Window window, string name)
    {
        if (Shots is null) return;
        Directory.CreateDirectory(Shots);
        // Deixa as animacoes de entrada chegar ao fim antes da imagem.
        for (var i = 0; i < 30; i++)
        {
            Thread.Sleep(20);
            Avalonia.Headless.AvaloniaHeadlessPlatform.ForceRenderTimerTick();
            Avalonia.Threading.Dispatcher.UIThread.RunJobs();
        }
        window.CaptureRenderedFrame()?.Save(Path.Combine(Shots, name + ".png"));
    }

    [Fact]
    public async Task Janela_mostra_emparelhamento_oferta_e_transferencia()
    {
        var root = Directory.CreateTempSubdirectory("dropwith_ui_").FullName;
        DropNode Make(string name) => new(
            new Store(Path.Combine(root, name, "state.json")), Path.Combine(root, name, "recebidos"), name)
        {
            PreferredPort = 0,
            EnableDiscovery = false,
        };
        await using var phone = new DropNode(
            new Store(Path.Combine(root, "phone", "state.json")),
            Path.Combine(root, "phone", "recebidos"),
            "Telemóvel do Armando",
            "android")
        {
            PreferredPort = 0,
            EnableDiscovery = false,
        };
        await phone.StartAsync();
        var mine = Make("PC do escritório");

        using var session = HeadlessUnitTestSession.StartNew(typeof(HeadlessApp));
        await session.Dispatch(async () =>
        {
            // O tema escuro e o desenho principal; as imagens mostram esse.
            Application.Current!.RequestedThemeVariant = Avalonia.Styling.ThemeVariant.Dark;
            var window = new MainWindow(() => mine);
            window.Show();
            await Until(() => mine.Started && Texts(window).Contains("Pronto a transferir · PC do escritório"));
            Assert.Contains("À procura de dispositivos…", Texts(window));
            Assert.Contains("Powered by Aptrue", Texts(window));
            Shot(window, "1-vazio");

            // O telemovel pede para emparelhar: a janela mostra o codigo.
            var pairing = await phone.StartPairing("127.0.0.1", mine.Port);
            await Until(() => Texts(window).Contains("Emparelhar com Telemóvel do Armando?"));
            // O corpo do dialogo so entra na arvore visual depois do layout.
            await Until(() => Texts(window).Contains($"{pairing.Code[..3]} {pairing.Code[3..]}"));
            Shot(window, "2-emparelhar");
            Click(window, "Coincide");
            Assert.True(await phone.ConfirmPairing(pairing));
            await Until(() => Texts(window).Contains("Android · Emparelhado · Fora da rede"));
            await mine.AddByAddress("127.0.0.1", phone.Port);
            await Until(() => Texts(window).Contains("Android · Emparelhado · Disponível"));

            // O telemovel envia: a janela pergunta, aceita-se, e fica recebido.
            var file = Path.Combine(root, "fotografia.jpg");
            File.WriteAllBytes(file, new byte[300_000]);
            var sent = phone.SendFiles(mine.Identity.Id, [new SendItem(file, "fotografia.jpg")]);
            await Until(() => Texts(window).Any(t => t.StartsWith("fotografia.jpg  (293")));
            // Com "aceitar automaticamente" marcado, o envio seguinte nao pergunta.
            window.GetVisualDescendants().OfType<CheckBox>()
                .Single(c => c.Content as string == "Aceitar automaticamente deste dispositivo").IsChecked = true;
            Shot(window, "3-oferta");
            Click(window, "Aceitar");
            await Until(() => !sent.Active);
            Assert.Equal(TransferState.Done, sent.State);
            // O aviso de ficheiro recebido aparece dentro da janela.
            await Until(() => Texts(window).Contains("Recebido de Telemóvel do Armando"));
            Assert.True(window.FindControl<Border>("Toast")!.Classes.Contains("open"));
            Shot(window, "3b-recebido-aviso");
            await Until(() => Texts(window).Contains("Android · Emparelhado · Disponível · Aceita automaticamente"));
            var second = phone.SendFiles(mine.Identity.Id, [new SendItem(file, "segunda.jpg")]);
            await Until(() => !second.Active);
            Assert.Equal(TransferState.Done, second.State);
            Assert.DoesNotContain("Aceitar", Texts(window));
            mine.SetAutoAccept(phone.Identity.Id, false);
            await Until(() => Texts(window).Contains("Android · Emparelhado · Disponível"));
            // Terminada, sai de "Em curso" no Inicio e fica em Transferencias.
            window.FindControl<RadioButton>("NavTransfers")!.IsChecked = true;
            await Until(() => Texts(window).Contains(
                "Transferência concluída · Recebido de Telemóvel do Armando"));
            Assert.Contains(Texts(window), t => t.StartsWith("fotografia.jpg · 293"));
            Assert.True(File.Exists(Path.Combine(mine.SaveDir, "fotografia.jpg")));
            Shot(window, "4-recebido");

            // Daqui para la, pelo nucleo; a janela acompanha.
            var back = mine.SendFiles(phone.Identity.Id, [new SendItem(file, "de volta.jpg")]);
            await Until(() => phone.PendingOffers.Count > 0);
            await Until(() => Texts(window).Contains("À espera de Telemóvel do Armando…"));
            phone.AcceptOffer(phone.PendingOffers.Single());
            await Until(() => !back.Active);
            await Until(() => Texts(window).Contains(
                "Transferência concluída · Enviado para Telemóvel do Armando"));
            Shot(window, "5-transferencias");

            window.FindControl<RadioButton>("NavSettings")!.IsChecked = true;
            await Until(() => Texts(window).Contains("PC do escritório"));
            Assert.Contains(mine.SaveDir, Texts(window));
            Shot(window, "6-definicoes");

            window.Close();
            return 0;
        }, CancellationToken.None);
        Directory.Delete(root, recursive: true);
    }

    [Theory]
    [InlineData("192.168.1.20", "192.168.1.20", 48321)]
    [InlineData(" https://10.0.0.5:5000/ ", "10.0.0.5", 5000)]
    [InlineData("pc-sala:48321", "pc-sala", 48321)]
    public void Endereco_valido(string text, string host, int port) =>
        Assert.Equal((host, port), MainWindow.ParseAddress(text));

    [Theory]
    [InlineData("")]
    [InlineData("1.2.3.4:abc")]
    [InlineData("1.2.3.4:70000")]
    [InlineData("a b")]
    public void Endereco_invalido(string text) => Assert.Null(MainWindow.ParseAddress(text));
}
