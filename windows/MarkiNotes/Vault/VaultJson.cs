using System.Text.Json.Serialization;

namespace MarkiNotes;

[JsonSerializable(typeof(VaultPreferences))]
internal sealed partial class PreferencesJson : JsonSerializerContext;

[JsonSourceGenerationOptions(PropertyNameCaseInsensitive = true)]
[JsonSerializable(typeof(VaultFolder.Settings))]
internal sealed partial class ObsidianJson : JsonSerializerContext;
