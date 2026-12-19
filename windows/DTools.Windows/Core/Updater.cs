using System;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using System.Windows.Threading;
using DTools.UI;

namespace DTools;

/// In-app updates from d-tools.deweysworld.app/latest-win.json.
/// The new exe is downloaded next to the running one, checked against its SHA-256, swapped in
/// (a running exe can be renamed on Windows) and started, then this copy quits. No reinstall.
public static class Updater
{
    const string Feed = AppInfo.Site + "/latest-win.json";
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(10) };
    static DispatcherTimer? _timer;
    static bool _busy;

    public static string Status { get; private set; } = "";
    public static string? Available { get; private set; }
    public static event Action? Changed;

    static void Set(string s) { Status = s; Changed?.Invoke(); }

    public static void Start()
    {
        // Leftover from the last update.
        try { File.Delete(AppInfo.ExePath + ".old"); } catch { }
        _timer = new DispatcherTimer { Interval = TimeSpan.FromHours(6) };
        _timer.Tick += async (_, _) => await CheckNow(false);
        _timer.Start();
        var first = new DispatcherTimer { Interval = TimeSpan.FromSeconds(20) };
        first.Tick += async (_, _) => { first.Stop(); await CheckNow(false); };
        first.Start();
    }

    public static async Task CheckNow(bool userInitiated)
    {
        if (_busy) return;
        _busy = true;
        try
        {
            if (userInitiated) Set("Checking…");
            var j = JsonNode.Parse(await Http.GetStringAsync(Feed + "?v=" + DateTime.UtcNow.Ticks)) as JsonObject;
            long build = j?["build"]?.GetValue<long>() ?? 0;
            var version = j?["version"]?.GetValue<string>() ?? "";
            var url = j?["url"]?.GetValue<string>();
            var sha = j?["sha256"]?.GetValue<string>();
            if (build <= AppInfo.Build || url == null || sha == null)
            {
                Available = null;
                Set($"Up to date · {AppInfo.Version}" + (AppInfo.Build > 0 ? $" ({AppInfo.Build})" : ""));
                if (userInitiated) Toast.Show("D-Tools is up to date", ToastKind.Success);
                return;
            }
            Available = version;
            if (!AppInfo.IsInstalledCopy)
            {
                Set($"Version {version} is available. Download it from {AppInfo.Site}.");
                return;
            }
            if (!Settings.Current.AutoUpdate && !userInitiated)
            {
                Set($"Version {version} is available");
                return;
            }
            Set($"Downloading {version}…");
            var next = Path.Combine(AppInfo.InstallDir, "D-Tools.update.exe");
            using (var resp = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead))
            {
                resp.EnsureSuccessStatusCode();
                await using var src = await resp.Content.ReadAsStreamAsync();
                await using var dst = File.Create(next);
                await src.CopyToAsync(dst);
            }
            string got;
            await using (var fs = File.OpenRead(next)) got = Convert.ToHexString(await SHA256.HashDataAsync(fs));
            if (!got.Equals(sha, StringComparison.OrdinalIgnoreCase))
            {
                File.Delete(next);
                Set("The update didn’t download correctly. D-Tools will try again later.");
                return;
            }
            Set($"Installing {version}…");
            await WhenIdle();
            Apply(next);
        }
        catch (Exception ex)
        {
            Log.Write("Updater", ex.Message);
            Set(userInitiated ? "Couldn’t check for updates. Are you online?" : Status);
        }
        finally { _busy = false; }
    }

    /// Don't restart in the middle of an upload or a file tool.
    static async Task WhenIdle()
    {
        for (int i = 0; i < 120 && (Toast.Open.Count > 0 || FlexDrop.SendFlow.Busy); i++)
            await Task.Delay(5000);
    }

    static void Apply(string next)
    {
        var exe = AppInfo.ExePath;
        var old = exe + ".old";
        try { File.Delete(old); } catch { }
        File.Move(exe, old);
        try { File.Move(next, exe); }
        catch { File.Move(old, exe); throw; }
        Process.Start(new ProcessStartInfo(exe, $"--updated --wait-pid {Environment.ProcessId}") { UseShellExecute = false });
        App.Current.Quit();
    }
}
