using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using DTools.UI;
using QRCoder;

namespace DTools.FlexDrop;

public partial class SendWindow : Window
{
    public enum Phase { Options, Uploading, Done, Failed }

    List<SentItem> _results = new();
    SentItem? _current;
    readonly DispatcherTimer _poll;
    public Action? OnSend, OnRetry, OnCancelUpload;

    public SendWindow()
    {
        InitializeComponent();
        try { Icon = Tray.AppImage; } catch { }
        _poll = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
        _poll.Tick += async (_, _) => await RefreshStatus();
        Closed += (_, _) => _poll.Stop();
        SourceInitialized += (_, _) => Native.StyleWindow(new WindowInteropHelper(this).Handle, Theme.IsDark);
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && DonePanel.Visibility == Visibility.Visible) Close(); };
    }

    public void SetPhase(Phase p)
    {
        OptionsPanel.Visibility = p == Phase.Options ? Visibility.Visible : Visibility.Collapsed;
        UploadPanel.Visibility = p == Phase.Uploading ? Visibility.Visible : Visibility.Collapsed;
        DonePanel.Visibility = p == Phase.Done ? Visibility.Visible : Visibility.Collapsed;
        FailPanel.Visibility = p == Phase.Failed ? Visibility.Visible : Visibility.Collapsed;
        if (p == Phase.Done) _poll.Start(); else _poll.Stop();
    }

    // MARK: options

    public void ShowOptions(string summary, int fileCount, string ttl, bool burn, bool onePin)
    {
        OptSummary.Text = summary;
        OptTtl.SelectedItem = OptTtl.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == ttl) ?? OptTtl.Items[2];
        OptBurn.IsChecked = burn;
        OptOnePin.IsChecked = onePin;
        OptPassword.Password = "";
        OnePinRow.Visibility = OnePinSep.Visibility = fileCount > 1 ? Visibility.Visible : Visibility.Collapsed;
        SetPhase(Phase.Options);
    }

    public FlexDropOptions ReadOptions() => new(
        (string)((ComboBoxItem)OptTtl.SelectedItem).Tag,
        OptBurn.IsChecked == true,
        OptPassword.Password.Length >= 4 ? OptPassword.Password : "",
        OptOnePin.IsChecked == true);

    void Send_Click(object sender, RoutedEventArgs e)
    {
        if (OptPassword.Password.Length is > 0 and < 4)
        {
            Toast.Show("Passwords need at least 4 characters.", ToastKind.Info);
            return;
        }
        OnSend?.Invoke();
    }

    void Cancel_Click(object sender, RoutedEventArgs e) => Close();
    void Retry_Click(object sender, RoutedEventArgs e) => OnRetry?.Invoke();
    void CancelUpload_Click(object sender, RoutedEventArgs e) => OnCancelUpload?.Invoke();

    // MARK: uploading

    public void ShowProgress(string label, double fraction, long sent, long total)
    {
        if (UploadPanel.Visibility != Visibility.Visible) SetPhase(Phase.Uploading);
        UpLabel.Text = label;
        UpBar.Value = fraction * 100;
        UpPercent.Text = $"{fraction:P0}";
        UpBytes.Text = total > 0 ? $"{DTools.FileUtil.Size(sent)} of {DTools.FileUtil.Size(total)}" : "";
    }

    public void ShowFailure(string message)
    {
        FailText.Text = message;
        SetPhase(Phase.Failed);
    }

    // MARK: done

    public void ShowResults(List<SentItem> results, string? note)
    {
        _results = results;
        PinPicker.Items.Clear();
        foreach (var r in results) PinPicker.Items.Add(new ComboBoxItem { Content = $"{r.Pin} · {Trim(r.FileName, 16)}", Tag = r });
        PinPicker.Visibility = results.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        NoteText.Text = note ?? "";
        NoteText.Visibility = note != null ? Visibility.Visible : Visibility.Collapsed;
        SetPhase(Phase.Done);
        if (results.Count > 1) PinPicker.SelectedIndex = 0; else Select(results[0]);
    }

    static string Trim(string s, int n) => s.Length <= n ? s : s[..(n - 1)] + "…";

    void PinPicker_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (PinPicker.SelectedItem is ComboBoxItem { Tag: SentItem r }) Select(r);
    }

    void Select(SentItem r)
    {
        _current = r;
        DoneName.Text = r.FileName + (r.HasPassword ? " · password-protected" : "") + (r.Burn ? " · burns after download" : "");
        PinText.Text = string.Join(" ", r.Pin.ToCharArray());
        LinkText.Text = r.Link.Replace("https://", "");
        QrImage.Source = Qr(r.Link);
        UpdateStatus(r);
        _ = RefreshStatus();
    }

    void UpdateStatus(SentItem r)
    {
        if (r.Gone) StatusText.Text = "Expired or deleted";
        else if (r.DownloadedAt is DateTime d) StatusText.Text = $"✓ Downloaded at {d:t}" + (r.Burn ? " · now deleted" : "");
        else StatusText.Text = $"Waiting for download · expires {Relative(r.ExpiresAt)}";
        StatusText.Foreground = r.DownloadedAt != null ? Theme.Good : (TryFindResource("TextFillColorSecondaryBrush") as System.Windows.Media.Brush ?? Theme.Muted);
    }

    static string Relative(DateTime t)
    {
        var d = t - DateTime.Now;
        if (d.TotalMinutes < 1) return "now";
        if (d.TotalMinutes < 60) return $"in {(int)d.TotalMinutes} min";
        if (d.TotalHours < 24) return $"in {(int)Math.Round(d.TotalHours)} h";
        return $"in {(int)Math.Round(d.TotalDays)} days";
    }

    async System.Threading.Tasks.Task RefreshStatus()
    {
        var r = _current;
        if (r == null || r.Gone || r.DownloadedAt != null || r.HasPassword) return;
        var (state, at) = await FlexDropApi.DownloadStatus(r.Pin);
        if (state == DownloadState.Downloaded) r.DownloadedAt = at ?? DateTime.Now;
        else if (state == DownloadState.Gone) r.Gone = true;
        else return;
        SendFlow.HistoryChanged(r);
        if (r == _current) UpdateStatus(r);
    }

    public static BitmapImage Qr(string text)
    {
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(text, QRCodeGenerator.ECCLevel.M);
        var png = new PngByteQRCode(data).GetGraphic(10, [0, 0, 0, 255], [255, 255, 255, 255], drawQuietZones: false);
        var img = new BitmapImage();
        img.BeginInit();
        img.CacheOption = BitmapCacheOption.OnLoad;
        img.StreamSource = new MemoryStream(png);
        img.EndInit();
        img.Freeze();
        return img;
    }

    void PinText_Click(object sender, MouseButtonEventArgs e) => CopyPin_Click(sender, e);

    void Qr_Click(object sender, MouseButtonEventArgs e)
    {
        if (QrImage.Source is BitmapSource b) { Clipboard.SetImage(b); Toast.Show("QR code copied", ToastKind.Success); }
    }

    void CopyPin_Click(object sender, RoutedEventArgs e)
    {
        if (_current == null) return;
        Clipboard.SetText(_current.Pin);
        Toast.Show($"PIN {_current.Pin} copied", ToastKind.Success);
    }

    void CopyLink_Click(object sender, RoutedEventArgs e)
    {
        if (_current == null) return;
        Clipboard.SetText(_current.Link);
        Toast.Show("Link copied", ToastKind.Success);
    }

    void Open_Click(object sender, RoutedEventArgs e)
    {
        if (_current == null) return;
        try { Process.Start(new ProcessStartInfo(_current.Link) { UseShellExecute = true }); } catch { }
    }

    async void Delete_Click(object sender, RoutedEventArgs e)
    {
        if (_current == null) return;
        var r = _current;
        if (MessageBox.Show(this, $"Delete PIN {r.Pin} from FlexDrop? Nobody will be able to download it.", "Delete from FlexDrop",
                MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return;
        await FlexDropApi.Delete(r.Pin);
        SendFlow.Forget(r);
        _results.Remove(r);
        Toast.Show("Deleted from FlexDrop", ToastKind.Info);
        if (_results.Count == 0) Close(); else ShowResults(_results, null);
    }
}
