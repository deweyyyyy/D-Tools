using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using Microsoft.Win32;
using DTools.Tools;

namespace DTools;

/// Per-user install: no admin rights, no installer framework.
///   %LOCALAPPDATA%\Programs\D-Tools\D-Tools.exe
///   HKCU: Run at login, dtools:// links, Explorer right-click menu, Apps &amp; features entry
///   Start menu + Send to shortcuts
public static class Installer
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\DeweysWorld.DTools";
    const string Classes = @"Software\Classes";

    static string Q(string s) => "\"" + s + "\"";

    static string StartMenuLink => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "D-Tools.lnk");
    static string SendToLink => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.SendTo), "FlexDrop (D-Tools).lnk");

    // MARK: install from the downloaded .exe

    public static bool InstallFromDownload()
    {
        try
        {
            bool upgrade = File.Exists(AppInfo.InstalledExe);
            if (upgrade)
            {
                Program.Forward(["--quit"], tries: 3);
                WaitForInstalledCopyToExit();
            }
            Directory.CreateDirectory(AppInfo.InstallDir);
            var tmp = AppInfo.InstalledExe + ".new";
            File.Copy(AppInfo.ExePath, tmp, true);
            Native.Unblock(tmp);
            for (int i = 0; ; i++)
            {
                try
                {
                    if (File.Exists(AppInfo.InstalledExe))
                    {
                        // A running exe can't be overwritten but can be renamed out of the way.
                        var old = AppInfo.InstalledExe + ".old";
                        try { File.Delete(old); } catch { }
                        File.Move(AppInfo.InstalledExe, old);
                    }
                    File.Move(tmp, AppInfo.InstalledExe);
                    break;
                }
                catch when (i < 20) { Thread.Sleep(250); }
            }
            RegisterAll(AppInfo.InstalledExe);
            Process.Start(new ProcessStartInfo(AppInfo.InstalledExe, upgrade ? "--updated" : "--first-run") { UseShellExecute = false });
            return true;
        }
        catch (Exception ex)
        {
            Log.Write("Install", ex);
            MessageBox.Show("D-Tools couldn’t install itself:\n\n" + ex.Message, "D-Tools", MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
    }

    static void WaitForInstalledCopyToExit()
    {
        var deadline = DateTime.Now.AddSeconds(8);
        while (DateTime.Now < deadline)
        {
            var running = Process.GetProcessesByName("D-Tools").Where(p =>
            {
                try { return p.Id != Environment.ProcessId && string.Equals(p.MainModule?.FileName, AppInfo.InstalledExe, StringComparison.OrdinalIgnoreCase); }
                catch { return false; }
            }).ToList();
            if (running.Count == 0) return;
            Thread.Sleep(200);
        }
    }

    // MARK: registration

    public static void RegisterAll(string exe)
    {
        RegisterProtocol(exe);
        RegisterUninstall(exe);
        SetStartAtLogin(Settings.Current.StartAtLogin, exe);
        SetContextMenu(Settings.Current.ContextMenu, exe);
        Shortcut(StartMenuLink, exe, "", "D-Tools: FlexDrop and file tools");
        Shortcut(SendToLink, exe, "--send", "Send to FlexDrop with D-Tools");
        Native.SHChangeNotify(Native.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero);
    }

    /// Called at every start of the installed copy so entries survive moves and updates.
    public static void Repair()
    {
        if (!AppInfo.IsInstalledCopy) return;
        try { RegisterAll(AppInfo.ExePath); } catch (Exception ex) { Log.Write("Repair", ex); }
    }

    static void RegisterProtocol(string exe)
    {
        using var k = Registry.CurrentUser.CreateSubKey($@"{Classes}\dtools");
        k.SetValue("", "URL:D-Tools");
        k.SetValue("URL Protocol", "");
        using (var i = k.CreateSubKey("DefaultIcon")) i.SetValue("", $"{Q(exe)},0");
        using var c = k.CreateSubKey(@"shell\open\command");
        c.SetValue("", $"{Q(exe)} \"%1\"");
    }

    static void RegisterUninstall(string exe)
    {
        using var k = Registry.CurrentUser.CreateSubKey(UninstallKey);
        k.SetValue("DisplayName", "D-Tools");
        k.SetValue("DisplayVersion", AppInfo.Version);
        k.SetValue("Publisher", "Dewey’s World");
        k.SetValue("DisplayIcon", $"{Q(exe)},0");
        k.SetValue("InstallLocation", Path.GetDirectoryName(exe)!);
        k.SetValue("UninstallString", $"{Q(exe)} --uninstall");
        k.SetValue("QuietUninstallString", $"{Q(exe)} --uninstall --quiet");
        k.SetValue("URLInfoAbout", AppInfo.Site);
        k.SetValue("NoModify", 1, RegistryValueKind.DWord);
        k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
        try { k.SetValue("EstimatedSize", (int)(new FileInfo(exe).Length / 1024), RegistryValueKind.DWord); } catch { }
    }

    public static void SetStartAtLogin(bool on, string? exe = null)
    {
        exe ??= AppInfo.ExePath;
        using var k = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) k.SetValue("D-Tools", $"{Q(exe)} --background"); else k.DeleteValue("D-Tools", false);
    }

    // MARK: Explorer right-click menu ("Show more options" on Windows 11)

    public static void SetContextMenu(bool on, string? exe = null)
    {
        exe ??= AppInfo.ExePath;
        foreach (var k in new[] { $@"{Classes}\*\shell\DTools", $@"{Classes}\Directory\shell\DTools" }
                     .Concat(ToolCatalog.MenuGroups.Select(g => $@"{Classes}\DTools.Menu.{g.Key}")))
            Registry.CurrentUser.DeleteSubKeyTree(k, false);
        if (!on) { Native.SHChangeNotify(Native.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero); return; }

        void Top(string key, string sub)
        {
            using var k = Registry.CurrentUser.CreateSubKey(key);
            k.SetValue("MUIVerb", "D-Tools");
            k.SetValue("Icon", $"{Q(exe)},0");
            k.SetValue("ExtendedSubCommandsKey", $"DTools.Menu.{sub}");
            k.SetValue("MultiSelectModel", "Player");
        }
        Top($@"{Classes}\*\shell\DTools", "Files");
        Top($@"{Classes}\Directory\shell\DTools", "Folders");

        foreach (var g in ToolCatalog.MenuGroups)
        {
            int n = 10;
            foreach (var e in g.Entries)
            {
                using var k = Registry.CurrentUser.CreateSubKey($@"{Classes}\DTools.Menu.{g.Key}\shell\{n:00}-{e.Id}");
                n += 5;
                k.SetValue("MUIVerb", e.Title);
                if (e.Icon != null) k.SetValue("Icon", e.Icon == "app" ? $"{Q(exe)},0" : e.Icon);
                if (e.SeparatorBefore) k.SetValue("CommandFlags", 0x20, RegistryValueKind.DWord);
                if (e.SubGroup != null)
                {
                    k.SetValue("ExtendedSubCommandsKey", $"DTools.Menu.{e.SubGroup}");
                    continue;
                }
                k.SetValue("MultiSelectModel", "Player");
                using var c = k.CreateSubKey("command");
                c.SetValue("", e.Id == "send" ? $"{Q(exe)} --send \"%1\"" : $"{Q(exe)} --tool {e.Id} \"%1\"");
            }
        }
        Native.SHChangeNotify(Native.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero);
    }

    // MARK: shortcuts

    static void Shortcut(string link, string target, string args, string description)
    {
        try
        {
            var t = Type.GetTypeFromProgID("WScript.Shell");
            if (t == null) return;
            dynamic shell = Activator.CreateInstance(t)!;
            dynamic sc = shell.CreateShortcut(link);
            sc.TargetPath = target;
            sc.Arguments = args;
            sc.Description = description;
            sc.IconLocation = target + ",0";
            sc.WorkingDirectory = Path.GetDirectoryName(target);
            sc.Save();
        }
        catch (Exception ex) { Log.Write("Shortcut", ex); }
    }

    // MARK: uninstall

    public static void Uninstall(bool interactive)
    {
        if (interactive && MessageBox.Show("Remove D-Tools from this PC?\n\nYour FlexDrop sign-in and settings are removed too. Files you made with D-Tools stay where they are.",
                "Uninstall D-Tools", MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK)
            return;
        Program.Forward(["--quit"], tries: 3);
        WaitForInstalledCopyToExit();
        try
        {
            SetContextMenu(false);
            SetStartAtLogin(false);
            Registry.CurrentUser.DeleteSubKeyTree($@"{Classes}\dtools", false);
            Registry.CurrentUser.DeleteSubKeyTree(UninstallKey, false);
            foreach (var l in new[] { StartMenuLink, SendToLink }) try { File.Delete(l); } catch { }
            try { Directory.Delete(AppInfo.DataDir, true); } catch { }
            Native.SHChangeNotify(Native.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero);

            // The exe can't delete its own folder while running; let cmd do it a moment after we exit.
            var dir = AppInfo.InstallDir;
            if (Directory.Exists(dir))
                Process.Start(new ProcessStartInfo("cmd.exe", $"/c ping 127.0.0.1 -n 3 >nul & rmdir /s /q \"{dir}\"")
                    { CreateNoWindow = true, UseShellExecute = false, WorkingDirectory = Path.GetTempPath() });
            if (interactive) MessageBox.Show("D-Tools was removed.", "D-Tools", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            if (interactive) MessageBox.Show("Uninstall didn’t finish: " + ex.Message, "D-Tools", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }
}
