using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private void ThemeMenuOpening(object sender, object args)
    {
        var menu = (MenuFlyout)sender;
        menu.Items.Clear();
        var selected = ThemePalette.Find(preferences.ColorTheme);
        foreach (var theme in ThemePalette.Options)
        {
            var accent = Workspace.ActualTheme == ElementTheme.Dark ? theme.Dark : theme.Light;
            var item = new RadioMenuFlyoutItem
            {
                Text = theme.Title,
                GroupName = "ColorTheme",
                IsChecked = theme == selected,
                Icon = new FontIcon { Glyph = "\u25CF", FontSize = 10, Foreground = new SolidColorBrush(ColorThemes.ToColor(accent)) }
            };
            item.Click += async (_, _) =>
            {
                preferences.ColorTheme = theme.Id;
                SavePreferences();
                try { await editor.SetThemeAsync(theme.Id); }
                catch (Exception error) { ShowError(error, "Couldn't update the editor theme"); }
                if (preferences.ColorTheme != theme.Id) return;
                try { terminal.SetTheme(theme); }
                catch (Exception error) { ShowError(error, "Couldn't update the terminal theme"); }
                try { colors.Apply(theme); }
                catch (Exception error) { ShowError(error, "Couldn't update the workspace theme"); }
            };
            menu.Items.Add(item);
        }
    }
}

internal sealed class ColorThemes
{
    private readonly SolidColorBrush[] lightBrushes;
    private readonly SolidColorBrush[] darkBrushes;
    private readonly List<(SolidColorBrush Brush, double ExtraOpacity)> selectionBrushes = [];

    internal ColorThemes(ThemePalette.Theme theme)
    {
        var light = new ResourceDictionary();
        var dark = new ResourceDictionary();
        InitializeResources(light, dark, theme);
        AddSelectionBrushes(light);
        AddSelectionBrushes(dark);
        lightBrushes = light.Values.OfType<SolidColorBrush>().Distinct().ToArray();
        darkBrushes = dark.Values.OfType<SolidColorBrush>().Distinct().ToArray();
        var resources = new ResourceDictionary();
        resources.ThemeDictionaries["Light"] = light;
        resources.ThemeDictionaries["Dark"] = dark;
        Application.Current.Resources.MergedDictionaries.Add(resources);
    }

    internal void Apply(ThemePalette.Theme theme)
    {
        // Keep the resource entries intact after XAML has resolved them.
        var light = ToColor(theme.Light);
        var dark = ToColor(theme.Dark);
        foreach (var brush in lightBrushes) brush.Color = light;
        foreach (var brush in darkBrushes) brush.Color = dark;
    }

    private static void InitializeResources(ResourceDictionary light, ResourceDictionary dark, ThemePalette.Theme theme)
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

    internal void SetWindowActive(bool active)
    {
        foreach (var (brush, extra) in selectionBrushes)
            brush.Opacity = (active ? 0.30 : 0.18) + extra;
    }

    private void AddSelectionBrushes(ResourceDictionary resources)
    {
        var accent = (SolidColorBrush)resources["AccentFillColorDefaultBrush"];
        foreach (var prefix in new[] { "NavigationViewItemBackgroundSelected", "ListViewItemBackgroundSelected" })
        {
            Add(prefix, 0);
            Add(prefix + "PointerOver", 0.04);
            Add(prefix + "Pressed", 0.08);
        }

        void Add(string key, double extra)
        {
            var brush = new SolidColorBrush(accent.Color) { Opacity = 0.30 + extra };
            resources[key] = brush;
            selectionBrushes.Add((brush, extra));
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
        var created = new SolidColorBrush(color) { Opacity = opacity };
        resources[key] = created;
        return created;
    }

    internal static Color ToColor(uint rgb) =>
        Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    private static Color Mix(Color color, int toward, int amount, int total)
    {
        byte Blend(byte component) => (byte)((component * (total - amount) + toward * amount) / total);
        return Color.FromArgb(255, Blend(color.R), Blend(color.G), Blend(color.B));
    }
}
