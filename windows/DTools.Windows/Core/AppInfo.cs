using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DTools;

/// Where D-Tools lives on disk and what version it is.
public static class AppInfo
{
    public const string Name = "D-Tools";
    public const string Site = "https://d-tools.deweysworld.app";

    public static string Version =>
        Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "1.3";

    /// Build stamp (yyyyMMddHHmm) baked in at publish time; 0 for local builds.
    public static long Build
    {
        get
        {
            var v = Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>()
                .FirstOrDefault(a => a.Key == "BuildStamp")?.Value;
            return long.TryParse(v, out var b) ? b : 0;
        }
    }

    public static string ExePath => Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "D-Tools.exe");

    public static string InstallDir =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "D-Tools");

    public static string InstalledExe => Path.Combine(InstallDir, "D-Tools.exe");

    public static string DataDir
    {
        get
        {
            var d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "D-Tools");
            Directory.CreateDirectory(d);
            return d;
        }
    }

    public static bool IsInstalledCopy =>
        string.Equals(Path.GetFullPath(ExePath), Path.GetFullPath(InstalledExe), StringComparison.OrdinalIgnoreCase);

    public static string Downloads
    {
        get
        {
            // FOLDERID_Downloads
            try
            {
                if (Native.SHGetKnownFolderPath(new Guid("374DE290-123F-4565-9164-39C4925E467B"), 0, IntPtr.Zero, out var p) == 0)
                    return p;
            }
            catch { }
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }
    }
}

public sealed class SentItem
{
    public string Pin { get; set; } = "";
    public string Link { get; set; } = "";
    public string FileName { get; set; } = "";
    public DateTime Date { get; set; }
    public string Ttl { get; set; } = "7d";
    public bool Burn { get; set; }
    public bool HasPassword { get; set; }
    public DateTime? DownloadedAt { get; set; }
    public bool Gone { get; set; }

    [JsonIgnore]
    public DateTime ExpiresAt => Date.AddSeconds(Ttl switch { "1h" => 3600, "1d" => 86400, _ => 604800 });
}

/// Small JSON settings file in %LOCALAPPDATA%\D-Tools.
public sealed class Settings
{
    public string Ttl { get; set; } = "7d";
    public bool Burn { get; set; }
    public bool OnePin { get; set; } = true;
    public bool StartAtLogin { get; set; } = true;
    public bool ContextMenu { get; set; } = true;
    public bool DownloadAlerts { get; set; } = true;
    public bool AutoUpdate { get; set; } = true;
    public bool Hotkey { get; set; } = true;
    public string DeviceId { get; set; } = "";
    public string? AccountEmail { get; set; }
    public string? AccountName { get; set; }
    public string? AccountUid { get; set; }
    public List<SentItem> History { get; set; } = new();

    static readonly JsonSerializerOptions Opts = new() { WriteIndented = true };
    static string FilePath => Path.Combine(AppInfo.DataDir, "settings.json");

    public static Settings Current { get; private set; } = Load();

    static Settings Load()
    {
        Settings s;
        try { s = JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings(); }
        catch { s = new Settings(); }
        if (string.IsNullOrEmpty(s.DeviceId)) s.DeviceId = Random.Shared.Next(100000, 999999).ToString();
        s.History = s.History.Where(h => h.ExpiresAt > DateTime.Now.AddDays(-1)).Take(40).ToList();
        return s;
    }

    public void Save()
    {
        try
        {
            var tmp = FilePath + ".tmp";
            lock (this) File.WriteAllText(tmp, JsonSerializer.Serialize(this, Opts));
            File.Move(tmp, FilePath, true);
        }
        catch { }
    }

    public event Action? Changed;
    public void Touch() { Save(); Changed?.Invoke(); }
}
