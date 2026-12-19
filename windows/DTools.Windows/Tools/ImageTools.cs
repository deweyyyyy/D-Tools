using System;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace DTools.Tools;

/// Image work with WPF imaging (WIC). Call from an STA thread (see Sta.Run).
public static class ImageTools
{
    /// Loads an image, turned upright according to its EXIF orientation.
    public static BitmapSource Load(string path)
    {
        BitmapFrame frame;
        using (var fs = File.OpenRead(path))
        {
            var dec = BitmapDecoder.Create(fs, BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.IgnoreColorProfile,
                BitmapCacheOption.OnLoad);
            frame = dec.Frames[0];
        }
        BitmapSource src = frame;
        ushort orientation = 1;
        try
        {
            if (frame.Metadata is BitmapMetadata md && md.GetQuery("System.Photo.Orientation") is ushort o) orientation = o;
        }
        catch { }
        if (orientation > 1)
        {
            var tg = new TransformGroup();
            switch (orientation)
            {
                case 2: tg.Children.Add(new ScaleTransform(-1, 1)); break;
                case 3: tg.Children.Add(new RotateTransform(180)); break;
                case 4: tg.Children.Add(new ScaleTransform(1, -1)); break;
                case 5: tg.Children.Add(new ScaleTransform(-1, 1)); tg.Children.Add(new RotateTransform(270)); break;
                case 6: tg.Children.Add(new RotateTransform(90)); break;
                case 7: tg.Children.Add(new ScaleTransform(-1, 1)); tg.Children.Add(new RotateTransform(90)); break;
                case 8: tg.Children.Add(new RotateTransform(270)); break;
            }
            src = new TransformedBitmap(src, tg);
        }
        // Normalise to 32-bit so every encoder accepts it.
        var conv = new FormatConvertedBitmap(src, PixelFormats.Bgra32, null, 0);
        var wb = new WriteableBitmap(conv);
        wb.Freeze();
        return wb;
    }

    public static bool HasTransparency(BitmapSource b)
    {
        int stride = b.PixelWidth * 4;
        var px = new byte[stride * b.PixelHeight];
        b.CopyPixels(px, stride, 0);
        for (int i = 3; i < px.Length; i += 4) if (px[i] < 255) return true;
        return false;
    }

    /// Composites onto white and drops alpha (for JPEG).
    public static BitmapSource Flatten(BitmapSource b)
    {
        int w = b.PixelWidth, h = b.PixelHeight, stride = w * 4;
        var px = new byte[stride * h];
        b.CopyPixels(px, stride, 0);
        var outStride = (w * 3 + 3) & ~3;
        var o = new byte[outStride * h];
        for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++)
        {
            int i = y * stride + x * 4, j = y * outStride + x * 3;
            int a = px[i + 3];
            o[j] = (byte)((px[i] * a + 255 * (255 - a)) / 255);
            o[j + 1] = (byte)((px[i + 1] * a + 255 * (255 - a)) / 255);
            o[j + 2] = (byte)((px[i + 2] * a + 255 * (255 - a)) / 255);
        }
        var bmp = BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgr24, null, o, outStride);
        bmp.Freeze();
        return bmp;
    }

    /// Scales so the long edge is at most `maxEdge` (never enlarges).
    public static BitmapSource FitLongEdge(BitmapSource b, int maxEdge)
    {
        var longEdge = Math.Max(b.PixelWidth, b.PixelHeight);
        return longEdge <= maxEdge ? b : Scale(b, (double)maxEdge / longEdge);
    }

    public static BitmapSource Scale(BitmapSource b, double s)
    {
        if (Math.Abs(s - 1) < 0.001) return b;
        // Halve repeatedly first: WIC's scaler is sharper on big steps that way.
        BitmapSource cur = b;
        while (s < 0.5)
        {
            cur = Freeze(new TransformedBitmap(cur, new ScaleTransform(0.5, 0.5)));
            s *= 2;
        }
        return Freeze(new TransformedBitmap(cur, new ScaleTransform(s, s)));
    }

    static BitmapSource Freeze(BitmapSource b)
    {
        var wb = new WriteableBitmap(b);
        wb.Freeze();
        return wb;
    }

    public static void SaveJpeg(BitmapSource b, string path, int quality)
    {
        var enc = new JpegBitmapEncoder { QualityLevel = Math.Clamp(quality, 1, 100) };
        enc.Frames.Add(BitmapFrame.Create(b.Format == PixelFormats.Bgra32 ? Flatten(b) : b));
        Write(enc, path);
    }

    public static void SavePng(BitmapSource b, string path)
    {
        var enc = new PngBitmapEncoder { Interlace = PngInterlaceOption.Off };
        enc.Frames.Add(BitmapFrame.Create(b));
        Write(enc, path);
    }

    /// Saves in the same family as the source extension where WIC can write it.
    public static string SaveLike(BitmapSource b, string source, string suffix)
    {
        var ext = Path.GetExtension(source).ToLowerInvariant();
        switch (ext)
        {
            case ".png":
            {
                var o = DTools.FileUtil.Beside(source, suffix, ".png"); SavePng(b, o); return o;
            }
            case ".bmp":
            {
                var o = DTools.FileUtil.Beside(source, suffix, ".bmp");
                var enc = new BmpBitmapEncoder(); enc.Frames.Add(BitmapFrame.Create(b)); Write(enc, o); return o;
            }
            case ".tif" or ".tiff":
            {
                var o = DTools.FileUtil.Beside(source, suffix, ext);
                var enc = new TiffBitmapEncoder { Compression = TiffCompressOption.Zip }; enc.Frames.Add(BitmapFrame.Create(b)); Write(enc, o); return o;
            }
            case ".gif":
            {
                var o = DTools.FileUtil.Beside(source, suffix, ".gif");
                var enc = new GifBitmapEncoder(); enc.Frames.Add(BitmapFrame.Create(b)); Write(enc, o); return o;
            }
            default:
            {
                if (ext != ".jpg" && ext != ".jpeg" && HasTransparency(b))
                {
                    var p = DTools.FileUtil.Beside(source, suffix, ".png"); SavePng(b, p); return p;
                }
                var o = DTools.FileUtil.Beside(source, suffix, ext is ".jpg" or ".jpeg" ? ext : ".jpg");
                SaveJpeg(b, o, 88);
                return o;
            }
        }
    }

    static void Write(BitmapEncoder enc, string path)
    {
        var tmp = path + ".tmp";
        using (var fs = File.Create(tmp)) enc.Save(fs);
        File.Move(tmp, path, true);
    }
}
