using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;

namespace Chirp;

public sealed partial class MainPage
{
    private static Style Design(string key) => (Style)Application.Current.Resources[key];

    private static TextBlock Text(string value, double size = 14, string style = "ChirpBody") => new()
    {
        Style = Design(style),
        Text = value,
        FontSize = size,
        VerticalAlignment = VerticalAlignment.Center
    };

    private static TextBlock Secondary(string value, double size = 13) => Text(value, size, "ChirpSecondary");

    private static TextBlock Heading(string value, double size = 20)
    {
        var heading = Text(value, size, "ChirpHeading");
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        return heading;
    }

    private static StackPanel Stack(params UIElement[] children)
    {
        var panel = new StackPanel { Spacing = 10 };
        foreach (var child in children) panel.Children.Add(child);
        return panel;
    }

    private static ActionWrapPanel Row(params UIElement[] children)
    {
        var panel = new ActionWrapPanel();
        foreach (var child in children) panel.Children.Add(child);
        return panel;
    }

    // Give the text the remaining width so long names and translations can wrap.
    private static Grid Line(FrameworkElement content, FrameworkElement? leading = null, FrameworkElement? trailing = null)
    {
        var grid = new Grid { ColumnSpacing = 12 };
        if (leading is not null)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.Children.Add(leading);
        }
        Grid.SetColumn(content, grid.ColumnDefinitions.Count);
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(content);
        if (trailing is not null)
        {
            Grid.SetColumn(trailing, grid.ColumnDefinitions.Count);
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.Children.Add(trailing);
        }
        return grid;
    }

    private static Border Card(params UIElement[] children) => new() { Style = Design("ChirpCard"), Child = Stack(children) };

    private static FontIcon Glyph(string glyph, double size = 16)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = size };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        return icon;
    }

    private static Border IconTile(string glyph)
    {
        var icon = Glyph(glyph, 19);
        icon.Style = Design("ChirpBrandIcon");
        return IconTile(icon);
    }

    private static Border IconTile(UIElement icon) =>
        new() { Style = Design("ChirpInset"), Width = 38, Height = 38, Child = icon };

    private static Brush ThemeBrush(string key) => (Brush)Application.Current.Resources[key];

    private static Border StatusPill(string text, string? glyph = null, bool emphasized = false, bool danger = false)
    {
        var label = Text(text, 12, emphasized || danger ? "ChirpHeading" : "ChirpSecondary");
        label.FontWeight = emphasized || danger ? FontWeights.SemiBold : FontWeights.Normal;
        if (danger) label.Foreground = ThemeBrush("DangerBrush");
        else if (emphasized) label.Foreground = ThemeBrush("SpeakingInkBrush");
        FrameworkElement content = label;
        if (glyph is not null)
        {
            var icon = Glyph(glyph, 11);
            icon.Foreground = label.Foreground;
            var row = Line(label, leading: icon);
            row.ColumnSpacing = 5;
            content = row;
        }
        return new Border
        {
            Background = ThemeBrush(danger ? "DangerSurfaceBrush" : emphasized ? "SpeakingSurfaceBrush" : "SubtleBrush"),
            BorderBrush = ThemeBrush(danger ? "DangerEdgeBrush" : emphasized ? "SpeakingInkBrush" : "EdgeBrush"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(11),
            Padding = new Thickness(9, 3, 9, 3),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Child = content
        };
    }

    private static Grid KeyValueRow(string label, string value, bool monospace = false)
    {
        var keyText = Secondary(label, 13);
        keyText.VerticalAlignment = VerticalAlignment.Top;
        var valText = Text(value, 13);
        valText.IsTextSelectionEnabled = true;
        valText.TextAlignment = TextAlignment.Right;
        valText.HorizontalAlignment = HorizontalAlignment.Right;
        if (monospace) valText.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        var grid = new Grid { ColumnSpacing = 16, Padding = new Thickness(0, 2, 0, 2) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(keyText);
        Grid.SetColumn(valText, 1);
        grid.Children.Add(valText);
        return grid;
    }

    private static Border KeyValueGroup(IList<(string Label, string Value)> rows, string? header = null)
    {
        var list = new StackPanel { Spacing = 6 };
        if (!string.IsNullOrEmpty(header))
        {
            var title = Text(header, 13, "ChirpHeading");
            title.Margin = new Thickness(0, 0, 0, 2);
            list.Children.Add(title);
        }
        var first = true;
        foreach (var (label, value) in rows)
        {
            if (!first) list.Children.Add(new Border { Style = Design("ChirpDivider") });
            first = false;
            list.Children.Add(KeyValueRow(label, value));
        }
        return new Border
        {
            Style = Design("ChirpInset"),
            Padding = new Thickness(12, 10, 12, 10),
            Child = list
        };
    }

    private Border FingerprintBox(string value, string? label = null)
    {
        var mono = new TextBlock
        {
            Text = value,
            FontSize = 12.5,
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
            Foreground = ThemeBrush("InkBrush"),
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            VerticalAlignment = VerticalAlignment.Center
        };
        UIElement body = mono;
        if (value.Length > 0 && value != "—")
        {
            var icon = Glyph("\uE8C8", 13);
            var copyLabel = T("复制", "Copy");
            var copy = new Button
            {
                Style = Design("ChirpToolbarButton"),
                Width = 30, Height = 30, Padding = new Thickness(0),
                VerticalAlignment = VerticalAlignment.Center,
                Content = icon
            };
            Label(copy, string.IsNullOrEmpty(label) ? copyLabel : $"{copyLabel} · {label}");
            copy.Click += (_, _) =>
            {
                var pkg = new DataPackage();
                pkg.SetText(value);
                Clipboard.SetContent(pkg);
                icon.Glyph = "\uE73E";
                icon.Style = Design("ChirpBrandIcon");
                var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1400) };
                timer.Tick += (_, _) =>
                {
                    timer.Stop();
                    icon.Glyph = "\uE8C8";
                    icon.Style = null;
                };
                timer.Start();
            };
            body = Line(mono, trailing: copy);
        }
        var box = new Border
        {
            Style = Design("ChirpInset"),
            BorderBrush = ThemeBrush("EdgeBrush"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(10, 6, 6, 6),
            Child = body
        };
        if (string.IsNullOrEmpty(label)) return box;
        var wrapper = new StackPanel { Spacing = 4 };
        wrapper.Children.Add(Secondary(label, 12));
        wrapper.Children.Add(box);
        return new Border { Child = wrapper };
    }

    private static Border QrSurface(FrameworkElement qrImage)
    {
        return new Border
        {
            Background = new SolidColorBrush(Microsoft.UI.Colors.White),
            BorderBrush = ThemeBrush("EdgeBrush"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14),
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = qrImage
        };
    }

    private static Border BrandEmblem(double size = 32)
    {
        var bars = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = Math.Max(2, Math.Round(size * 0.08)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        double[] heights = [0.24, 0.42, 0.60, 0.36, 0.22];
        var barWidth = Math.Max(2, Math.Round(size * 0.085));
        foreach (var ratio in heights)
        {
            bars.Children.Add(new Rectangle
            {
                Width = barWidth,
                Height = Math.Max(4, Math.Round(size * ratio)),
                RadiusX = barWidth / 2,
                RadiusY = barWidth / 2,
                Fill = ThemeBrush("TextOnAccentFillColorPrimaryBrush"),
                VerticalAlignment = VerticalAlignment.Center
            });
        }
        var badge = new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(Math.Round(size * 0.26)),
            Background = ThemeBrush("AccentFillColorDefaultBrush"),
            Child = bars
        };
        AutomationProperties.SetAccessibilityView(badge, AccessibilityView.Raw);
        return badge;
    }

    private static void Label(FrameworkElement element, string label)
    {
        AutomationProperties.SetName(element, label);
        ToolTipService.SetToolTip(element, label);
    }

    private static void ButtonLabel(Button button, string label, string glyph)
    {
        if (button.Content is Grid && AutomationProperties.GetName(button) == label) return;
        var line = Line(new TextBlock { Text = label, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center }, Glyph(glyph));
        line.ColumnSpacing = 8;
        button.Content = line;
        AutomationProperties.SetName(button, label);
    }

    private Button ActionButton(string label, Func<Task> action, bool primary = false, string? glyph = null)
    {
        var button = new Button { Content = label, Style = Design(primary ? "ChirpPrimary" : "ChirpButton") };
        if (glyph is not null) ButtonLabel(button, label, glyph);
        button.Click += async (_, _) => { button.IsEnabled = false; await Run(action); button.IsEnabled = true; };
        return button;
    }

    private static Border EmptyState(string title, string detail, FrameworkElement illustration)
    {
        var copy = Stack(Heading(title, 17), Secondary(detail, 13.5));
        copy.Spacing = 4;
        copy.VerticalAlignment = VerticalAlignment.Center;
        var card = Card(Line(copy, illustration));
        card.Padding = new Thickness(20, 18, 20, 18);
        return card;
    }
}

