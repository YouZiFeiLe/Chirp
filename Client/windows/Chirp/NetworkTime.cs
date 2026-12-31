using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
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

    private async Task OpenTimeSettings()
    {
        var owner = sessionNumber;
        try
        {
            if (await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:dateandtime"))) return;
        }
        catch (Exception e) when (e is COMException or Win32Exception or UnauthorizedAccessException
            or IOException or InvalidOperationException or NotSupportedException or ArgumentException)
        {
            Debug.WriteLine(e.Message);
        }

        // Some Windows 10 installations cannot activate the Settings URI.
        RequireSession(owner);
        try
        {
            using var panel = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "control.exe"))
            {
                ArgumentList = { Path.Combine(Environment.SystemDirectory, "timedate.cpl") }
            });
            if (panel != null) return;
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or UnauthorizedAccessException)
        {
            Debug.WriteLine(e.Message);
        }
        Notice(T("无法自动打开日期和时间设置。请按 Win + I，选择「时间和语言」→「日期和时间」。",
            "Couldn't open date and time settings. Press Win + I and go to Time & language → Date & time."), InfoBarSeverity.Warning);
    }

    private void UpdateClockNotice(InfoBar bar, bool visible)
    {
        if (!visible || ClockReady) { bar.IsOpen = false; return; }
        var status = clockStatus.Str("status");
        long tenths = clockStatus.Num("offsetTenths");
        string seconds = Math.Abs(tenths / 10d).ToString("F1", DisplayCulture);
        bar.Severity = status is "offset" or "unavailable" ? InfoBarSeverity.Warning : InfoBarSeverity.Informational;
        bar.Message = status switch
        {
            "offset" => T($"本机时间比网络时间{(tenths < 0 ? "慢" : "快")}约 {seconds} 秒。\n请在「设置 → 时间和语言 → 日期和时间」同步时钟。\n登录或授权设备时，时间偏差需在 2 秒内。",
                $"Your clock is about {seconds} s {(tenths < 0 ? "behind" : "ahead")}. Go to Settings → Time & language → Date & time and sync it to within 2 seconds to sign in or pair devices."),
            "unavailable" => T("暂时无法核对时间。请检查网络，Chirp 会自动重试。时间核对成功后才能登录或授权设备。",
                "Check your connection. Chirp will retry the time check automatically. Sign-in and pairing will be available once it succeeds."),
            _ => T("正在核对系统时间…", "Checking system time…")
        };
        var key = status + Language;
        if (!Equals(bar.Tag, key))
        {
            bar.Tag = key;
            if (status is not ("offset" or "unavailable")) bar.Content = null;
            else
            {
                var actions = Row();
                actions.Margin = new Microsoft.UI.Xaml.Thickness(0, 0, 0, 12);
                if (status == "offset")
                {
                    var settings = Identify(new HyperlinkButton
                    {
                        Content = T("打开日期和时间设置", "Date & time settings")
                    }, "OpenTimeSettings");
                    settings.Click += async (_, _) => await Run(OpenTimeSettings, false);
                    actions.Children.Add(settings);
                }
                actions.Children.Add(Identify(ActionButton(T("重新核对时间", "Check time again"),
                    async () => await Rpc("retryClock")), "RetryNetworkClock"));
                var hint = Identify(Secondary(""), "ClockRetryStatus");
                hint.Margin = new Microsoft.UI.Xaml.Thickness(0, 8, 0, 8);
                actions.Children.Add(hint);
                bar.Content = actions;
            }
        }
        if (bar.Content is ActionWrapPanel row)
        {
            var canRetry = clockStatus.Bool("retry");
            var remaining = clockStatus.Num("retrySeconds");
            row.Children.OfType<Button>().Single().Visibility = Visible(canRetry);
            var progress = row.Children.OfType<TextBlock>().Single();
            progress.Visibility = Visible(!canRetry);
            progress.Text = remaining > 0 ? T($"{remaining} 秒后联网核对", $"Checking online in {remaining} s")
                : T("正在联网核对时间…", "Checking network time…");
        }
        bar.IsOpen = true;
    }
}
