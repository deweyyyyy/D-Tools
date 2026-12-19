using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Threading;
using DTools.FlexDrop;
using DTools.Tools;
using DTools.UI;

namespace DTools;

public partial class App : Application
{
    public string[] StartupArgs { get; set; } = [];
    public static new App Current => (App)Application.Current;

    readonly CancellationTokenSource _quit = new();
    readonly Dictionary<string, List<string>> _pending = new();
    DispatcherTimer? _batchTimer;

    public Tray Tray { get; private set; } = null!;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        DispatcherUnhandledException += (_, ex) =>
        {
            Log.Write("UI", ex.Exception);
            Toast.Show("Something went wrong: " + ex.Exception.Message, ToastKind.Error);
            ex.Handled = true;
        };
        AppDomain.CurrentDomain.UnhandledException += (_, ex) => Log.Write("Fatal", ex.ExceptionObject as Exception);

        Account.Init();
        Tray = new Tray();
        Installer.Repair();                // keep registry entries pointing at this exe
        Hotkeys.Start();
        DownloadWatcher.Start();
        Updater.Start();

        Program.Listen((cwd, args) => Dispatcher.BeginInvoke(() => Handle(cwd, args)), _quit.Token);
        Handle(Environment.CurrentDirectory, StartupArgs);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _quit.Cancel();
        Hotkeys.Stop();
        Tray?.Dispose();
        base.OnExit(e);
    }

    public void Quit() => Shutdown();

    /// Arguments from our own launch or forwarded from a later one.
    void Handle(string cwd, string[] args)
    {
        // Opened by hand (Start menu, double-click): show the panel. At sign-in we start quietly.
        if (args.Length == 0) { Flyout.Toggle(forceShow: true); return; }
        string Abs(string p) => Path.IsPathRooted(p) ? p : Path.GetFullPath(Path.Combine(cwd, p));
        var first = args[0];

        if (first.StartsWith("dtools:", StringComparison.OrdinalIgnoreCase)) { Account.Handle(first); return; }

        switch (first)
        {
            case "--show": Flyout.Toggle(forceShow: true); return;
            case "--background": return;
            case "--quit": Quit(); return;
            case "--first-run":
                Flyout.Toggle(forceShow: true);
                Tray.Balloon("D-Tools is ready", "It lives in the system tray. Right-click files → Show more options → D-Tools for file tools.");
                return;
            case "--updated":
                Toast.Show($"D-Tools updated to {AppInfo.Version}", ToastKind.Success);
                return;
            case "--receive": Flyout.Toggle(forceShow: true, tab: "flexdrop", focusReceive: true); return;
            case "--send":
                Queue("send", args.Skip(1).Select(Abs));
                return;
            case "--tool" when args.Length >= 3:
                Queue(args[1], args.Skip(2).Select(Abs));
                return;
        }
        // Files dropped onto D-Tools.exe or its shortcut: send them.
        var paths = args.Where(a => !a.StartsWith("--")).Select(Abs).Where(p => File.Exists(p) || Directory.Exists(p)).ToList();
        if (paths.Count > 0) Queue("send", paths);
    }

    /// Explorer starts one process per selected file; gather them for a moment, then run once.
    void Queue(string tool, IEnumerable<string> files)
    {
        if (!_pending.TryGetValue(tool, out var list)) _pending[tool] = list = new List<string>();
        foreach (var f in files) if (!list.Contains(f, StringComparer.OrdinalIgnoreCase)) list.Add(f);
        _batchTimer ??= new DispatcherTimer(TimeSpan.FromMilliseconds(900), DispatcherPriority.Normal, (_, _) => Flush(), Dispatcher);
        _batchTimer.Stop();
        _batchTimer.Start();
    }

    void Flush()
    {
        _batchTimer?.Stop();
        var jobs = _pending.ToList();
        _pending.Clear();
        foreach (var (tool, files) in jobs)
        {
            var existing = files.Where(f => File.Exists(f) || Directory.Exists(f)).ToList();
            if (existing.Count == 0) continue;
            if (tool == "send") SendFlow.Send(existing);
            else if (tool == "send-options") SendFlow.SendWithOptions(existing);
            else FileTools.Run(tool, existing);
        }
    }
}
