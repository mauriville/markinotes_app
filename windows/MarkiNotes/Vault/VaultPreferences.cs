using System.Text.Json;

namespace MarkiNotes;

internal sealed class VaultPreferences
{
    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarkiNotes", "vaults.json");

    public List<string> Recents { get; init; } = [];
    public Dictionary<string, List<string>> Pins { get; init; } = new(StringComparer.OrdinalIgnoreCase);
    public string? OpenVault { get; set; }
    public double SidebarWidth { get; set; } = 200;
    public double NotesWidth { get; set; } = 265;
    public bool SidebarHidden { get; set; }
    public string EditorMode { get; set; } = "livePreview";
    public string EditingMode { get; set; } = "livePreview";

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
