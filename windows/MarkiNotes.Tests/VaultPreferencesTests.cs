using System.Text.Json;
using Xunit;

namespace MarkiNotes;

public sealed class VaultPreferencesTests
{
    [Fact]
    public void ThemeDefaultsToBlueAndRoundTrips()
    {
        Assert.Equal("blue", JsonSerializer.Deserialize<VaultPreferences>("{}")!.ColorTheme);
        var saved = JsonSerializer.Serialize(new VaultPreferences { ColorTheme = "rose" });
        Assert.Equal("rose", JsonSerializer.Deserialize<VaultPreferences>(saved)!.ColorTheme);
    }
}
