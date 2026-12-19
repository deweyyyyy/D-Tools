using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;

namespace DTools;

public static class FileUtil
{
    /// "name.ext" → "name 2.ext" … if it already exists.
    public static string Unique(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return path;
        var dir = Path.GetDirectoryName(path)!;
        var stem = Path.GetFileNameWithoutExtension(path);
        var ext = Path.GetExtension(path);
        for (int i = 2; ; i++)
        {
            var p = Path.Combine(dir, $"{stem} {i}{ext}");
            if (!File.Exists(p) && !Directory.Exists(p)) return p;
        }
    }

    /// Output next to the source: "photo.jpg" + " (small)" + ".jpg" → "photo (small).jpg".
    public static string Beside(string source, string suffix, string? newExt = null)
    {
        var dir = Path.GetDirectoryName(source) ?? AppInfo.Downloads;
        var name = Path.GetFileNameWithoutExtension(source) + suffix + (newExt ?? Path.GetExtension(source));
        return Unique(Path.Combine(dir, name));
    }

    public static string Size(long bytes)
    {
        string[] u = ["bytes", "KB", "MB", "GB"];
        double b = bytes; int i = 0;
        while (b >= 1000 && i < u.Length - 1) { b /= 1000; i++; }
        return i == 0 ? $"{bytes} bytes" : $"{b:0.#} {u[i]}";
    }

    public static string TempDir()
    {
        var d = Path.Combine(Path.GetTempPath(), "D-Tools", Guid.NewGuid().ToString("N")[..10]);
        Directory.CreateDirectory(d);
        return d;
    }

    /// Zips files and folders into one archive (folders keep their name as the top level).
    public static void Zip(IEnumerable<string> paths, string dest)
    {
        using var zip = ZipFile.Open(dest, ZipArchiveMode.Create);
        foreach (var p in paths)
        {
            if (Directory.Exists(p))
            {
                var root = Path.GetFileName(p.TrimEnd('\\', '/'));
                foreach (var f in Directory.EnumerateFiles(p, "*", SearchOption.AllDirectories))
                {
                    var rel = Path.GetRelativePath(p, f).Replace('\\', '/');
                    zip.CreateEntryFromFile(f, $"{root}/{rel}", CompressionLevel.Optimal);
                }
            }
            else if (File.Exists(p))
            {
                zip.CreateEntryFromFile(p, Path.GetFileName(p), CompressionLevel.Optimal);
            }
        }
    }

    public static readonly string[] ImageExts = [".jpg", ".jpeg", ".png", ".bmp", ".gif", ".tif", ".tiff", ".heic", ".heif", ".webp", ".jfif", ".ico"];
    public static readonly string[] VideoExts = [".mp4", ".mov", ".m4v", ".avi", ".wmv", ".mkv", ".webm", ".3gp"];

    public static bool IsImage(string p) => ImageExts.Contains(Path.GetExtension(p).ToLowerInvariant());
    public static bool IsPdf(string p) => Path.GetExtension(p).Equals(".pdf", StringComparison.OrdinalIgnoreCase);
    public static bool IsVideo(string p) => VideoExts.Contains(Path.GetExtension(p).ToLowerInvariant());
}
