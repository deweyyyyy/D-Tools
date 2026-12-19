using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace DTools.UI;

/// A small modal text question ("Which pages?", "Password").
public static class Prompt
{
    public static string? Text(string title, string message, string placeholder, string ok, bool secure = false, string initial = "")
    {
        var w = new Window
        {
            Title = title, Width = 400, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, Topmost = true, ShowInTaskbar = true,
        };
        try { w.Icon = Tray.AppImage; } catch { }
        var panel = new StackPanel { Margin = new Thickness(20, 18, 20, 18) };
        panel.Children.Add(new TextBlock { Text = title, FontSize = 18, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
        panel.Children.Add(new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 14), Opacity = 0.8 });

        Control input;
        Func<string> read;
        if (secure)
        {
            var pb = new PasswordBox { Password = initial };
            input = pb; read = () => pb.Password;
        }
        else
        {
            var tb = new TextBox { Text = initial };
            tb.SetValue(Controls.Placeholder.TextProperty, placeholder);
            input = tb; read = () => tb.Text;
        }
        panel.Children.Add(input);

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 18, 0, 0) };
        var okB = new Button { Content = ok, IsDefault = true, MinWidth = 96, Margin = new Thickness(0, 0, 8, 0) };
        try { okB.Style = (Style)Application.Current.FindResource("AccentButtonStyle"); } catch { }
        var cancel = new Button { Content = "Cancel", IsCancel = true, MinWidth = 96 };
        string? result = null;
        okB.Click += (_, _) => { result = read(); w.DialogResult = true; };
        buttons.Children.Add(okB); buttons.Children.Add(cancel);
        panel.Children.Add(buttons);
        w.Content = panel;
        w.Loaded += (_, _) => { w.Activate(); input.Focus(); Keyboard.Focus(input); };
        return w.ShowDialog() == true ? result : null;
    }
}
