using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using DTools.UI;

namespace DTools.Tools;

/// Runs a tool from the right-click menu or the Tools tab and reports back in a toast.
public static class FileTools
{
    public static void Reveal(string path)
    {
        try
        {
            if (Directory.Exists(path)) Process.Start("explorer.exe", $"\"{path}\"");
            else Process.Start("explorer.exe", $"/select,\"{path}\"");
        }
        catch { }
    }

    static string Plural(int n, string one, string many) => n == 1 ? $"1 {one}" : $"{n} {many}";

    public static bool Applies(ToolEntry t, string f) => t.AppliesTo switch
    {
        Kind.Image => DTools.FileUtil.IsImage(f),
        Kind.Pdf => DTools.FileUtil.IsPdf(f),
        Kind.Video => DTools.FileUtil.IsVideo(f),
        Kind.ImageOrPdf => DTools.FileUtil.IsImage(f) || DTools.FileUtil.IsPdf(f),
        _ => true,
    };

    public static void Run(string id, IReadOnlyList<string> input)
    {
        ToolEntry tool;
        try { tool = ToolCatalog.Get(id); }
        catch { Toast.Show($"Unknown tool “{id}”. Update D-Tools?", ToastKind.Error); return; }

        if (id == "send") { FlexDrop.SendFlow.Send(input); return; }
        if (id == "send-options") { FlexDrop.SendFlow.SendWithOptions(input); return; }

        var files = input.Where(f => tool.AppliesTo == Kind.Any || (File.Exists(f) && Applies(tool, f))).ToList();
        if (files.Count == 0)
        {
            var what = tool.AppliesTo switch
            {
                Kind.Image => "images", Kind.Pdf => "PDFs", Kind.Video => "videos", Kind.ImageOrPdf => "images or PDFs", _ => "files",
            };
            Toast.Show($"No {what} in the selection.", ToastKind.Info);
            return;
        }

        if (id == "rename") { RenameWindow.Open(files); return; }

        string? pageSpec = null;
        if (id == "pdf-extract")
        {
            int count = 0;
            try { count = PdfTools.PageCount(files[0]); } catch { }
            pageSpec = Prompt.Text("Extract pages", count > 0 ? $"Which pages of “{Path.GetFileName(files[0])}”? It has {count} pages."
                    : "Which pages?", "e.g. 1-3, 5", "Extract");
            if (string.IsNullOrWhiteSpace(pageSpec)) return;
        }

        _ = RunAsync(id, files, pageSpec);
    }

