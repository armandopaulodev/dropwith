// Gera os icones do desktop a partir de assets/icon-1024.png.
// Correr a partir da raiz do repositorio:  dotnet run --project tools/icon
//
// Os icones do Android vem directamente do IconKitchen (android/.../res/mipmap-*)
// e nao passam por aqui.

using SkiaSharp;

using var source = SKBitmap.Decode("assets/icon-1024.png");

// inset: margem transparente a volta (o macOS espera cerca de 10%).
// round: raio dos cantos em fraccao do lado.
byte[] Rounded(int size, float inset = 0, float round = 0.225f, SKRect? crop = null)
{
    using var bitmap = new SKBitmap(size, size, SKColorType.Rgba8888, SKAlphaType.Premul);
    using var canvas = new SKCanvas(bitmap);
    canvas.Clear(SKColors.Transparent);
    var margin = size * inset;
    var side = size - 2 * margin;
    var box = new SKRect(margin, margin, margin + side, margin + side);
    using var clip = new SKPath();
    clip.AddRoundRect(box, side * round, side * round);
    canvas.ClipPath(clip, antialias: true);
    using var image = SKImage.FromBitmap(source);
    using var paint = new SKPaint { IsAntialias = true };
    canvas.DrawImage(
        image,
        crop ?? new SKRect(0, 0, source.Width, source.Height),
        box,
        new SKSamplingOptions(SKCubicResampler.Mitchell),
        paint);
    return Encode(bitmap);
}

// So o traco, sem fundo: o brilho do desenho passa a ser a opacidade. Serve
// de icone "template" na barra de menus do macOS, que o pinta conforme o tema.
byte[] Outline(int size)
{
    // O desenho ocupa o centro da imagem; corta-se a margem escura.
    var crop = new SKRectI(236, 212, 812, 788);
    using var cut = new SKBitmap(crop.Width, crop.Height, SKColorType.Rgba8888, SKAlphaType.Unpremul);
    for (var y = 0; y < crop.Height; y++)
    {
        for (var x = 0; x < crop.Width; x++)
        {
            var c = source.GetPixel(crop.Left + x, crop.Top + y);
            var light = Math.Max(c.Red, Math.Max(c.Green, c.Blue));
            var alpha = (byte)Math.Clamp((light - 70) * 255 / 110, 0, 255);
            cut.SetPixel(x, y, new SKColor(0, 0, 0, alpha));
        }
    }
    using var small = cut.Resize(new SKImageInfo(size, size, SKColorType.Rgba8888, SKAlphaType.Unpremul),
        new SKSamplingOptions(SKCubicResampler.Mitchell));
    return Encode(small);
}

byte[] Encode(SKBitmap bitmap)
{
    using var data = bitmap.Encode(SKEncodedImageFormat.Png, 100);
    return data.ToArray();
}

// A marca do GitHub (design/github-mark.path, grelha de 24) a branco, para a
// app Android a pintar na cor do tema.
byte[] GithubMark(int size)
{
    using var surface = SKSurface.Create(new SKImageInfo(size, size, SKColorType.Rgba8888, SKAlphaType.Premul));
    var canvas = surface.Canvas;
    canvas.Clear(SKColors.Transparent);
    canvas.Scale(size / 24f);
    using var path = SKPath.ParseSvgPathData(File.ReadAllText("design/github-mark.path").Trim());
    using var paint = new SKPaint { Color = SKColors.White, IsAntialias = true };
    canvas.DrawPath(path, paint);
    using var image = surface.Snapshot();
    using var data = image.Encode(SKEncodedImageFormat.Png, 100);
    return data.ToArray();
}

void Write(string path, byte[] bytes)
{
    Directory.CreateDirectory(Path.GetDirectoryName(path)!);
    File.WriteAllBytes(path, bytes);
    Console.WriteLine(path);
}

const string Assets = "desktop/Dropwith.Desktop/Assets";

// Windows: um .ico com varias resolucoes (cada entrada e um PNG).
{
    int[] sizes = [16, 24, 32, 48, 64, 128, 256];
    var images = sizes.Select(s => Rounded(s)).ToArray();
    using var ico = new MemoryStream();
    using var writer = new BinaryWriter(ico);
    writer.Write((short)0);
    writer.Write((short)1);
    writer.Write((short)sizes.Length);
    var offset = 6 + 16 * sizes.Length;
    for (var i = 0; i < sizes.Length; i++)
    {
        writer.Write((byte)(sizes[i] == 256 ? 0 : sizes[i]));
        writer.Write((byte)(sizes[i] == 256 ? 0 : sizes[i]));
        writer.Write((byte)0);
        writer.Write((byte)0);
        writer.Write((short)1);
        writer.Write((short)32);
        writer.Write(images[i].Length);
        writer.Write(offset);
        offset += images[i].Length;
    }
    foreach (var image in images) writer.Write(image);
    writer.Flush();
    Write($"{Assets}/dropwith.ico", ico.ToArray());
}

// Dentro da janela (cabecalho) e na barra de menus.
// O logotipo dentro da janela e pequeno: corta-se a margem para o desenho se ler.
Write($"{Assets}/dropwith.png", Rounded(192, crop: new SKRect(176, 152, 872, 848)));
// O mesmo logotipo no cabecalho da app Android.
Write("assets/icon-192.png", Rounded(192, crop: new SKRect(176, 152, 872, 848)));
Write($"{Assets}/tray-template.png", Outline(44));
Write("assets/github-mark.png", GithubMark(96));

// macOS: as imagens do .iconset; o publish.sh converte-as com o iconutil.
foreach (var size in new[] { 16, 32, 128, 256, 512 })
{
    Write($"{Assets}/dropwith.iconset/icon_{size}x{size}.png", Rounded(size, 0.1f));
    Write($"{Assets}/dropwith.iconset/icon_{size}x{size}@2x.png", Rounded(size * 2, 0.1f));
}
