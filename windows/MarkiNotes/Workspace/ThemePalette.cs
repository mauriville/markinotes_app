namespace MarkiNotes;

internal static class ThemePalette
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

    internal static Theme Find(string? id) => Options.FirstOrDefault(theme => theme.Id == id) ?? Options[0];
}
