using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;

namespace DTools.UI.Controls;

/// Grey hint text inside an empty TextBox: &lt;TextBox c:Placeholder.Text="6-digit PIN"/&gt;
public static class Placeholder
{
    public static readonly DependencyProperty TextProperty = DependencyProperty.RegisterAttached(
        "Text", typeof(string), typeof(Placeholder), new PropertyMetadata(null, OnChanged));

    public static string? GetText(DependencyObject o) => (string?)o.GetValue(TextProperty);
    public static void SetText(DependencyObject o, string? v) => o.SetValue(TextProperty, v);

    static void OnChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not TextBox tb) return;
        void Refresh()
        {
            var layer = AdornerLayer.GetAdornerLayer(tb);
            if (layer == null) return;
            foreach (var a in layer.GetAdorners(tb) ?? []) if (a is HintAdorner) layer.Remove(a);
            if (string.IsNullOrEmpty(tb.Text) && GetText(tb) is { Length: > 0 } hint) layer.Add(new HintAdorner(tb, hint));
        }
        tb.Loaded += (_, _) => Refresh();
        tb.TextChanged += (_, _) => Refresh();
    }

    sealed class HintAdorner(TextBox box, string hint) : Adorner(box)
    {
        protected override void OnRender(DrawingContext dc)
        {
            IsHitTestVisible = false;
            var ft = new FormattedText(hint, System.Globalization.CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                new Typeface(box.FontFamily, box.FontStyle, box.FontWeight, box.FontStretch), box.FontSize,
                new SolidColorBrush(Color.FromArgb(0x80, 0x80, 0x80, 0x80)), VisualTreeHelper.GetDpi(this).PixelsPerDip);
            var x = box.Padding.Left + box.BorderThickness.Left + 3;
            var y = (box.ActualHeight - ft.Height) / 2;
            dc.DrawText(ft, new Point(x, y));
        }
    }
}