// The status text can change mid-click. Only the available width and the command
// sizes decide whether the controls share a row with the status.
public sealed partial class RoomDockPanel : Panel
{
    private const double StatusWidth = 164, ColumnGap = 12, RowGap = 8;
    private double commandWidth;
    private bool stacked;

    protected override Size MeasureOverride(Size available)
    {
        var status = Children[0];
        var commands = Children[1];
        commands.Measure(new Size(available.Width, double.PositiveInfinity));
        // Round up so fractional DPI scaling cannot wrap the final button during arrange.
        commandWidth = Math.Ceiling(commands.DesiredSize.Width);
        stacked = available.Width < StatusWidth + ColumnGap + commandWidth;
        var width = stacked ? available.Width : available.Width - ColumnGap - commandWidth;
        status.Measure(new Size(width, double.PositiveInfinity));
        return stacked
            ? new Size(Math.Max(status.DesiredSize.Width, commands.DesiredSize.Width),
                status.DesiredSize.Height + RowGap + commands.DesiredSize.Height)
            : new Size(status.DesiredSize.Width + ColumnGap + commandWidth,
                Math.Max(status.DesiredSize.Height, commands.DesiredSize.Height));
    }

    protected override Size ArrangeOverride(Size final)
    {
        var status = Children[0];
        var commands = Children[1];
        if (stacked)
        {
            var height = status.DesiredSize.Height;
            status.Arrange(new Rect(0, 0, final.Width, height));
            commands.Arrange(new Rect(0, height + RowGap, final.Width, commands.DesiredSize.Height));
        }
        else
        {
            var x = final.Width - commandWidth;
            status.Arrange(new Rect(0, 0, Math.Max(0, x - ColumnGap), final.Height));
            commands.Arrange(new Rect(x, 0, commandWidth, final.Height));
        }
        return final;
    }
}

// Native buttons keep their normal tab order when a narrow pane or larger text wraps a row.
public sealed partial class ActionWrapPanel : Panel
{
    private const double Gap = 8;

    protected override Size MeasureOverride(Size available) => Layout(available.Width, arrange: false);

    protected override Size ArrangeOverride(Size final)
    {
        Layout(final.Width, arrange: true);
        return final;
    }

    private Size Layout(double width, bool arrange)
    {
        double x = 0, y = 0, rowHeight = 0, usedWidth = 0;
        foreach (var child in Children)
        {
            if (child.Visibility == Visibility.Collapsed) continue;
            if (!arrange) child.Measure(new Size(width, double.PositiveInfinity));
            var size = child.DesiredSize;
            if (x > 0 && x + size.Width > width)
            {
                x = 0;
                y += rowHeight + Gap;
                rowHeight = 0;
            }
            if (arrange) child.Arrange(new Rect(x, y, size.Width, size.Height));
            usedWidth = Math.Max(usedWidth, x + size.Width);
            x += size.Width + Gap;
            rowHeight = Math.Max(rowHeight, size.Height);
        }
        return new Size(usedWidth, y + rowHeight);
    }
}
