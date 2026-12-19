using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using PdfSharp.Drawing;
using PdfSharp.Pdf;
using PdfSharp.Pdf.IO;

namespace DTools.Tools;

/// PDF page work with PDFsharp (MIT).
public static class PdfTools
{
    static PdfDocument OpenImport(string path)
    {
        try { return PdfReader.Open(path, PdfDocumentOpenMode.Import); }
        catch (PdfReaderException ex) when (ex.Message.Contains("password", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException($"“{Path.GetFileName(path)}” is password-protected.");
        }
    }

    public static string Merge(IReadOnlyList<string> files)
    {
        using var outDoc = new PdfDocument();
        foreach (var f in files)
        {
            using var src = OpenImport(f);
            foreach (var p in src.Pages) outDoc.AddPage(p);
        }
        var dest = DTools.FileUtil.Unique(Path.Combine(Path.GetDirectoryName(files[0])!, "Merged.pdf"));
        outDoc.Save(dest);
        return dest;
    }

    /// One PDF per page, in a new folder next to the source.
    public static string Split(string file)
    {
        using var src = OpenImport(file);
        var dir = DTools.FileUtil.Unique(Path.Combine(Path.GetDirectoryName(file)!, Path.GetFileNameWithoutExtension(file) + " (pages)"));
        Directory.CreateDirectory(dir);
        var stem = Path.GetFileNameWithoutExtension(file);
        int digits = src.PageCount.ToString().Length;
        for (int i = 0; i < src.PageCount; i++)
        {
            using var one = new PdfDocument();
            one.AddPage(src.Pages[i]);
            one.Save(Path.Combine(dir, $"{stem} p{(i + 1).ToString().PadLeft(digits, '0')}.pdf"));
        }
        return dir;
    }

    /// "1-3, 5, 8-" → zero-based page indexes.
    public static List<int> ParsePages(string spec, int count)
    {
        var list = new List<int>();
        foreach (var part in spec.Split([',', ' ', ';'], StringSplitOptions.RemoveEmptyEntries))
        {
            var bits = part.Split('-', '–');
            if (bits.Length == 1 && int.TryParse(bits[0], out var one)) { if (one >= 1 && one <= count) list.Add(one - 1); }
            else if (bits.Length == 2)
            {
                int a = int.TryParse(bits[0], out var x) ? x : 1;
                int b = int.TryParse(bits[1], out var y) ? y : count;
                for (int p = Math.Max(1, a); p <= Math.Min(count, b); p++) list.Add(p - 1);
            }
        }
        return list.Distinct().ToList();
    }

    public static int PageCount(string file)
    {
        using var src = OpenImport(file);
        return src.PageCount;
    }

    public static string Extract(string file, string spec)
    {
        using var src = OpenImport(file);
        var pages = ParsePages(spec, src.PageCount);
        if (pages.Count == 0) throw new InvalidOperationException($"No pages match “{spec}”. This PDF has {src.PageCount} pages.");
        using var outDoc = new PdfDocument();
        foreach (var i in pages) outDoc.AddPage(src.Pages[i]);
        var label = spec.Replace(" ", "").Replace("/", "-");
        if (label.Length > 30) label = label[..30];
        var dest = DTools.FileUtil.Beside(file, $" (pages {label})", ".pdf");
        outDoc.Save(dest);
        return dest;
    }

    public static string Rotate(string file, int degrees)
    {
        PdfDocument doc;
        try { doc = PdfReader.Open(file, PdfDocumentOpenMode.Modify); }
        catch (PdfReaderException ex) when (ex.Message.Contains("password", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException($"“{Path.GetFileName(file)}” is password-protected.");
        }
        using (doc)
        {
            foreach (var p in doc.Pages) p.Rotate = ((p.Rotate + degrees) % 360 + 360) % 360;
            var dest = DTools.FileUtil.Beside(file, " (rotated)", ".pdf");
            doc.Save(dest);
            return dest;
        }
    }

    /// Builds a PDF from JPEG files, one page each, page size in points.
    public static void FromJpegs(IReadOnlyList<(string jpeg, double widthPt, double heightPt)> pages, string dest)
    {
        using var doc = new PdfDocument();
        doc.Info.Creator = "D-Tools";
        foreach (var (jpeg, w, h) in pages)
        {
            var page = doc.AddPage();
            page.Width = XUnit.FromPoint(w);
            page.Height = XUnit.FromPoint(h);
            using var gfx = XGraphics.FromPdfPage(page);
            using var img = XImage.FromFile(jpeg);
            gfx.DrawImage(img, 0, 0, w, h);
        }
        doc.Save(dest);
    }
}
