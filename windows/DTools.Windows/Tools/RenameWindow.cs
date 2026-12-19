using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using DTools.UI;

namespace DTools.Tools;

/// Rename in bulk: numbered names, find &amp; replace, or add text — with a live preview.
public sealed class RenameWindow : Window
{
    readonly List<string> _files;
    readonly ComboBox _mode = new() { Width = 170 };
    readonly TextBox _a = new(), _b = new();
    readonly TextBlock _aLabel = new(), _bLabel = new();
    readonly ListBox _preview = new() { Height = 240 };
    readonly Button _go = new() { Content = "Rename", MinWidth = 100, IsDefault = true };
    readonly TextBlock _status = new() { Opacity = 0.75, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };

    public static void Open(IReadOnlyList<string> files)
    {
        var w = new RenameWindow(files.OrderBy(f => Path.GetFileName(f), new NaturalComparer()).ToList());
        w.Show();
        w.Activate();
    }

    RenameWindow(List<string> files)
    {
        _files = files;
        Title = "Rename in bulk";
        Width = 560; SizeToContent = SizeToContent.Height; ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        try { Icon = Tray.AppImage; } catch { }
        SourceInitialized += (_, _) => Native.StyleWindow(new WindowInteropHelper(this).Handle, Theme.IsDark);

        var root = new StackPanel { Margin = new Thickness(22, 16, 22, 20) };
        root.Children.Add(new TextBlock { Text = $"Rename {files.Count} item{(files.Count == 1 ? "" : "s")}", FontSize = 20, FontWeight = FontWeights.SemiBold });
        root.Children.Add(new TextBlock { Text = "Extensions stay the same. Order: by name.", Opacity = 0.7, Margin = new Thickness(0, 2, 0, 14) });

        _mode.Items.Add("Name and number");
        _mode.Items.Add("Find and replace");
        _mode.Items.Add("Add text");
        _mode.SelectedIndex = 0;
        var modeRow = Row("Style", _mode);
        root.Children.Add(modeRow);
        root.Children.Add(Row(_aLabel, _a));
        root.Children.Add(Row(_bLabel, _b));

        root.Children.Add(new TextBlock { Text = "Preview", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 12, 0, 6) });
        root.Children.Add(_preview);

        var bottom = new DockPanel { Margin = new Thickness(0, 16, 0, 0) };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        var cancel = new Button { Content = "Cancel", MinWidth = 100, IsCancel = true, Margin = new Thickness(0, 0, 8, 0) };
        cancel.Click += (_, _) => Close();
        if (Application.Current.TryFindResource("AccentButtonStyle") is Style s) _go.Style = s;
        _go.Click += (_, _) => Apply();
        buttons.Children.Add(cancel); buttons.Children.Add(_go);
        DockPanel.SetDock(buttons, Dock.Right);
        bottom.Children.Add(buttons);
        bottom.Children.Add(_status);
        root.Children.Add(bottom);
        Content = root;

