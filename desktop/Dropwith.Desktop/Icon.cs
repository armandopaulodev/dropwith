using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Media;

namespace Dropwith.Desktop;

/// <summary>
/// Icone de traco (Lucide, grelha de 24) desenhado na cor do texto. As
/// geometrias estao em Tokens.axaml (IconSmartphone, IconSend, ...).
/// </summary>
public sealed class Icon : Control
{
    public static readonly StyledProperty<Geometry?> DataProperty =
        AvaloniaProperty.Register<Icon, Geometry?>(nameof(Data));

    public static readonly StyledProperty<IBrush?> ForegroundProperty =
        TextElement.ForegroundProperty.AddOwner<Icon>();

    public static readonly StyledProperty<double> SizeProperty =
        AvaloniaProperty.Register<Icon, double>(nameof(Size), 20);

    /// <summary>Preencher a forma em vez de a tracar (marcas, como a do GitHub).</summary>
    public static readonly StyledProperty<bool> FilledProperty =
        AvaloniaProperty.Register<Icon, bool>(nameof(Filled));

    public bool Filled
    {
        get => GetValue(FilledProperty);
        set => SetValue(FilledProperty, value);
    }

    static Icon()
    {
        AffectsRender<Icon>(DataProperty, ForegroundProperty, SizeProperty, FilledProperty);
        AffectsMeasure<Icon>(SizeProperty);
    }

    public Geometry? Data
    {
        get => GetValue(DataProperty);
        set => SetValue(DataProperty, value);
    }

    public IBrush? Foreground
    {
        get => GetValue(ForegroundProperty);
        set => SetValue(ForegroundProperty, value);
    }

    public double Size
    {
        get => GetValue(SizeProperty);
        set => SetValue(SizeProperty, value);
    }

    /// <summary>Geometria de um icone pelo nome do recurso, ou null.</summary>
    public static Geometry? Named(string key) =>
        Application.Current is { } app && app.TryFindResource(key, out var value) ? value as Geometry : null;

    protected override Size MeasureOverride(Size availableSize) => new(Size, Size);

    public override void Render(DrawingContext context)
    {
        if (Data is not { } data || Foreground is not { } brush) return;
        var scale = Size / 24;
        // O traco mantem cerca de 2px qualquer que seja o tamanho do icone.
        var pen = new Pen(brush, Math.Max(1.5, 1.8 / scale) , lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
        using (context.PushTransform(Matrix.CreateScale(scale, scale)))
        {
            if (Filled) context.DrawGeometry(brush, null, data);
            else context.DrawGeometry(null, pen, data);
        }
    }
}
