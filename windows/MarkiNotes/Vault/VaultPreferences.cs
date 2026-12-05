using System.Text.Json;

namespace MarkiNotes;

internal sealed class VaultPreferences
{
    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarkiNotes", "vaults.json");

    public List<string> Recents { get; init; } = [];
    public Dictionary<string, List<string>> Pins { get; init; } = new(StringComparer.OrdinalIgnoreCase);

    public static VaultPreferences Load()
    {
        try { return JsonSerializer.Deserialize<VaultPreferences>(File.ReadAllText(SettingsPath)) ?? new(); }
        catch (IOException) { return new(); }
        catch (UnauthorizedAccessException) { return new(); }
        catch (JsonException) { return new(); }
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
        var temporary = SettingsPath + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(this));
            File.Move(temporary, SettingsPath, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