        _mode.SelectionChanged += (_, _) => ModeChanged();
        _a.TextChanged += (_, _) => Refresh();
        _b.TextChanged += (_, _) => Refresh();
        ModeChanged();
        Loaded += (_, _) => { _a.Focus(); _a.SelectAll(); };
    }

    static FrameworkElement Row(object label, Control input)
    {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(130) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        var l = label as TextBlock ?? new TextBlock { Text = (string)label };
        l.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(input, 1);
        if (input is ComboBox) input.HorizontalAlignment = HorizontalAlignment.Left;
        g.Children.Add(l); g.Children.Add(input);
        return g;
    }

    void ModeChanged()
    {
        switch (_mode.SelectedIndex)
        {
            case 0:
                _aLabel.Text = "Name"; _bLabel.Text = "Start at";
                _a.Text = Common() is { Length: > 0 } c ? c : "File"; _b.Text = "1";
                break;
            case 1:
                _aLabel.Text = "Find"; _bLabel.Text = "Replace with";
                _a.Text = ""; _b.Text = "";
                break;
            case 2:
                _aLabel.Text = "Before name"; _bLabel.Text = "After name";
                _a.Text = ""; _b.Text = "";
                break;
        }
        Refresh();
    }

    /// Longest shared start of the names, e.g. "IMG_" — a good default.
    string Common()
    {
        var names = _files.Select(f => Path.GetFileNameWithoutExtension(f.TrimEnd('\\'))).ToList();
        if (names.Count == 0) return "";
        var p = names[0];
        foreach (var n in names.Skip(1)) while (!n.StartsWith(p, StringComparison.OrdinalIgnoreCase) && p.Length > 0) p = p[..^1];
        return p.Trim(' ', '_', '-', '(').Trim();
    }

    List<(string from, string to)> Plan()
    {
        var plan = new List<(string, string)>();
        int start = int.TryParse(_b.Text, out var st) ? st : 1;
        int digits = Math.Max(2, (start + _files.Count - 1).ToString().Length);
        for (int i = 0; i < _files.Count; i++)
        {
            var f = _files[i].TrimEnd('\\');
            bool dir = Directory.Exists(f);
            var stem = dir ? Path.GetFileName(f) : Path.GetFileNameWithoutExtension(f);
            var ext = dir ? "" : Path.GetExtension(f);
            string name = _mode.SelectedIndex switch
            {
                0 => $"{_a.Text.Trim()} {(start + i).ToString().PadLeft(digits, '0')}".Trim(),
                1 => _a.Text.Length == 0 ? stem : Regex.Replace(stem, Regex.Escape(_a.Text), _b.Text.Replace("$", "$$"), RegexOptions.IgnoreCase),
                _ => _a.Text + stem + _b.Text,
            };
            name = string.Concat(name.Where(c => !Path.GetInvalidFileNameChars().Contains(c))).Trim();
            if (name.Length == 0) name = stem;
            plan.Add((f, Path.Combine(Path.GetDirectoryName(f)!, name + ext)));
        }
        return plan;
    }

    void Refresh()
    {
        var plan = Plan();
        _preview.Items.Clear();
        foreach (var (from, to) in plan.Take(200))
            _preview.Items.Add(new TextBlock { Text = $"{Path.GetFileName(from)}  →  {Path.GetFileName(to)}", TextTrimming = TextTrimming.CharacterEllipsis });
        var dupes = plan.GroupBy(p => p.to, StringComparer.OrdinalIgnoreCase).Any(g => g.Count() > 1);
        var clashes = plan.Any(p => !string.Equals(p.from, p.to, StringComparison.OrdinalIgnoreCase)
                                    && (File.Exists(p.to) || Directory.Exists(p.to))
                                    && !plan.Any(q => string.Equals(q.from, p.to, StringComparison.OrdinalIgnoreCase)));
        _status.Text = dupes ? "Two items would get the same name." : clashes ? "A file with one of these names already exists." : "";
        _go.IsEnabled = !dupes && !clashes && plan.Any(p => p.from != p.to);
    }

    void Apply()
    {
        var plan = Plan().Where(p => p.from != p.to).ToList();
        // Two steps so A→B and B→A don't collide.
        var temp = new List<(string tmp, string to, string from)>();
        try
        {
            foreach (var (from, to) in plan)
            {
                var tmp = Path.Combine(Path.GetDirectoryName(from)!, ".dtools-" + Guid.NewGuid().ToString("N")[..8] + Path.GetExtension(from));
                Move(from, tmp);
                temp.Add((tmp, to, from));
            }
            foreach (var (tmp, to, _) in temp) Move(tmp, to);
            Toast.Show($"Renamed {plan.Count} item{(plan.Count == 1 ? "" : "s")}", ToastKind.Success, "Show", () => FileTools.Reveal(plan[0].to));
            Close();
        }
        catch (Exception ex)
        {
            // Put back whatever is still under a temporary name.
            foreach (var (tmp, _, from) in temp) try { if (File.Exists(tmp) || Directory.Exists(tmp)) Move(tmp, from); } catch { }
            _status.Text = "Couldn’t rename: " + FileTools.Friendly(ex);
        }
    }

    static void Move(string a, string b)
    {
        if (Directory.Exists(a)) Directory.Move(a, b); else File.Move(a, b);
    }
}
