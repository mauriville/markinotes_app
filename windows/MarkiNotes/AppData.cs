namespace MarkiNotes;

internal static class AppData
{
    public static string DirectoryPath { get; } = Path.TrimEndingDirectorySeparator(Path.GetFullPath(
        Environment.GetEnvironmentVariable("MARKINOTES_DATA_DIR") is { Length: > 0 } path ? path :
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MarkiNotes")));
}
