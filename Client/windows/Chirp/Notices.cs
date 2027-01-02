using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace Chirp;

public sealed partial class MainPage
{
    private long? dismissedMaintenance;
    private bool dismissOnConnection;
    private readonly DispatcherTimer successTimer = new();

    private void SetupNotices()
    {
        var shadow = (ThemeShadow)NoticeCard.Shadow;
        shadow.Receivers.Add(Surface);
        foreach (var bar in Notices.Children.OfType<InfoBar>())
        {
            bar.Visibility = Visibility.Collapsed;
            bar.RegisterPropertyChangedCallback(InfoBar.IsOpenProperty, (_, _) =>
            {
                bar.Visibility = Visible(bar.IsOpen);
                FitNotices();
                if (bar.IsOpen) NoticeList.ChangeView(null, 0, null, true);
            });
        }
        LinkNotice.CloseButtonClick += (_, _) =>
        {
            pendingCallback = "";
            LinkNotice.ActionButton = null;
        };
        ServiceNotice.CloseButtonClick += (_, _) => dismissedMaintenance = (lobby?["maintenance"]).Num("revision");
        ClockNotice.CloseButtonClick += (_, _) =>
        {
            clockFolded = true;
            RefreshClock();
        };
        ClockSummary.Click += (_, _) =>
        {
            clockFolded = false;
            RefreshClock();
            (ClockNotice.Content as ActionWrapPanel)?.Children.OfType<ButtonBase>()
                .FirstOrDefault(b => b.Visibility == Visibility.Visible)?.Focus(FocusState.Programmatic);
        };
        bool hovering = false, focused = false;
        Banner.PointerEntered += (_, _) => hovering = true;
        Banner.PointerExited += (_, _) => hovering = false;
        Banner.GotFocus += (_, _) => focused = true;
        Banner.LostFocus += (_, _) => focused = false;
        successTimer.Tick += (_, _) =>
        {
            if (!Owner.AtFront() || hovering || focused || Dialogs.NoticeFor(XamlRoot) != null) return;
            Banner.IsOpen = false;
        };
        Banner.Closed += (_, _) =>
        {
            successTimer.Stop();
            hovering = focused = false;
        };
    }

    private void PlaceNotices()
    {
        // A connection or clock error belongs beside the affected form.
        // During a call notices overlay only the roster, never the editor.
        var target = Online ? (Panel)PagePanel : WelcomeBody;
        if (target.Children.Contains(NoticeCard)) return;
        PagePanel.Children.Remove(NoticeCard);
        WelcomeBody.Children.Remove(NoticeCard);
        if (Online) PagePanel.Children.Add(NoticeCard);
        else WelcomeBody.Children.Insert(0, NoticeCard);
        NoticeCard.Translation = new(0, 0, Online ? 32 : 0);
        FitNotices();
    }

    private void FitNotices()
    {
        if (!Notices.Children.Any(child => child.Visibility == Visibility.Visible))
        {
            if (NoticeCard.Visibility == Visibility.Collapsed) return;
            NoticeCard.Visibility = Visibility.Collapsed;
            CheckRead();
            return;
        }
        // Leave both the voice controls and a growing, multi-line composer accessible.
        var stage = section == "stage" && call.Bool("formal") ? stageColumns : null;
        var bottom = stage?.CallBarHeight ?? 0;
        NoticeCard.HorizontalAlignment = !Online ? HorizontalAlignment.Stretch :
            stage != null ? HorizontalAlignment.Left : HorizontalAlignment.Right;
        var directory = stage != null ? roomColumns?.Host.ColumnDefinitions[0].ActualWidth ?? 0 : 0;
        NoticeCard.Margin = Online ? new Thickness(directory + 16, 8, 16, bottom + 16) : default;
        NoticeCard.MaxWidth = !Online ? double.PositiveInfinity :
            stage != null ? Math.Clamp(stage.Host.ColumnDefinitions[0].ActualWidth - 32, 300, 424) : 424;
        NoticeCard.MaxHeight = Math.Clamp((ActualHeight - bottom) * .5, 128, 300);
        if (NoticeCard.Visibility != Visibility.Visible)
        {
            NoticeCard.Visibility = Visibility.Visible;
            Reveal(NoticeList);
            if (!Online) WelcomeScroller.ChangeView(null, 0, null, true);
        }
    }

    private void Notice(string message, InfoBarSeverity severity = InfoBarSeverity.Informational,
        ButtonBase? action = null, bool keepOpen = false, bool untilConnected = false)
    {
        if (closed || lockedByOS) return;
        var target = Dialogs.NoticeFor(XamlRoot) ?? Banner;
        target.ActionButton = action;
        target.Message = message;
        target.Severity = severity;
        target.IsOpen = true;
        if (target != Banner) return;
        dismissOnConnection = untilConnected;
        NoticeList.ChangeView(null, 0, null, true);
        successTimer.Stop();
        if (severity == InfoBarSeverity.Success && !keepOpen && action == null)
        {
            successTimer.Interval = TimeSpan.FromSeconds(Math.Max(5, systemUI.MessageDuration));
            successTimer.Start();
        }
    }
}
