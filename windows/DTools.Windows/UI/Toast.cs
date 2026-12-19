using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace DTools.UI;

public enum ToastKind { Info, Success, Error, Working }

/// Small notice above the clock. Doesn't take focus. Stacks when several jobs run.
public sealed class ToastHandle
{
    internal ToastWindow? Window;
    readonly CancellationTokenSource _cts = new();
    public CancellationToken Token => _cts.Token;
    internal void Cancel() => _cts.Cancel();

    public void Update(string text, double? progress) =>
        Window?.Dispatcher.BeginInvoke(() => Window?.Set(text, ToastKind.Working, progress, null, null));

    public void Done(string text, ToastKind kind = ToastKind.Success, string? actionLabel = null, Action? action = null) =>
        Window?.Dispatcher.BeginInvoke(() =>
        {
            Window?.Set(text, kind, null, actionLabel, action);
            Window?.CloseAfter(TimeSpan.FromSeconds(actionLabel != null ? 7 : kind == ToastKind.Error ? 8 : 4));
        });
}

public static class Toast
{
    internal static readonly List<ToastWindow> Open = new();

    public static ToastHandle Begin(string text)
    {
        var h = new ToastHandle();
        var w = new ToastWindow(h);
        h.Window = w;
        w.Set(text, ToastKind.Working, null, null, null);
        w.Present();
        return h;
    }

    public static void Show(string text, ToastKind kind = ToastKind.Info, string? actionLabel = null, Action? action = null)
    {
        var h = new ToastHandle();
        var w = new ToastWindow(h);
        h.Window = w;
        w.Set(text, kind, null, actionLabel, action);
        w.Present();
        w.CloseAfter(TimeSpan.FromSeconds(actionLabel != null ? 7 : kind == ToastKind.Error ? 8 : 3.5));
    }

    internal static void Layout()
    {
        var area = SystemParameters.WorkArea;
        double y = area.Bottom - 12;
        foreach (var w in Open.AsEnumerable().Reverse())
        {
            w.UpdateLayout();
            var h = w.ActualHeight > 0 ? w.ActualHeight : 76;
            y -= h;
            w.Left = area.Right - w.Width - 12;
            w.Top = y;
            y -= 8;
        }
    }
}

internal sealed class ToastWindow : Window
{
    readonly ToastHandle _handle;
    readonly TextBlock _icon, _text;
    readonly ProgressBar _bar;
    readonly Button _action, _close;
    Action? _onAction;
    DispatcherTimer? _closeTimer;
    bool _working;

    public ToastWindow(ToastHandle handle)
    {
        _handle = handle;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        Width = 380;
        SizeToContent = SizeToContent.Height;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");

        _icon = Theme.Glyph("", 18);
        _icon.Margin = new Thickness(0, 1, 12, 0);
        _icon.VerticalAlignment = VerticalAlignment.Top;
        _text = new TextBlock { TextWrapping = TextWrapping.Wrap, FontSize = 13.5, Foreground = Theme.Text, VerticalAlignment = VerticalAlignment.Center };
        _bar = new ProgressBar { Height = 4, Margin = new Thickness(0, 8, 0, 0), IsIndeterminate = true, Foreground = Theme.Accent, Visibility = Visibility.Collapsed };
        _action = new Button { Margin = new Thickness(10, 0, 0, 0), Padding = new Thickness(12, 4, 12, 4), Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
        _action.Click += (_, _) => { _onAction?.Invoke(); Dismiss(); };
        _close = new Button
        {
            Content = Theme.Glyph("", 10, Theme.Muted), Background = Brushes.Transparent, BorderThickness = new Thickness(0),
            Padding = new Thickness(6), Margin = new Thickness(6, -4, -6, 0), VerticalAlignment = VerticalAlignment.Top, Cursor = System.Windows.Input.Cursors.Hand,
            ToolTip = "Close",
        };
        _close.Click += (_, _) => { if (_working) _handle.Cancel(); Dismiss(); };

        var textCol = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        textCol.Children.Add(_text);
        textCol.Children.Add(_bar);

        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(textCol, 1); Grid.SetColumn(_action, 2); Grid.SetColumn(_close, 3);
        row.Children.Add(_icon); row.Children.Add(textCol); row.Children.Add(_action); row.Children.Add(_close);

        Content = new Border
        {
            Margin = new Thickness(14), Padding = new Thickness(16, 14, 14, 14), CornerRadius = new CornerRadius(10),
            Background = Theme.Surface, BorderBrush = Theme.Stroke, BorderThickness = new Thickness(1),
            Effect = new DropShadowEffect { BlurRadius = 24, ShadowDepth = 6, Opacity = 0.22, Direction = 270 },
            Child = row,
        };
        Width += 28;

        SourceInitialized += (_, _) =>
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            const int GWL_EXSTYLE = -20, WS_EX_NOACTIVATE = 0x08000000, WS_EX_TOOLWINDOW = 0x80;
            SetWindowLong(hwnd, GWL_EXSTYLE, GetWindowLong(hwnd, GWL_EXSTYLE) | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);
        };
        SizeChanged += (_, _) => Toast.Layout();
        MouseEnter += (_, _) => _closeTimer?.Stop();
        MouseLeave += (_, _) => _closeTimer?.Start();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);

    public void Set(string text, ToastKind kind, double? progress, string? actionLabel, Action? action)
    {
        _working = kind == ToastKind.Working;
        _text.Text = text;
        (_icon.Text, _icon.Foreground) = kind switch
        {
            ToastKind.Success => ("", Theme.Good),
            ToastKind.Error => ("", Theme.Bad),
            ToastKind.Working => ("", Theme.Accent),
            _ => ("", Theme.Accent),
        };
        _bar.Visibility = _working ? Visibility.Visible : Visibility.Collapsed;
        _bar.IsIndeterminate = progress is null;
        if (progress is double p) _bar.Value = Math.Clamp(p * 100, 0, 100);
        _close.ToolTip = _working ? "Cancel" : "Close";
        _onAction = action;
        _action.Content = actionLabel;
        _action.Visibility = actionLabel != null ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Present()
    {
        Toast.Open.Add(this);
        Opacity = 0;
        Show();
        Toast.Layout();
        BeginAnimation(OpacityProperty, new DoubleAnimation(1, TimeSpan.FromMilliseconds(160)));
    }

    public void CloseAfter(TimeSpan t)
    {
        _closeTimer?.Stop();
        _closeTimer = new DispatcherTimer { Interval = t };
        _closeTimer.Tick += (_, _) => Dismiss();
        if (!IsMouseOver) _closeTimer.Start();
    }

    void Dismiss()
    {
        _closeTimer?.Stop();
        var a = new DoubleAnimation(0, TimeSpan.FromMilliseconds(140));
        a.Completed += (_, _) => { Close(); Toast.Open.Remove(this); Toast.Layout(); };
        BeginAnimation(OpacityProperty, a);
    }
}
