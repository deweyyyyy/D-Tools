using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;

namespace DTools.UI;

/// Colours for surfaces we draw ourselves (toasts, PIN tiles) so they match light and dark mode.
public static class Theme
{
    public static bool IsDark
    {
        get
        {
            try
            {
                using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
                return k?.GetValue("AppsUseLightTheme") is int v && v == 0;
            }
            catch { return false; }
        }
    }

    public static Brush Surface => B(IsDark ? "#F02B2B2B" : "#F7FBFBFB");
    public static Brush Stroke => B(IsDark ? "#33FFFFFF" : "#1A000000");
    public static Brush Text => B(IsDark ? "#FFFFFFFF" : "#E4000000");
    public static Brush Muted => B(IsDark ? "#C8FFFFFF" : "#9E000000");
    public static Brush Subtle => B(IsDark ? "#14FFFFFF" : "#0A000000");
    public static Brush Accent => B(IsDark ? "#FF8AB4FF" : "#FF2F5CF0");
    public static Brush Good => B("#FF16A34A");
    public static Brush Bad => B("#FFDC2626");

    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static Brush B(string hex)
    {
        var b = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
        b.Freeze();
        return b;
    }

    public static TextBlock Glyph(string glyph, double size = 16, Brush? brush = null) => new()
    {
        Text = glyph, FontFamily = Icons, FontSize = size, Foreground = brush ?? Text,
        VerticalAlignment = VerticalAlignment.Center,
    };

    public static Brush Brand
    {
        get
        {
            var g = new LinearGradientBrush((Color)ColorConverter.ConvertFromString("#4B7BFF"),
                (Color)ColorConverter.ConvertFromString("#8B5CF6"), 45);
            g.Freeze();
            return g;
        }
    }
}
