using System.Text.Json;
using Xunit;

namespace MarkiNotes;

public sealed class VaultPreferencesTests
{
    [Fact]
    public void ThemeDefaultsToBlueAndRoundTrips()
    {
        var type = PreferencesJson.Default.VaultPreferences;
        Assert.Equal("blue", JsonSerializer.Deserialize("{}", type)!.ColorTheme);
        var saved = JsonSerializer.Serialize(new VaultPreferences { ColorTheme = "rose" }, type);
        Assert.Equal("rose", JsonSerializer.Deserialize(saved, type)!.ColorTheme);
    }
}
