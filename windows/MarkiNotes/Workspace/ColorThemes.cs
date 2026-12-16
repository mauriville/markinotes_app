using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace MarkiNotes;

internal sealed class ColorThemes
{
    internal sealed record Theme(string Id, string Title, uint Light, uint Dark);

    internal static IReadOnlyList<Theme> Options { get; } =
    [
        new("blue", "Blue", 0x255ca8, 0x8abaff),
        new("purple", "Purple", 0x60518c, 0xb9a9e5),
        new("green", "Green", 0x276447, 0x91cfaa),
        new("orange", "Orange", 0x984820, 0xffae78),
        new("rose", "Rose", 0x993c62, 0xf2a4c4),
        new("graphite", "Graphite", 0x505050, 0xc5c5c5)
    ];

    internal static Theme Find(string id) => Options.FirstOrDefault(theme => theme.Id == id) ?? Options[0];

    private readonly ResourceDictionary light = new();
    private readonly ResourceDictionary dark = new();

    internal ColorThemes(Theme theme)
    {
        Apply(theme);
        var resources = new ResourceDictionary();
        resources.ThemeDictionaries["Light"] = light;
        resources.ThemeDictionaries["Dark"] = dark;
        Application.Current.Resources.MergedDictionaries.Add(resources);
    }

    internal void Apply(Theme theme)
    {
        var lightAccent = ToColor(theme.Light);
        var darkAccent = ToColor(theme.Dark);
        SetAccent(light, lightAccent);
        SetAccent(dark, darkAccent);
        foreach (var resources in new[] { light, dark })
        {
            resources["SystemAccentColorDark1"] = lightAccent;
            resources["SystemAccentColorDark2"] = Mix(lightAccent, 0, 1, 8);
            resources["SystemAccentColorDark3"] = Mix(lightAccent, 0, 1, 4);
            resources["SystemAccentColorLight1"] = Mix(darkAccent, 0, 1, 8);
            resources["SystemAccentColorLight2"] = darkAccent;
            resources["SystemAccentColorLight3"] = Mix(darkAccent, 255, 1, 4);
        }
    }

    private static void SetAccent(ResourceDictionary resources, Color color)
    {
        resources["SystemAccentColor"] = color;
        var fill = SetBrush(resources, "AccentFillColorDefaultBrush", color);
        SetBrush(resources, "AccentFillColorSecondaryBrush", color, 0.9);
        SetBrush(resources, "AccentFillColorTertiaryBrush", color, 0.8);
        SetBrush(resources, "AccentFillColorSelectedTextBackgroundBrush", color, 0.35);
        SetBrush(resources, "AccentTextFillColorPrimaryBrush", color);
        SetBrush(resources, "AccentTextFillColorSecondaryBrush", color);
        SetBrush(resources, "AccentTextFillColorTertiaryBrush", color);
        resources["NavigationViewSelectionIndicatorForeground"] = fill;
        resources["ListViewItemSelectionIndicatorBrush"] = fill;
    }

    private static SolidColorBrush SetBrush(ResourceDictionary resources, string key, Color color, double opacity = 1)
    {
        if (resources.TryGetValue(key, out var existing) && existing is SolidColorBrush brush)
        {
            brush.Color = color;
            return brush;
        }
        var created = new SolidColorBrush(color) { Opacity = opacity };
        resources[key] = created;
        return created;
    }

    private static Color ToColor(uint rgb) =>
        Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    private static Color Mix(Color color, int toward, int amount, int total)
    {
        byte Blend(byte component) => (byte)((component * (total - amount) + toward * amount) / total);
        return Color.FromArgb(255, Blend(color.R), Blend(color.G), Blend(color.B));
    }
}
