using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media.Imaging;
using DTools.Tools;
using DTools.UI;
using Microsoft.Win32;

namespace DTools.FlexDrop;

/// Sending and receiving with FlexDrop — same rules as the Mac app.
public static class SendFlow
{
    static SendWindow? _window;
    static List<string> _pending = new();
    static List<string> _temps = new();
    static CancellationTokenSource? _cts;

    public static event Action? HistoryUpdated;

    /// True while an upload is running.
    public static bool Busy => _cts != null && !_cts.IsCancellationRequested;

    static SendWindow Window()
    {
        if (_window == null)
        {
            var w = new SendWindow();
            _window = w;
            w.Closed += (_, _) => { if (_window == w) _window = null; _cts?.Cancel(); CleanTemps(); };
            _window.OnSend = () => Upload(_window!.ReadOptions());
            _window.OnRetry = () => Upload(_lastOptions ?? Defaults(_pending.Count));
            _window.OnCancelUpload = () => { _cts?.Cancel(); };
        }
        if (!_window.IsVisible) _window.Show();
        if (_window.WindowState == WindowState.Minimized) _window.WindowState = WindowState.Normal;
        _window.Activate();
        _window.Topmost = true; _window.Topmost = false;
        return _window;
    }

    static FlexDropOptions? _lastOptions;

    static FlexDropOptions Defaults(int count) =>
        new(Settings.Current.Ttl, Settings.Current.Burn, "", Settings.Current.OnePin || count <= 1);

    /// Folders become one ZIP each; other files go as they are.
    static List<string> Prepare(IReadOnlyList<string> paths)
    {
        var files = new List<string>();
        foreach (var p in paths)
        {
            if (Directory.Exists(p))
            {
                var zip = Path.Combine(DTools.FileUtil.TempDir(), Path.GetFileName(p.TrimEnd('\\', '/')) + ".zip");
                DTools.FileUtil.Zip([p], zip);
                _temps.Add(Path.GetDirectoryName(zip)!);
                files.Add(zip);
            }
            else if (File.Exists(p)) files.Add(p);
        }
        return files;
    }

    static void CleanTemps()
    {
        foreach (var t in _temps) try { Directory.Delete(t, true); } catch { }
        _temps.Clear();
    }

