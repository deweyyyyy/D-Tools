using System;
using System.IO;

namespace DTools;

/// Tiny log at %LOCALAPPDATA%\D-Tools\d-tools.log (kept under ~512 KB) to help with bug reports.
public static class Log
{
    static readonly object Gate = new();
    static string FilePath => Path.Combine(AppInfo.DataDir, "d-tools.log");

    public static void Write(string area, Exception? ex) => Write(area, ex?.ToString() ?? "(null)");

    public static void Write(string area, string message)
    {
        try
        {
            lock (Gate)
            {
                var f = new FileInfo(FilePath);
                if (f.Exists && f.Length > 512 * 1024) File.Move(FilePath, FilePath + ".old", true);
                File.AppendAllText(FilePath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} [{area}] {message}{Environment.NewLine}");
            }
        }
        catch { }
    }
}
