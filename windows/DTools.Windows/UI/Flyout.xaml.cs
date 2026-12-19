using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using DTools.FlexDrop;
using DTools.Tools;
using Microsoft.Win32;

namespace DTools.UI;

/// The panel that opens from the tray icon.
public partial class Flyout : Window
{
    static Flyout? _instance;
    static DateTime _lastHidden = DateTime.MinValue;
    List<string> _toolFiles = new();
    bool _loading, _dialogOpen;

    public Flyout()
    {
        InitializeComponent();
        AppIcon.Source = Tray.AppImage;
        Icon = Tray.AppImage;
        // Solid surface like the Windows 11 quick settings panel (works on Windows 10 too).
        Background = Theme.IsDark ? Theme.B("#FF202020") : Theme.B("#FFF3F3F3");
        SourceInitialized += (_, _) => Native.StyleWindow(new WindowInteropHelper(this).Handle, Theme.IsDark);
        Deactivated += (_, _) => HidePanel();
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) HidePanel(); };

        SendFlow.HistoryUpdated += () => Dispatcher.BeginInvoke(RefreshRecent);
        Account.Changed += () => Dispatcher.BeginInvoke(RefreshAccount);
        Updater.Changed += () => Dispatcher.BeginInvoke(() => UpdStatus.Text = Updater.Status);

        BuildToolList();
        LoadSettings();
        RefreshRecent();
        RefreshAccount();
    }

    // MARK: show / hide

    public static void Toggle(bool forceShow = false, string? tab = null, bool focusReceive = false)
    {
        _instance ??= new Flyout();
        var f = _instance;
        // A click on the tray icon while open first deactivates (hides) us; don't reopen on that same click.
        if (!forceShow && (f.IsVisible || (DateTime.Now - _lastHidden).TotalMilliseconds < 300))
        {
            if (f.IsVisible) f.HidePanel();
            return;
        }
        if (tab != null)
            foreach (TabItem t in f.Tabs.Items) if ((string)t.Tag == tab) f.Tabs.SelectedItem = t;
        f.RefreshRecent();
        f.RefreshAccount();
        f.UpdStatus.Text = Updater.Status.Length > 0 ? Updater.Status : $"Version {AppInfo.Version}";
        f.Place();
        f.Show();
        f.Activate();
        Native.SetForegroundWindow(new WindowInteropHelper(f).Handle);
        if (focusReceive) { f.PinBox.Focus(); Keyboard.Focus(f.PinBox); }
    }

    void Place()
    {
        var wa = SystemParameters.WorkArea;
        Left = wa.Right - Width - 12;
        Top = wa.Bottom - Height - 12;
    }

    void HidePanel()
    {
        if (!IsVisible || _dialogOpen) return;
        Hide();
        _lastHidden = DateTime.Now;
    }

    void Close_Click(object sender, RoutedEventArgs e) => HidePanel();

    // MARK: drag and drop

    static List<string> Dropped(DragEventArgs e) =>
        e.Data.GetDataPresent(DataFormats.FileDrop) && e.Data.GetData(DataFormats.FileDrop) is string[] a ? a.ToList() : new();

    void Drop_DragEnter(object sender, DragEventArgs e)
    {
        e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
        if (sender is Border b) b.Background = TryFindResource("SubtleFillColorTertiaryBrush") as Brush ?? Theme.Subtle;
        e.Handled = true;
    }

    void Drop_DragLeave(object sender, DragEventArgs e)
    {
        if (sender is Border b) b.ClearValue(Border.BackgroundProperty);
    }

    void SendDrop_Drop(object sender, DragEventArgs e)
    {
        Drop_DragLeave(sender, e);
        var files = Dropped(e);
        if (files.Count == 0) return;
        HidePanel();
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) SendFlow.SendWithOptions(files);
        else SendFlow.Send(files);
    }

    void Choose_Click(object sender, RoutedEventArgs e) { HidePanel(); SendFlow.PickAndSend(); }
    void ChooseWithOptions_Click(object sender, RoutedEventArgs e) { HidePanel(); SendFlow.PickAndSend(withOptions: true); }
    void Clipboard_Click(object sender, RoutedEventArgs e) { HidePanel(); SendFlow.SendClipboard(); }

    // MARK: receive

    void PinBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) Receive_Click(sender, e);
    }

    void Receive_Click(object sender, RoutedEventArgs e)
    {
        var pin = PinBox.Text.Trim();
        if (pin.Length == 0) { PinBox.Focus(); return; }
        PinBox.Text = "";
        HidePanel();
        _ = SendFlow.Receive(pin);
    }

    // MARK: recent

    void RefreshRecent()
    {
        LimitText.Text = Account.SignedIn ? "Up to 500 MB per file · signed in" : "Up to 200 MB per file · sign in for 500 MB";
        RecentList.Children.Clear();
        var items = Settings.Current.History.Take(12).ToList();
        if (items.Count == 0)
        {
            RecentList.Children.Add(new TextBlock
            {
                Text = "Files you send show up here with their PIN.", Style = (Style)FindResource("Caption"), Margin = new Thickness(2, 2, 0, 0),
            });
            return;
        }
        foreach (var h in items)
        {
            var status = h.Gone || h.ExpiresAt <= DateTime.Now ? "Expired"
                : h.DownloadedAt is DateTime d ? $"Downloaded {d:t}" : h.HasPassword ? "Password-protected" : "Waiting";
            var name = new TextBlock { Text = h.FileName, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = FontWeights.SemiBold };
            var sub = new TextBlock { Text = $"PIN {h.Pin} · {status}", Style = (Style)FindResource("Caption") };
            if (h.DownloadedAt != null && !h.Gone) sub.Foreground = Theme.Good;
            var col = new StackPanel();
            col.Children.Add(name); col.Children.Add(sub);
            var row = new DockPanel();
            var icon = Theme.Glyph(h.DownloadedAt != null ? "" : "", 15, Theme.Muted);
            icon.Margin = new Thickness(0, 0, 12, 0);
            DockPanel.SetDock(icon, Dock.Left);
            row.Children.Add(icon); row.Children.Add(col);
            var b = new Button { Content = row, Style = (Style)FindResource("RowButton"), ToolTip = h.Link };
            b.Click += (_, _) => { HidePanel(); SendFlow.ShowResult(h); };
            var menu = new ContextMenu();
            var copy = new MenuItem { Header = "Copy link" }; copy.Click += (_, _) => { Clipboard.SetText(h.Link); Toast.Show("Link copied", ToastKind.Success); };
            var copyPin = new MenuItem { Header = "Copy PIN" }; copyPin.Click += (_, _) => { Clipboard.SetText(h.Pin); Toast.Show($"PIN {h.Pin} copied", ToastKind.Success); };
            var forget = new MenuItem { Header = "Remove from list" }; forget.Click += (_, _) => SendFlow.Forget(h);
            menu.Items.Add(copy); menu.Items.Add(copyPin); menu.Items.Add(new Separator()); menu.Items.Add(forget);
            b.ContextMenu = menu;
            RecentList.Children.Add(b);
        }
    }

    // MARK: tools

    void BuildToolList()
    {
        ToolList.Children.Clear();
        var groups = new (string title, Kind kind)[] { ("Images", Kind.Image), ("PDF", Kind.Pdf), ("Video", Kind.Video), ("Everything", Kind.Any) };
        foreach (var (title, kind) in groups)
        {
            var tools = ToolCatalog.All.Where(t => (t.AppliesTo == kind || (kind == Kind.Image && t.AppliesTo == Kind.ImageOrPdf))
                                                   && !t.Id.StartsWith("send")).ToList();
            if (tools.Count == 0) continue;
            ToolList.Children.Add(new TextBlock { Text = title, Style = (Style)FindResource("SectionTitle"), Margin = new Thickness(2, 10, 0, 4) });
            var grid = new UniformGrid2(2);
            foreach (var t in tools)
            {
                var content = new StackPanel { Orientation = Orientation.Horizontal };
                if (t.Glyph != null) { var g = Theme.Glyph(t.Glyph, 14, Theme.Accent); g.Margin = new Thickness(0, 0, 8, 0); content.Children.Add(g); }
                content.Children.Add(new TextBlock { Text = t.Title, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
                var b = new Button
                {
                    Content = content, Tag = t, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
                    Margin = new Thickness(3), Padding = new Thickness(10, 8, 10, 8), ToolTip = t.Title,
                };
                b.Click += (_, _) => RunTool(t);
                grid.Children.Add(b);
            }
            ToolList.Children.Add(grid);
        }
        UpdateToolButtons();
    }

    void UpdateToolButtons()
    {
        foreach (var grid in ToolList.Children.OfType<UniformGrid2>())
        foreach (var b in grid.Children.OfType<Button>())
        {
            var t = (ToolEntry)b.Tag;
            b.IsEnabled = _toolFiles.Count == 0 || _toolFiles.Any(f => FileTools.Applies(t, f));
        }
        if (_toolFiles.Count == 0)
        {
            ToolSelTitle.Text = "Drop files here";
            ToolSelSub.Text = "Then pick a tool below.";
        }
        else
        {
            ToolSelTitle.Text = _toolFiles.Count == 1 ? Path.GetFileName(_toolFiles[0]) : $"{_toolFiles.Count} items";
            ToolSelSub.Text = _toolFiles.Count == 1 ? Path.GetDirectoryName(_toolFiles[0]) : string.Join(", ", _toolFiles.Take(3).Select(Path.GetFileName)) + (_toolFiles.Count > 3 ? "…" : "");
        }
    }

    void ToolDrop_Drop(object sender, DragEventArgs e)
    {
        Drop_DragLeave(sender, e);
        var files = Dropped(e);
        if (files.Count == 0) return;
        _toolFiles = files;
        UpdateToolButtons();
    }

    void ToolChoose_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFileDialog { Multiselect = true, Title = "Choose files for D-Tools" };
        _dialogOpen = true;
        try { if (dlg.ShowDialog(this) == true) { _toolFiles = dlg.FileNames.ToList(); UpdateToolButtons(); } }
        finally { _dialogOpen = false; }
        Activate();
    }

    void RunTool(ToolEntry t)
    {
        if (_toolFiles.Count == 0)
        {
            var dlg = new OpenFileDialog { Multiselect = true, Title = t.Title };
            _dialogOpen = true;
            bool ok;
            try { ok = dlg.ShowDialog(this) == true; } finally { _dialogOpen = false; }
            if (!ok) return;
            _toolFiles = dlg.FileNames.ToList();
            UpdateToolButtons();
        }
        var files = _toolFiles.ToList();
        HidePanel();
        FileTools.Run(t.Id, files);
    }

    // MARK: account

    void RefreshAccount()
    {
        AccProblem.Text = Account.Problem ?? "";
        AccProblem.Visibility = Account.Problem != null ? Visibility.Visible : Visibility.Collapsed;
        if (Account.SignedIn)
        {
            AccTitle.Text = Account.Name ?? Account.Email;
            AccSub.Text = $"{Account.Email} · FlexDrop files up to 500 MB";
            AccButton.Content = "Sign out";
            AccButton.ClearValue(StyleProperty);
            HeaderAccount.Text = Account.Email;
        }
        else if (Account.Waiting)
        {
            AccTitle.Text = "Finish signing in in your browser…";
            AccSub.Text = "Then allow your browser to open D-Tools.";
            AccButton.Content = "Cancel";
            AccButton.ClearValue(StyleProperty);
            HeaderAccount.Text = "";
        }
        else
        {
            AccTitle.Text = "Not signed in";
            AccSub.Text = "Guests can send files up to 200 MB. Sign in with Google for 500 MB.";
            AccButton.Content = "Sign in with Google";
            if (TryFindResource("AccentButtonStyle") is Style s) AccButton.Style = s;
            HeaderAccount.Text = "";
        }
        LimitText.Text = Account.SignedIn ? "Up to 500 MB per file · signed in" : "Up to 200 MB per file · sign in for 500 MB";
    }

    void Account_Click(object sender, RoutedEventArgs e)
    {
        if (Account.SignedIn) Account.SignOut();
        else if (Account.Waiting) Account.CancelSignIn();
        else { Account.SignIn(); }
        RefreshAccount();
    }

    // MARK: settings

    void LoadSettings()
    {
        _loading = true;
        var s = Settings.Current;
        SetTtl.SelectedItem = SetTtl.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == s.Ttl) ?? SetTtl.Items[2];
        SetBurn.IsChecked = s.Burn;
        SetOnePin.IsChecked = s.OnePin;
        SetAlerts.IsChecked = s.DownloadAlerts;
        SetLogin.IsChecked = s.StartAtLogin;
        SetMenu.IsChecked = s.ContextMenu;
        SetHotkey.IsChecked = s.Hotkey;
        SetAutoUpdate.IsChecked = s.AutoUpdate;
        AboutText.Text = $"D-Tools {AppInfo.Version}" + (AppInfo.Build > 0 ? $" ({AppInfo.Build})" : "") +
                         " for Windows\nMade by Dewey’s World · © 2026 Dewey’s World";
        _loading = false;
    }

    void SetTtl_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || SetTtl.SelectedItem is not ComboBoxItem i) return;
        Settings.Current.Ttl = (string)i.Tag;
        Settings.Current.Save();
    }

    void Setting_Click(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        var s = Settings.Current;
        bool menuChanged = s.ContextMenu != (SetMenu.IsChecked == true);
        bool loginChanged = s.StartAtLogin != (SetLogin.IsChecked == true);
        bool hotkeyChanged = s.Hotkey != (SetHotkey.IsChecked == true);
        s.Burn = SetBurn.IsChecked == true;
        s.OnePin = SetOnePin.IsChecked == true;
        s.DownloadAlerts = SetAlerts.IsChecked == true;
        s.StartAtLogin = SetLogin.IsChecked == true;
        s.ContextMenu = SetMenu.IsChecked == true;
        s.Hotkey = SetHotkey.IsChecked == true;
        s.AutoUpdate = SetAutoUpdate.IsChecked == true;
        s.Save();
        try
        {
            if (menuChanged) Installer.SetContextMenu(s.ContextMenu);
            if (loginChanged) Installer.SetStartAtLogin(s.StartAtLogin);
            if (hotkeyChanged) Hotkeys.Apply();
        }
        catch (Exception ex) { Toast.Show("Couldn’t change that setting: " + ex.Message, ToastKind.Error); }
    }

    void CheckUpdates_Click(object sender, RoutedEventArgs e) => _ = Updater.CheckNow(userInitiated: true);

    void Website_Click(object sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(AppInfo.Site) { UseShellExecute = true }); } catch { }
    }

    void Log_Click(object sender, RoutedEventArgs e)
    {
        try { Process.Start(new ProcessStartInfo(AppInfo.DataDir) { UseShellExecute = true }); } catch { }
    }

    void Uninstall_Click(object sender, RoutedEventArgs e)
    {
        HidePanel();
        try
        {
            Process.Start(new ProcessStartInfo(AppInfo.ExePath, "--uninstall") { UseShellExecute = false });
        }
        catch (Exception ex) { Toast.Show(ex.Message, ToastKind.Error); }
    }

    void Quit_Click(object sender, RoutedEventArgs e) => App.Current.Quit();
}

/// Two-column grid that stretches buttons evenly.
public sealed class UniformGrid2 : System.Windows.Controls.Primitives.UniformGrid
{
    public UniformGrid2(int columns) { Columns = columns; }
    public UniformGrid2() { Columns = 2; }
}