    /// Upload straight away with the saved options (right-click, Send to, hotkey).
    public static void Send(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0) return;
        if (_cts != null && !_cts.IsCancellationRequested && _window?.IsVisible == true)
        {
            Toast.Show("FlexDrop is still sending. Try again when it’s done.", ToastKind.Info);
            return;
        }
        CleanTemps();
        _pending = Prepare(paths);
        if (_pending.Count == 0) return;
        Window();
        Upload(Defaults(_pending.Count));
    }

    /// Show expiry / burn / password / one-PIN first.
    public static void SendWithOptions(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0) return;
        CleanTemps();
        _pending = Prepare(paths);
        if (_pending.Count == 0) return;
        var total = _pending.Sum(f => new FileInfo(f).Length);
        var label = _pending.Count == 1 ? Path.GetFileName(_pending[0]) : $"{_pending.Count} files";
        Window().ShowOptions($"{label} · {DTools.FileUtil.Size(total)}", _pending.Count, Settings.Current.Ttl, Settings.Current.Burn,
            Settings.Current.OnePin);
    }

    public static void PickAndSend(bool withOptions = false)
    {
        var dlg = new OpenFileDialog { Multiselect = true, Title = "Send to FlexDrop" };
        if (dlg.ShowDialog() != true) return;
        if (withOptions) SendWithOptions(dlg.FileNames); else Send(dlg.FileNames);
    }

    /// Files, an image or text from the clipboard.
    public static void SendClipboard()
    {
        try
        {
            if (Clipboard.ContainsFileDropList())
            {
                Send(Clipboard.GetFileDropList().Cast<string>().ToList());
                return;
            }
            if (Clipboard.ContainsImage() && Clipboard.GetImage() is BitmapSource img)
            {
                CleanTemps();
                var dir = DTools.FileUtil.TempDir();
                _temps.Add(dir);
                var path = Path.Combine(dir, $"Clipboard {DateTime.Now:yyyy-MM-dd HH.mm.ss}.png");
                var enc = new PngBitmapEncoder();
                enc.Frames.Add(BitmapFrame.Create(img));
                using (var fs = File.Create(path)) enc.Save(fs);
                _pending = [path];
                Window();
                Upload(Defaults(1));
                return;
            }
            if (Clipboard.ContainsText())
            {
                var text = Clipboard.GetText();
                if (string.IsNullOrWhiteSpace(text)) { Toast.Show("The clipboard is empty.", ToastKind.Info); return; }
                _ = SendText(text);
                return;
            }
            Toast.Show("Copy some files, a picture or text first.", ToastKind.Info);
        }
        catch (Exception ex)
        {
            Toast.Show("Couldn’t read the clipboard: " + ex.Message, ToastKind.Error);
        }
    }

    static async Task SendText(string text)
    {
        var w = Window();
        w.ShowProgress("Text snippet", 0.3, 0, 0);
        try
        {
            var o = Defaults(1);
            var r = await FlexDropApi.UploadText(text, o);
            Finish([r], null);
        }
        catch (Exception ex) { _window?.ShowFailure(ex.Message); }
    }

    static void Upload(FlexDropOptions opts)
    {
        var files = _pending.ToList();
        if (files.Count == 0) return;
        _lastOptions = opts;
        var s = Settings.Current;
        s.Ttl = opts.Ttl; s.Burn = opts.Burn;
        if (files.Count > 1) s.OnePin = opts.OnePin;
        s.Save();

        var sizes = files.Select(f => new FileInfo(f).Length).ToList();
        var limit = Account.SignedIn ? FlexDropApi.SignedInLimit : FlexDropApi.ChunkedLimit;
        var tooBig = sizes.FindIndex(x => x > limit);
        if (tooBig >= 0)
        {
            var name = Path.GetFileName(files[tooBig]);
            Window().ShowFailure(Account.SignedIn || sizes[tooBig] > FlexDropApi.SignedInLimit
                ? $"“{name}” is over {limit / 1_048_576} MB, the FlexDrop limit."
                : $"“{name}” is over 200 MB. Sign in with Google (D-Tools → Settings) to send files up to 500 MB.");
            return;
        }

        var total = Math.Max(1, sizes.Sum());
        var label = files.Count == 1 ? Path.GetFileName(files[0]) : $"{files.Count} files";
        var w = Window();
        w.ShowProgress(label, 0, 0, total);
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();

        long sent = 0;
        var lastUi = DateTime.MinValue;
        var progress = new Progress<long>(n =>
        {
            sent += n;
            if ((DateTime.Now - lastUi).TotalMilliseconds < 80) return;
            lastUi = DateTime.Now;
            _window?.ShowProgress(label, Math.Min(0.99, (double)sent / total), Math.Min(sent, total), total);
        });

        _ = Task.Run(async () =>
        {
            var small = files.Where((_, i) => sizes[i] <= FlexDropApi.SingleLimit).ToList();
            var large = files.Where((_, i) => sizes[i] > FlexDropApi.SingleLimit).ToList();
            var outList = new List<SentItem>();
            string? note = null;
            try
            {
                for (int i = 0; i < small.Count; i += FlexDropApi.MaxFilesPerUpload)
                {
                    var batch = small.Skip(i).Take(FlexDropApi.MaxFilesPerUpload).ToList();
                    try
                    {
                        outList.AddRange(await FlexDropApi.CloudUpload(batch, opts, progress, cts.Token));
                    }
                    catch (NeedsVerificationException)
                    {
                        note = "FlexDrop wanted a human check, so these were sent with the standard 7-day link (no expiry, burn or password options).";
                        foreach (var f in batch) outList.Add(await FlexDropApi.ShortcutsUpload(f, progress, cts.Token));
                    }
                }
                foreach (var f in large) outList.Add(await FlexDropApi.ChunkedUpload(f, opts, progress, cts.Token));
                App.Current.Dispatcher.Invoke(() => Finish(outList, note));
            }
            catch (OperationCanceledException) when (cts.IsCancellationRequested)
            {
                App.Current.Dispatcher.Invoke(() =>
                {
                    if (outList.Count > 0) Finish(outList, "Cancelled. These files were sent before you stopped it.");
                    else { _window?.Close(); Toast.Show("Upload cancelled", ToastKind.Info); }
                });
            }
            catch (Exception ex)
            {
                Log.Write("Send", ex);
                var msg = ex is System.Net.Http.HttpRequestException ? "Can’t reach FlexDrop. Check your internet connection." : ex.Message;
                App.Current.Dispatcher.Invoke(() => _window?.ShowFailure(msg));
            }
            finally
            {
                if (_cts == cts) _cts = null;
            }
        });
    }

    static void Finish(List<SentItem> results, string? note)
    {
        var s = Settings.Current;
        s.History = results.Concat(s.History).Take(40).ToList();
        s.Save();
        HistoryUpdated?.Invoke();
        DownloadWatcher.Kick();
        if (results.Count == 1) { try { Clipboard.SetText(results[0].Link); } catch { } }
        System.Media.SystemSounds.Asterisk.Play();
        if (_window != null) _window.ShowResults(results, note ?? (results.Count == 1 ? "Link copied to the clipboard." : null));
        else Toast.Show(results.Count == 1 ? $"Sent · PIN {results[0].Pin}" : $"Sent {results.Count} PINs", ToastKind.Success);
    }

    public static void ShowResult(SentItem r)
    {
        _pending.Clear();
        Window().ShowResults([r], null);
    }

    public static void HistoryChanged(SentItem? r = null)
    {
        Settings.Current.Save();
        HistoryUpdated?.Invoke();
    }

    public static void Forget(SentItem r)
    {
        Settings.Current.History.RemoveAll(h => h.Pin == r.Pin);
        Settings.Current.Save();
        HistoryUpdated?.Invoke();
    }

    // MARK: receiving

    public static async Task Receive(string raw, string? password = null)
    {
        var pin = new string(raw.Where(char.IsDigit).ToArray());
        if (pin.Length is < 4 or > 6) { Toast.Show("A PIN has 4 to 6 digits.", ToastKind.Info); return; }
        var t = Toast.Begin($"Receiving {pin}…");
        var dir = AppInfo.Downloads;
        try
        {
            var meta = await FlexDropApi.Meta(pin, password);
            var got = new List<string>();
            var prog = new Progress<(long done, long? total)>(p =>
                t.Update($"Receiving {pin} · {DTools.FileUtil.Size(p.done)}" + (p.total is long tot ? $" of {DTools.FileUtil.Size(tot)}" : ""),
                    p.total is long tt && tt > 0 ? (double)p.done / tt : null));
            switch (meta)
            {
                case PinMeta.NotFound:
                    t.Done($"Nothing for PIN {pin}. It may have expired or already been downloaded.", ToastKind.Info);
                    return;
                case PinMeta.NeedsPassword:
                    t.Done($"PIN {pin} needs a password", ToastKind.Info);
                    var pw = Prompt.Text("Password needed", $"PIN {pin} is password-protected.", "Password", "Unlock", secure: true);
                    if (!string.IsNullOrEmpty(pw)) await Receive(pin, pw);
                    return;
                case PinMeta.Single s:
                    got.Add(await FlexDropApi.Download(pin, password, s.FileName, dir, prog, t.Token));
                    break;
                case PinMeta.Batch b:
                    foreach (var (id, name) in b.Items)
                        got.Add(await FlexDropApi.Download($"download/{id}", null, name, dir, prog, t.Token));
                    break;
            }
            System.Media.SystemSounds.Asterisk.Play();
            var first = got[0];
            t.Done(got.Count == 1 ? $"Received {Path.GetFileName(first)} · saved to Downloads" : $"Received {got.Count} files · saved to Downloads",
                ToastKind.Success, "Show", () => FileTools.Reveal(first));
        }
        catch (OperationCanceledException) { t.Done("Cancelled", ToastKind.Info); }
        catch (Exception ex)
        {
            Log.Write("Receive", ex);
            t.Done(ex is System.Net.Http.HttpRequestException ? "Can’t reach FlexDrop. Check your internet connection." : ex.Message, ToastKind.Error);
        }
    }
}
