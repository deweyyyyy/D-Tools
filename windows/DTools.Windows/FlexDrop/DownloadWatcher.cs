using System;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace DTools.FlexDrop;

/// "Downloaded" alerts: checks recent PINs every minute while any are waiting (cheap /cloud-meta calls).
public static class DownloadWatcher
{
    static DispatcherTimer? _timer;
    static bool _busy;

    public static void Start()
    {
        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(60) };
        _timer.Tick += async (_, _) => await Check();
        Kick();
    }

    public static void Kick()
    {
        if (_timer == null) return;
        if (Waiting().Any()) _timer.Start(); else _timer.Stop();
    }

    static System.Collections.Generic.IEnumerable<SentItem> Waiting() =>
        Settings.Current.History.Where(h => !h.Gone && h.DownloadedAt == null && !h.HasPassword && h.ExpiresAt > DateTime.Now);

    static async Task Check()
    {
        if (_busy) return;
        _busy = true;
        try
        {
            bool changed = false;
            foreach (var h in Waiting().Take(15).ToList())
            {
                var (state, at) = await FlexDropApi.DownloadStatus(h.Pin);
                if (state == DownloadState.Downloaded)
                {
                    h.DownloadedAt = at ?? DateTime.Now;
                    changed = true;
                    if (Settings.Current.DownloadAlerts)
                        App.Current.Tray.Balloon("Downloaded", $"{h.FileName} (PIN {h.Pin}) was just downloaded.", () => SendFlow.ShowResult(h));
                }
                else if (state == DownloadState.Gone) { h.Gone = true; changed = true; }
            }
            foreach (var h in Settings.Current.History.Where(h => !h.Gone && h.ExpiresAt <= DateTime.Now)) { h.Gone = true; changed = true; }
            if (changed) SendFlow.HistoryChanged();
        }
        finally { _busy = false; Kick(); }
    }
}
