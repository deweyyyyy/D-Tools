using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows.Interop;
using DTools.FlexDrop;
using DTools.UI;

namespace DTools;

/// Ctrl+Alt+D: send what's selected in File Explorer to FlexDrop (or the clipboard when Explorer isn't in front).
public static class Hotkeys
{
    const int SendId = 0xD701;
    static HwndSource? _source;

    public static void Start()
    {
        if (_source != null || !Settings.Current.Hotkey) return;
        _source = new HwndSource(new HwndSourceParameters("D-Tools hotkeys") { Width = 0, Height = 0, WindowStyle = 0, ParentWindow = new IntPtr(-3) });
        _source.AddHook(WndProc);
        if (!Native.RegisterHotKey(_source.Handle, SendId, Native.MOD_CONTROL | Native.MOD_ALT | Native.MOD_NOREPEAT, 0x44 /* D */))
            Log.Write("Hotkeys", "Ctrl+Alt+D is already used by another app.");
    }

    public static void Stop()
    {
        if (_source == null) return;
        Native.UnregisterHotKey(_source.Handle, SendId);
        _source.RemoveHook(WndProc);
        _source.Dispose();
        _source = null;
    }

    public static void Apply()
    {
        Stop();
        Start();
    }

    static IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == Native.WM_HOTKEY && wParam.ToInt32() == SendId)
        {
            handled = true;
            var files = ExplorerSelection();
            if (files.Count > 0) SendFlow.Send(files);
            else SendFlow.SendClipboard();
        }
        return IntPtr.Zero;
    }

    /// Paths selected in the frontmost File Explorer window (or on the desktop), if any.
    public static List<string> ExplorerSelection()
    {
        var result = new List<string>();
        try
        {
            var fg = Native.GetForegroundWindow();
            var t = Type.GetTypeFromProgID("Shell.Application");
            if (t == null) return result;
            dynamic shell = Activator.CreateInstance(t)!;
            foreach (dynamic w in shell.Windows())
            {
                try
                {
                    if (new IntPtr((long)w.HWND) != fg) continue;
                    foreach (dynamic item in w.Document.SelectedItems())
                    {
                        string path = item.Path;
                        if (!string.IsNullOrEmpty(path)) result.Add(path);
                    }
                    break;
                }
                catch { }
            }
        }
        catch (Exception ex) { Log.Write("Hotkeys", ex.Message); }
        return result.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }
}
