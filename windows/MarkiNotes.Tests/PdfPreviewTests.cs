using Xunit;
using Xunit.Abstractions;

[assembly: System.Runtime.Versioning.SupportedOSPlatform("windows")]

namespace MarkiNotes;

public sealed class PdfPreviewTests(ITestOutputHelper output)
{
    [Fact]
    public void RendersFirstPageWithPdfium()
    {
        var path = Path.Combine(Path.GetTempPath(), $"markinotes-{Guid.NewGuid():N}.pdf");
        var ink = "0 0 1 rg 20 20 140 60 re f";
        var objects = new[]
        {
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 180 100] /Contents 4 0 R >>",
            $"<< /Length {ink.Length} >>\nstream\n{ink}\nendstream"
        };
        var pdf = "%PDF-1.4\n";
        var offsets = new List<int>();
        for (var index = 0; index < objects.Length; index++)
        {
            offsets.Add(pdf.Length);
            pdf += $"{index + 1} 0 obj\n{objects[index]}\nendobj\n";
        }
        var xref = pdf.Length;
        pdf += "xref\n0 5\n0000000000 65535 f \n";
        foreach (var offset in offsets) pdf += $"{offset:D10} 00000 n \n";
        pdf += $"trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n";
        File.WriteAllText(path, pdf);
        try
        {
            var bytes = File.ReadAllBytes(path);
            var count = PDFtoImage.Conversion.GetPageCount(bytes);
            output.WriteLine($"pages={count}");
            using var bitmap = PDFtoImage.Conversion.ToImage(bytes, 0);
            output.WriteLine($"bitmap={bitmap.Width}x{bitmap.Height}");
            using var image = SkiaSharp.SKImage.FromBitmap(bitmap);
            using var data = image.Encode(SkiaSharp.SKEncodedImageFormat.Png, 90);
            Assert.NotNull(data);
            Assert.True(data!.Size > 100);
        }
        finally { File.Delete(path); }
    }
}
