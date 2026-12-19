using System;
using System.Drawing;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using DTools.FlexDrop;
using WinForms = System.Windows.Forms;

namespace DTools.UI;

/// The notification-area icon. Left click: the D-Tools panel. Right click: quick menu.
public sealed class Tray : IDisposable
{
    readonly WinForms.NotifyIcon _icon;
    Action? _balloonAction;

    public static ImageSource AppImage { get; } = LoadImage();

    static ImageSource LoadImage()
    {
        var img = new BitmapImage(new Uri("pack://application:,,,/AppIcon.png"));
        img.Freeze();
        return img;
    }

    static Icon LoadIcon()
    {
        using var s = typeof(Tray).Assembly.GetManifestResourceStream("AppIcon.ico");
        if (s == null) return SystemIcons.Application;
        var size = WinForms.SystemInformation.SmallIconSize;
        return new Icon(s, size);
    }

    public Tray()
    {
        _icon = new WinForms.NotifyIcon { Icon = LoadIcon(), Text = "D-Tools", Visible = true };
        _icon.MouseUp += (_, e) =>
        {
            if (e.Button == WinForms.MouseButtons.Left) Flyout.Toggle();
        };
        _icon.BalloonTipClicked += (_, _) => { var a = _balloonAction; _balloonAction = null; a?.Invoke(); };

        var menu = new WinForms.ContextMenuStrip { ShowImageMargin = false, Font = new Font("Segoe UI", 9.5f) };
        menu.Items.Add("Open D-Tools", null, (_, _) => Flyout.Toggle(forceShow: true));
        menu.Items.Add(new WinForms.ToolStripSeparator());
        menu.Items.Add("Send files to FlexDrop…", null, (_, _) => SendFlow.PickAndSend());
        menu.Items.Add("Send clipboard to FlexDrop", null, (_, _) => SendFlow.SendClipboard());
        menu.Items.Add("Receive by PIN…", null, (_, _) => Flyout.Toggle(forceShow: true, tab: "flexdrop", focusReceive: true));
        menu.Items.Add(new WinForms.ToolStripSeparator());
        menu.Items.Add("Settings", null, (_, _) => Flyout.Toggle(forceShow: true, tab: "settings"));
        menu.Items.Add("Check for updates", null, (_, _) => _ = Updater.CheckNow(userInitiated: true));
        menu.Items.Add(new WinForms.ToolStripSeparator());
        menu.Items.Add("Quit D-Tools", null, (_, _) => App.Current.Quit());
        _icon.ContextMenuStrip = menu;
    }

    /// A Windows notification (lands in Notification Center).
    public void Balloon(string title, string text, Action? onClick = null)
    {
        _balloonAction = onClick;
        _icon.ShowBalloonTip(6000, title, text, WinForms.ToolTipIcon.None);
    }

    public void Dispose()
    {
        _icon.Visible = false;
        _icon.Dispose();
    }
}
