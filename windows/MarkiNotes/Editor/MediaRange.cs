using System.Globalization;

namespace MarkiNotes.Editor;

internal readonly record struct MediaRange(long Offset, long Length)
{
    public static MediaRange? Parse(string header, long size)
    {
        if (size <= 0 || !header.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase)) return null;
        var parts = header[6..].Split('-');
        if (parts.Length != 2) return null;
        if (parts[0].Length == 0)
        {
            if (!Number(parts[1], out var suffix) || suffix == 0) return null;
            var length = Math.Min(size, suffix);
            return new(size - length, length);
        }
        if (!Number(parts[0], out var start) || start >= size) return null;
        var end = size - 1;
        if (parts[1].Length != 0)
        {
            if (!Number(parts[1], out var requestedEnd) || requestedEnd < start) return null;
            end = Math.Min(end, requestedEnd);
        }
        return new(start, end - start + 1);

        static bool Number(string text, out long number) =>
            long.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out number);
    }
}

internal sealed partial class MediaStream(FileStream file, MediaRange range) : Stream
{
    private long position;
    public override bool CanRead => true;
    public override bool CanSeek => true;
    public override bool CanWrite => false;
    public override long Length => range.Length;
    public override long Position { get => position; set => Seek(value, SeekOrigin.Begin); }

    public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

    public override int Read(Span<byte> buffer)
    {
        var size = (int)Math.Min(buffer.Length, Length - position);
        if (size == 0) return 0;
        file.Position = range.Offset + position;
        var read = file.Read(buffer[..size]);
        position += read;
        return read;
    }

    public override long Seek(long offset, SeekOrigin origin)
    {
        var next = checked(offset + (origin switch
        {
            SeekOrigin.Begin => 0, SeekOrigin.Current => position, SeekOrigin.End => Length,
            _ => throw new ArgumentOutOfRangeException(nameof(origin))
        }));
        if (next < 0 || next > Length) throw new IOException("Seek outside the media range.");
        return position = next;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) file.Dispose();
        base.Dispose(disposing);
    }

    public override void Flush() { }
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
}
