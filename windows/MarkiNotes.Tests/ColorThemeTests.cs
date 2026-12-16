using System.Text.RegularExpressions;
using Xunit;

namespace MarkiNotes;

public sealed class ColorThemeTests
{
    [Fact]
    public void NativeAccentsMatchEditor()
    {
        var css = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "editor-style.css"));
        foreach (var theme in ThemePalette.Options)
        {
            var selector = theme.Id == "blue" ? ":root" : $":root:where([data-theme=\"{theme.Id}\"])";
            var pattern = Regex.Escape(selector) + @"\s*\{[^}]*--accent:\s*light-dark\(\s*(#[a-f0-9]{6})\s*,\s*(#[a-f0-9]{6})\s*\)";
            var match = Regex.Match(css, pattern, RegexOptions.IgnoreCase);
            Assert.True(match.Success, $"Missing editor accent for {theme.Title}");
            Assert.Equal($"#{theme.Light:x6}", match.Groups[1].Value, ignoreCase: true);
            Assert.Equal($"#{theme.Dark:x6}", match.Groups[2].Value, ignoreCase: true);
        }
    }
}
