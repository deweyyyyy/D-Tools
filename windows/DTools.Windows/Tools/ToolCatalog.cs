using System;
using System.Collections.Generic;
using System.Linq;

namespace DTools.Tools;

public enum Kind { Any, Image, Pdf, Video, ImageOrPdf }

/// One entry in the right-click menu / Tools tab.
public sealed record ToolEntry(string Id, string Title, Kind AppliesTo = Kind.Any, string? Icon = null,
    bool SeparatorBefore = false, string? SubGroup = null, string? Glyph = null);

public sealed record MenuGroup(string Key, IReadOnlyList<ToolEntry> Entries);

public static class ToolCatalog
{
    // Segoe Fluent Icons glyphs for the Tools tab.
    public static readonly ToolEntry[] All =
    [
        new("send", "Send to FlexDrop", Icon: "app", Glyph: ""),
        new("send-options", "Send to FlexDrop with options…", Glyph: ""),

        new("img-compress", "Compress", Kind.Image, Glyph: ""),
        new("img-jpg", "Convert to JPEG", Kind.Image, Glyph: ""),
        new("img-png", "Convert to PNG", Kind.Image, Glyph: ""),
        new("img-50", "Resize to 50%", Kind.Image, SeparatorBefore: true, Glyph: ""),
        new("img-1920", "Resize to 1920 px", Kind.Image, Glyph: ""),
        new("img-1280", "Resize to 1280 px", Kind.Image, Glyph: ""),
        new("img-pdf", "Combine into one PDF", Kind.Image, SeparatorBefore: true, Glyph: ""),
        new("ocr", "Copy text (OCR)", Kind.ImageOrPdf, Glyph: ""),

        new("pdf-merge", "Merge PDFs", Kind.Pdf, Glyph: ""),
        new("pdf-split", "Split into pages", Kind.Pdf, Glyph: ""),
        new("pdf-extract", "Extract pages…", Kind.Pdf, Glyph: ""),
        new("pdf-rotate", "Rotate 90°", Kind.Pdf, Glyph: ""),
        new("pdf-images", "Pages to images", Kind.Pdf, SeparatorBefore: true, Glyph: ""),
        new("pdf-compress", "Compress (scan quality)", Kind.Pdf, Glyph: ""),

        new("video-compress", "Compress to MP4 (1080p)", Kind.Video, Glyph: ""),
        new("video-720", "Make small MP4 (720p)", Kind.Video, Glyph: ""),
        new("video-audio", "Extract audio (M4A)", Kind.Video, Glyph: ""),

        new("zip", "Compress to ZIP", Glyph: ""),
        new("rename", "Rename in bulk…", Glyph: ""),
    ];

    public static ToolEntry Get(string id) => All.FirstOrDefault(t => t.Id == id) ?? throw new ArgumentException("Unknown tool " + id);

    static ToolEntry T(string id, string? title = null, bool sep = false) =>
        Get(id) with { Title = title ?? Get(id).Title, SeparatorBefore = sep };

    /// Cascading Explorer menus (registry keys DTools.Menu.&lt;Key&gt;).
    public static readonly MenuGroup[] MenuGroups =
    [
        new("Files",
        [
            T("send"), T("send-options"),
            new("images", "Images", SeparatorBefore: true, SubGroup: "Images"),
            new("pdf", "PDF", SubGroup: "Pdf"),
            new("video", "Video", SubGroup: "Video"),
            T("ocr", "Copy text (OCR)", sep: true), T("zip"), T("rename"),
        ]),
        new("Folders", [T("send"), T("zip", sep: true), T("rename")]),
        new("Images", All.Where(t => t.AppliesTo == Kind.Image).ToList()),
        new("Pdf", All.Where(t => t.AppliesTo == Kind.Pdf).ToList()),
        new("Video", All.Where(t => t.AppliesTo == Kind.Video).ToList()),
    ];
}
