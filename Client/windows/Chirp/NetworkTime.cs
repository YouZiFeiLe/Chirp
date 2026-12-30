using System.Text.Json.Nodes;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    // The protocol process owns the sample and rechecks it at each
    // sensitive step, including after a potentially long Hello prompt.
    private JsonNode? clockStatus;
    private readonly List<WeakReference<Button>> timedActions = [];
    private WeakReference<InfoBar>? pairingTime;
    private bool clockFolded;
    private bool ClockReady => clockStatus.Str("status") == "ready";

    private Button NeedsTime(Button control)
    {
        timedActions.RemoveAll(item => !item.TryGetTarget(out _));
        timedActions.Add(new(control));
        control.IsEnabled = ClockReady;
        return control;
    }

    private InfoBar PairingClock()
    {
        var notice = new InfoBar { IsClosable = false };
        pairingTime = new(notice);
        UpdateClockNotice(notice, true);
        return notice;
    }

    private void ShowClock(JsonNode? value)
    {
        clockStatus = value;
        launch.Clock(value.Str("status"));
        foreach (var item in timedActions)
            if (item.TryGetTarget(out var control)) control.IsEnabled = ClockReady;
        RefreshClock();
    }
    private void RefreshClock()
    {
        var visible = !closed && !stopped && !locking && !lockedByOS && !ClockReady &&
            (Online ? section == "profile" : state != null && !state.Bool("corrupt"));
        if (!visible) clockFolded = false;
        var folded = visible && clockFolded;
        if (folded)
        {
            ClockLabel.Text = Online
                ? T("校时未完成，暂不能授权设备 · 查看详情", "Pairing paused until time is checked · Details")
                : T("校时未完成，暂不能登录 · 查看详情", "Sign-in paused until time is checked · Details");
            Label(ClockSummary, ClockLabel.Text);
        }
        ClockSummary.Visibility = Visible(folded);
        UpdateClockNotice(ClockNotice, visible && !folded);
        FitNotices();
        if (pairingTime?.TryGetTarget(out var notice) == true) UpdateClockNotice(notice, true);
    }
    private static Button? ClockRetry(InfoBar bar) =>
        (bar.Content as ActionWrapPanel)?.Children.OfType<Button>().FirstOrDefault();

    private void UpdateClockNotice(InfoBar bar, bool visible)
    {
        if (!visible || ClockReady) { bar.IsOpen = false; return; }
        var status = clockStatus.Str("status");
        long tenths = clockStatus.Num("offsetTenths");
        string seconds = Math.Abs(tenths / 10d).ToString("F1", DisplayCulture);
        bar.Severity = status is "offset" or "unavailable" ? InfoBarSeverity.Warning : InfoBarSeverity.Informational;
        bar.Message = status switch
        {
            "offset" => T($"本机时间比网络时间{(tenths < 0 ? "慢" : "快")}约 {seconds} 秒。请先同步时钟，再回来核对。\n登录或授权设备时，时间偏差需在 2 秒内。",
                $"Your clock is about {seconds} s {(tenths < 0 ? "behind" : "ahead")}. Sync it to within 2 seconds to sign in or pair devices."),
            "unavailable" => T("暂时无法核对时间。请检查网络，Chirp 会自动重试。时间核对成功后才能登录或授权设备。",
                "Check your connection. Chirp will retry the time check automatically. Sign-in and pairing will be available once it succeeds."),
            _ => T("正在核对系统时间…", "Checking system time…")
        };
        var key = status + Language;
        if (!Equals(bar.Tag, key))
        {
            bar.Tag = key;
            if (status == "checking") bar.Content = null;
            else
            {
                var actions = Row();
                actions.Margin = new Microsoft.UI.Xaml.Thickness(0, 0, 0, 12);
                if (status == "offset")
                    actions.Children.Add(Identify(new HyperlinkButton
                    {
                        Content = T("打开日期和时间设置", "Date & time settings"),
                        NavigateUri = new Uri("ms-settings:dateandtime")
                    }, "OpenTimeSettings"));
                actions.Children.Add(Identify(ActionButton(T("重新核对时间", "Check time again"),
                    async () => await Rpc("retryClock")), "RetryNetworkClock"));
                bar.Content = actions;
            }
        }
        if (ClockRetry(bar) is { } retry) retry.IsEnabled = clockStatus.Bool("retry");
        bar.IsOpen = true;
    }
}
