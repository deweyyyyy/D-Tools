using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Windows.Data.Pdf;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.MediaProperties;
using Windows.Media.Ocr;
using Windows.Media.Transcoding;
using Windows.Storage;
using Windows.Storage.Streams;

namespace DTools.Tools;

/// Built-in Windows engines: OCR, PDF rendering and video transcoding. No downloads needed.
public static class WinRtTools
{
    // MARK: OCR

    static OcrEngine Engine()
    {
        var e = OcrEngine.TryCreateFromUserProfileLanguages();
        if (e != null) return e;
        e = OcrEngine.TryCreateFromLanguage(new Language("en-US"));
        return e ?? throw new InvalidOperationException("Windows text recognition isn’t installed. Add an OCR language in Settings → Time & language → Language.");
    }

    public static string OcrLanguages =>
        string.Join(", ", OcrEngine.AvailableRecognizerLanguages.Select(l => l.DisplayName));

    public static async Task<string> OcrImage(string path)
    {
        var file = await StorageFile.GetFileFromPathAsync(path);
        using var s = await file.OpenAsync(FileAccessMode.Read);
        var dec = await BitmapDecoder.CreateAsync(s);
        return await Ocr(dec);
    }

    static async Task<string> Ocr(BitmapDecoder dec)
    {
        var max = OcrEngine.MaxImageDimension;
        var w = dec.OrientedPixelWidth; var h = dec.OrientedPixelHeight;
        var t = new BitmapTransform();
        if (w > max || h > max)
        {
            var scale = (double)max / Math.Max(w, h);
            // Scaled sizes refer to the stored (unrotated) image.
            t.ScaledWidth = (uint)Math.Max(1, dec.PixelWidth * scale);
            t.ScaledHeight = (uint)Math.Max(1, dec.PixelHeight * scale);
        }
        using var bmp = await dec.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, t,
            ExifOrientationMode.RespectExifOrientation, ColorManagementMode.DoNotColorManage);
        var result = await Engine().RecognizeAsync(bmp);
        return string.Join(Environment.NewLine, result.Lines.Select(l => l.Text));
    }

    public static async Task<string> OcrPdf(string path, IProgress<string>? progress = null)
    {
        var file = await StorageFile.GetFileFromPathAsync(path);
        var pdf = await PdfDocument.LoadFromFileAsync(file);
        var sb = new StringBuilder();
        for (uint i = 0; i < pdf.PageCount; i++)
        {
            progress?.Report($"Reading page {i + 1} of {pdf.PageCount}…");
            using var page = pdf.GetPage(i);
            using var stream = new InMemoryRandomAccessStream();
            var width = (uint)Math.Min(OcrEngine.MaxImageDimension, Math.Max(1200, page.Size.Width * 2.5));
            await page.RenderToStreamAsync(stream, new PdfPageRenderOptions { DestinationWidth = width });
            stream.Seek(0);
            var dec = await BitmapDecoder.CreateAsync(stream);
            var text = await Ocr(dec);
            if (sb.Length > 0) sb.AppendLine().AppendLine();
            sb.Append(text);
        }
        return sb.ToString();
    }

    // MARK: PDF → images

    public sealed record RenderedPage(int Number, byte[] Png, double WidthPt, double HeightPt);

    /// Renders every page to PNG bytes. `scale` is relative to 96 dpi (2 ≈ 192 dpi).
    public static async Task<List<RenderedPage>> RenderPdf(string path, double scale, IProgress<string>? progress = null,
        CancellationToken ct = default)
    {
        var file = await StorageFile.GetFileFromPathAsync(path);
        var pdf = await PdfDocument.LoadFromFileAsync(file);
        var pages = new List<RenderedPage>();
        for (uint i = 0; i < pdf.PageCount; i++)
        {
            ct.ThrowIfCancellationRequested();
            progress?.Report($"Page {i + 1} of {pdf.PageCount}…");
            using var page = pdf.GetPage(i);
            using var stream = new InMemoryRandomAccessStream();
            var opts = new PdfPageRenderOptions
            {
                DestinationWidth = (uint)Math.Max(1, Math.Round(page.Size.Width * scale)),
                BitmapEncoderId = BitmapEncoder.PngEncoderId,
            };
            await page.RenderToStreamAsync(stream, opts);
            stream.Seek(0);
            using var ms = new MemoryStream();
            await stream.AsStreamForRead().CopyToAsync(ms, ct);
            // page.Size is in DIPs (1/96 in); PDF points are 1/72 in.
            pages.Add(new RenderedPage((int)i + 1, ms.ToArray(), page.Size.Width * 0.75, page.Size.Height * 0.75));
        }
        return pages;
    }

    // MARK: Video

    public enum VideoPreset { Mp4_1080, Mp4_720, AudioM4a }

    public static async Task<string> Transcode(string path, VideoPreset preset, IProgress<double>? progress, CancellationToken ct)
    {
        var src = await StorageFile.GetFileFromPathAsync(path);
        var folder = await StorageFolder.GetFolderFromPathAsync(Path.GetDirectoryName(path)!);
        var stem = Path.GetFileNameWithoutExtension(path);

        MediaEncodingProfile profile;
        string outName;
        if (preset == VideoPreset.AudioM4a)
        {
            profile = MediaEncodingProfile.CreateM4a(AudioEncodingQuality.High);
            outName = stem + " (audio).m4a";
        }
        else
        {
            int maxEdge = preset == VideoPreset.Mp4_1080 ? 1920 : 1280;
            profile = MediaEncodingProfile.CreateMp4(preset == VideoPreset.Mp4_1080 ? VideoEncodingQuality.HD1080p : VideoEncodingQuality.HD720p);
            try
            {
                // Keep the source's shape: CreateMp4 would otherwise force 16:9.
                var srcProfile = await MediaEncodingProfile.CreateFromFileAsync(src);
                uint w = srcProfile.Video?.Width ?? 0, h = srcProfile.Video?.Height ?? 0;
                if (w > 0 && h > 0)
                {
                    double s = Math.Min(1.0, (double)maxEdge / Math.Max(w, h));
                    uint tw = (uint)(Math.Round(w * s / 2) * 2), th = (uint)(Math.Round(h * s / 2) * 2);
                    profile.Video.Width = Math.Max(2, tw);
                    profile.Video.Height = Math.Max(2, th);
                    // ~0.09 bits per pixel per frame at 30 fps: small files that still look good.
                    double fps = srcProfile.Video.FrameRate.Denominator > 0
                        ? (double)srcProfile.Video.FrameRate.Numerator / srcProfile.Video.FrameRate.Denominator : 30;
                    fps = fps is > 0 and < 121 ? fps : 30;
                    profile.Video.FrameRate.Numerator = srcProfile.Video.FrameRate.Numerator > 0 ? srcProfile.Video.FrameRate.Numerator : 30;
                    profile.Video.FrameRate.Denominator = srcProfile.Video.FrameRate.Denominator > 0 ? srcProfile.Video.FrameRate.Denominator : 1;
                    profile.Video.Bitrate = (uint)Math.Clamp(profile.Video.Width * profile.Video.Height * fps * 0.09, 600_000, 9_000_000);
                }
            }
            catch { /* fall back to the preset size */ }
            if (profile.Audio != null) profile.Audio.Bitrate = 128_000;
            outName = stem + (preset == VideoPreset.Mp4_1080 ? " (compressed).mp4" : " (720p).mp4");
        }

        var dst = await folder.CreateFileAsync(outName, CreationCollisionOption.GenerateUniqueName);
        try
        {
            var tc = new MediaTranscoder { HardwareAccelerationEnabled = true, VideoProcessingAlgorithm = MediaVideoProcessingAlgorithm.Default };
            var prep = await tc.PrepareFileTranscodeAsync(src, dst, profile);
            if (!prep.CanTranscode)
                throw new InvalidOperationException(prep.FailureReason switch
                {
                    TranscodeFailureReason.CodecNotFound => "Windows doesn’t have a codec for this video. Installing “HEVC Video Extensions” or “AV1 Video Extension” from the Microsoft Store may help.",
                    TranscodeFailureReason.InvalidProfile => "This video’s format isn’t supported.",
                    _ => "Windows can’t convert this video.",
                });
            var op = prep.TranscodeAsync();
            op.Progress = (_, p) => progress?.Report(p / 100.0);
            using (ct.Register(() => op.Cancel()))
                await op;
            return dst.Path;
        }
        catch
        {
            try { await dst.DeleteAsync(); } catch { }
            throw;
        }
    }
}