    static async Task RunAsync(string id, List<string> files, string? pageSpec)
    {
        var t = Toast.Begin(Starting(id, files.Count));
        try
        {
            var outputs = new List<string>();
            long before = 0, after = 0;
            string? extra = null;

            switch (id)
            {
                case "img-compress" or "img-jpg" or "img-png" or "img-50" or "img-1920" or "img-1280":
                {
                    int i = 0;
                    foreach (var f in files)
                    {
                        t.Token.ThrowIfCancellationRequested();
                        t.Update(files.Count > 1 ? $"{Starting(id, files.Count)} {++i} of {files.Count}" : Starting(id, 1), (double)i / files.Count);
                        var o = await Sta.Run(() => ImageOp(id, f));
                        if (o == null) continue;
                        before += new FileInfo(f).Length;
                        after += new FileInfo(o).Length;
                        outputs.Add(o);
                    }
                    if (id == "img-compress" && outputs.Count == 0) { t.Done("These images are already small. Nothing to save.", ToastKind.Info); return; }
                    break;
                }

                case "img-pdf":
                {
                    var tmp = DTools.FileUtil.TempDir();
                    var pages = new List<(string, double, double)>();
                    int i = 0;
                    foreach (var f in files)
                    {
                        t.Token.ThrowIfCancellationRequested();
                        t.Update($"Adding image {++i} of {files.Count}…", (double)i / files.Count);
                        var jpg = Path.Combine(tmp, $"{i}.jpg");
                        var (w, h) = await Sta.Run(() =>
                        {
                            var b = ImageTools.FitLongEdge(ImageTools.Load(f), 3000);
                            ImageTools.SaveJpeg(b, jpg, 88);
                            return (b.PixelWidth, b.PixelHeight);
                        });
                        // Fit to an A4-width page (595 pt) keeping the image's shape.
                        double pw = 595, ph = 595.0 * h / w;
                        pages.Add((jpg, pw, ph));
                    }
                    var dest = files.Count == 1
                        ? DTools.FileUtil.Beside(files[0], "", ".pdf")
                        : DTools.FileUtil.Unique(Path.Combine(Path.GetDirectoryName(files[0])!, "Images.pdf"));
                    await Task.Run(() => PdfTools.FromJpegs(pages, dest));
                    try { Directory.Delete(tmp, true); } catch { }
                    outputs.Add(dest);
                    break;
                }

                case "ocr":
                {
                    var texts = new List<string>();
                    int i = 0;
                    foreach (var f in files)
                    {
                        t.Token.ThrowIfCancellationRequested();
                        t.Update(files.Count > 1 ? $"Reading text {++i} of {files.Count}…" : "Reading text…", null);
                        var prog = new Progress<string>(s => t.Update(s, null));
                        var text = DTools.FileUtil.IsPdf(f) ? await WinRtTools.OcrPdf(f, prog) : await WinRtTools.OcrImage(f);
                        if (!string.IsNullOrWhiteSpace(text)) texts.Add(files.Count > 1 ? $"— {Path.GetFileName(f)} —\n{text}" : text);
                    }
                    var all = string.Join("\n\n", texts).Trim();
                    if (all.Length == 0)
                    {
                        t.Done($"No text found. Windows can read: {WinRtTools.OcrLanguages}.", ToastKind.Info);
                        return;
                    }
                    Clipboard.SetText(all.Replace("\n", Environment.NewLine));
                    var txt = DTools.FileUtil.Beside(files[0], files.Count > 1 ? " and more (text)" : " (text)", ".txt");
                    File.WriteAllText(txt, all.Replace("\n", Environment.NewLine));
                    t.Done($"Copied {all.Length:N0} characters of text", ToastKind.Success, "Open", () => Open(txt));
                    return;
                }

                case "pdf-merge":
                    if (files.Count < 2) { t.Done("Select two or more PDFs to merge.", ToastKind.Info); return; }
                    t.Update($"Merging {files.Count} PDFs…", null);
                    outputs.Add(await Task.Run(() => PdfTools.Merge(OrderForMerge(files))));
                    break;

                case "pdf-split":
                    foreach (var f in files) outputs.Add(await Task.Run(() => PdfTools.Split(f)));
                    break;

                case "pdf-extract":
                    outputs.Add(await Task.Run(() => PdfTools.Extract(files[0], pageSpec!)));
                    break;

                case "pdf-rotate":
                    foreach (var f in files) outputs.Add(await Task.Run(() => PdfTools.Rotate(f, 90)));
                    break;

                case "pdf-images":
                    foreach (var f in files)
                    {
                        var pages = await WinRtTools.RenderPdf(f, 2.0, new Progress<string>(s => t.Update(s, null)), t.Token);
                        var dir = DTools.FileUtil.Unique(Path.Combine(Path.GetDirectoryName(f)!, Path.GetFileNameWithoutExtension(f) + " (images)"));
                        Directory.CreateDirectory(dir);
                        int digits = pages.Count.ToString().Length;
                        foreach (var p in pages)
                            await File.WriteAllBytesAsync(Path.Combine(dir, $"{Path.GetFileNameWithoutExtension(f)} p{p.Number.ToString().PadLeft(digits, '0')}.png"), p.Png);
                        outputs.Add(dir);
                    }
                    break;

                case "pdf-compress":
                    foreach (var f in files)
                    {
                        var pages = await WinRtTools.RenderPdf(f, 150.0 / 96, new Progress<string>(s => t.Update("Compressing · " + s, null)), t.Token);
                        var tmp = DTools.FileUtil.TempDir();
                        var list = new List<(string, double, double)>();
                        foreach (var p in pages)
                        {
                            var jpg = Path.Combine(tmp, $"{p.Number}.jpg");
                            await Sta.Run(() =>
                            {
                                using var ms = new MemoryStream(p.Png);
                                var dec = System.Windows.Media.Imaging.BitmapDecoder.Create(ms,
                                    System.Windows.Media.Imaging.BitmapCreateOptions.None, System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
                                ImageTools.SaveJpeg(dec.Frames[0], jpg, 62);
                                return true;
                            });
                            list.Add((jpg, p.WidthPt, p.HeightPt));
                        }
                        var dest = DTools.FileUtil.Beside(f, " (compressed)", ".pdf");
                        await Task.Run(() => PdfTools.FromJpegs(list, dest));
                        try { Directory.Delete(tmp, true); } catch { }
                        long b = new FileInfo(f).Length, a = new FileInfo(dest).Length;
                        if (a >= b) { File.Delete(dest); continue; }
                        before += b; after += a;
                        outputs.Add(dest);
                    }
                    if (outputs.Count == 0) { t.Done("These PDFs are already compact. Nothing to save.", ToastKind.Info); return; }
                    extra = "Text in the compressed copy is no longer selectable.";
                    break;

                case "video-compress" or "video-720" or "video-audio":
                {
                    var preset = id switch
                    {
                        "video-720" => WinRtTools.VideoPreset.Mp4_720,
                        "video-audio" => WinRtTools.VideoPreset.AudioM4a,
                        _ => WinRtTools.VideoPreset.Mp4_1080,
                    };
                    int i = 0;
                    foreach (var f in files)
                    {
                        i++;
                        var label = files.Count > 1 ? $"{Starting(id, files.Count)} {i} of {files.Count}" : Starting(id, 1);
                        var prog = new Progress<double>(p => t.Update($"{label} · {p:P0}", p));
                        var o = await WinRtTools.Transcode(f, preset, prog, t.Token);
                        before += new FileInfo(f).Length;
                        after += new FileInfo(o).Length;
                        outputs.Add(o);
                    }
                    if (id == "video-audio") before = after = 0;
                    break;
                }

                case "zip":
                {
                    var parent = Path.GetDirectoryName(files[0].TrimEnd('\\'))!;
                    var name = files.Count == 1 ? Path.GetFileNameWithoutExtension(files[0].TrimEnd('\\')) : "Archive";
                    var dest = DTools.FileUtil.Unique(Path.Combine(parent, name + ".zip"));
                    t.Update($"Zipping {Plural(files.Count, "item", "items")}…", null);
                    await Task.Run(() => DTools.FileUtil.Zip(files, dest));
                    outputs.Add(dest);
                    break;
                }

                default:
                    t.Done("That tool isn’t available on Windows yet.", ToastKind.Info);
                    return;
            }

            var msg = Finished(id, outputs.Count);
            if (before > 0 && after > 0 && after < before)
                msg += $" · {DTools.FileUtil.Size(before - after)} smaller ({(1 - (double)after / before):P0})";
            if (extra != null) msg += ". " + extra;
            var first = outputs.FirstOrDefault();
            t.Done(msg, ToastKind.Success, first == null ? null : "Show", first == null ? null : () => Reveal(first));
        }
        catch (OperationCanceledException) { t.Done("Cancelled", ToastKind.Info); }
        catch (Exception ex)
        {
            Log.Write("Tool " + id, ex);
            t.Done(Friendly(ex), ToastKind.Error);
        }
    }

    /// Explorer passes files in click order; merging reads better in name order (1, 2, 10).
    static List<string> OrderForMerge(List<string> files) =>
        files.OrderBy(f => Path.GetFileName(f), new NaturalComparer()).ToList();

    static string? ImageOp(string id, string f)
    {
        var b = ImageTools.Load(f);
        switch (id)
        {
            case "img-compress":
            {
                b = ImageTools.FitLongEdge(b, 4096);
                string o;
                if (Path.GetExtension(f).Equals(".png", StringComparison.OrdinalIgnoreCase) && ImageTools.HasTransparency(b))
                {
                    b = ImageTools.FitLongEdge(b, 2560);
                    o = DTools.FileUtil.Beside(f, " (compressed)", ".png");
                    ImageTools.SavePng(b, o);
                }
                else
                {
                    o = DTools.FileUtil.Beside(f, " (compressed)", ".jpg");
                    ImageTools.SaveJpeg(b, o, 72);
                }
                if (new FileInfo(o).Length >= new FileInfo(f).Length) { File.Delete(o); return null; }
                return o;
            }
            case "img-jpg":
            {
                var o = DTools.FileUtil.Beside(f, "", ".jpg");
                ImageTools.SaveJpeg(b, o, 90);
                return o;
            }
            case "img-png":
            {
                var o = DTools.FileUtil.Beside(f, "", ".png");
                ImageTools.SavePng(b, o);
                return o;
            }
            case "img-50": return ImageTools.SaveLike(ImageTools.Scale(b, 0.5), f, " (50%)");
            case "img-1920": return ImageTools.SaveLike(ImageTools.FitLongEdge(b, 1920), f, " (1920)");
            case "img-1280": return ImageTools.SaveLike(ImageTools.FitLongEdge(b, 1280), f, " (1280)");
        }
        return null;
    }

    static void Open(string path)
    {
        try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }); } catch { }
    }

    static string Starting(string id, int n) => id switch
    {
        "img-compress" => $"Compressing {Plural(n, "image", "images")}…",
        "img-jpg" => "Converting to JPEG…",
        "img-png" => "Converting to PNG…",
        "img-50" or "img-1920" or "img-1280" => $"Resizing {Plural(n, "image", "images")}…",
        "img-pdf" => "Making a PDF…",
        "ocr" => "Reading text…",
        "pdf-merge" => "Merging PDFs…",
        "pdf-split" => "Splitting…",
        "pdf-extract" => "Extracting pages…",
        "pdf-rotate" => "Rotating…",
        "pdf-images" => "Saving pages as images…",
        "pdf-compress" => "Compressing PDF…",
        "video-compress" or "video-720" => "Converting video…",
        "video-audio" => "Extracting audio…",
        "zip" => "Zipping…",
        _ => "Working…",
    };

    static string Finished(string id, int n) => id switch
    {
        "img-compress" => $"Compressed {Plural(n, "image", "images")}",
        "img-jpg" or "img-png" => $"Converted {Plural(n, "image", "images")}",
        "img-50" or "img-1920" or "img-1280" => $"Resized {Plural(n, "image", "images")}",
        "img-pdf" => "PDF ready",
        "pdf-merge" => "Merged PDF ready",
        "pdf-split" => n == 1 ? "Split into pages" : $"Split {n} PDFs",
        "pdf-extract" => "Pages extracted",
        "pdf-rotate" => $"Rotated {Plural(n, "PDF", "PDFs")}",
        "pdf-images" => "Pages saved as images",
        "pdf-compress" => $"Compressed {Plural(n, "PDF", "PDFs")}",
        "video-compress" or "video-720" => $"Converted {Plural(n, "video", "videos")}",
        "video-audio" => "Audio saved",
        "zip" => "ZIP ready",
        _ => "Done",
    };

    public static string Friendly(Exception ex) => ex switch
    {
        UnauthorizedAccessException => "D-Tools can’t write in that folder. Try copying the files somewhere like Documents first.",
        FileNotFoundException => "A file went missing while D-Tools was working.",
        NotSupportedException or FileFormatException => "Windows can’t read that file format. HEIC and WebP photos need the free “HEIF/WebP Image Extensions” from the Microsoft Store.",
        _ when ex.HResult == unchecked((int)0x88982F50) || ex.HResult == unchecked((int)0x88982F07) =>
            "Windows can’t read that image. HEIC and WebP photos need the free “HEIF/WebP Image Extensions” from the Microsoft Store.",
        _ => ex.Message,
    };
}

/// Sorts "page 2" before "page 10".
sealed class NaturalComparer : IComparer<string>
{
    [System.Runtime.InteropServices.DllImport("shlwapi.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int StrCmpLogicalW(string a, string b);
    public int Compare(string? x, string? y) => StrCmpLogicalW(x ?? "", y ?? "");
}
