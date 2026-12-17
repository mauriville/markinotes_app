using System.Text.Json.Serialization;

namespace MarkiNotes.Editor;

[JsonSerializable(typeof(string))]
internal sealed partial class BridgeJson : JsonSerializerContext;
