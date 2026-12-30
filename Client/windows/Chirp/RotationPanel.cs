using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private static ProgressRing RotationRing(double size) => new()
    {
        Style = Design("ChirpRotationRing"), IsIndeterminate = false, IsActive = true,
        Minimum = 0, Maximum = 1, Width = size, Height = size, IsHitTestVisible = false, IsTabStop = false
    };

    private RotationPresentation? RefreshRotation(long now)
    {
        var current = CurrentCall;
        var view = RotationPresentation.Read(current, now, routeSuspended || current.Bool("interrupted"));
        if (stageCountdown is { } ring)
        {
            // Keep the button available while the next valid schedule is pending.
            var fraction = view?.CountdownFraction;
            if (ring.IsIndeterminate == fraction.HasValue) ring.IsIndeterminate = !fraction.HasValue;
            if (fraction.HasValue) ring.Value = fraction.Value;
        }
        return view;
    }

    private string RotationTime(long milliseconds) => milliseconds is > 0 and < 253402300800000
        ? DateTimeOffset.FromUnixTimeMilliseconds(milliseconds).ToLocalTime().ToString("yyyy-MM-dd  HH:mm:ss", DisplayCulture) : "—";

    private Task RoundDetails()
    {
        var subtitle = Secondary("");
        var title = Heading("", english ? 20 : 24);
        var lease = Text("", 14);
        subtitle.Style = title.Style = lease.Style = Design("ChirpOnCover");
        title.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
        var heading = Stack(subtitle, title, lease);
        heading.Spacing = 6;
        heading.VerticalAlignment = VerticalAlignment.Center;
        var banner = Cover(SceneFor(call.Str("room")), heading, 112, room: true);
        banner.CornerRadius = new CornerRadius(8);
        banner.SizeChanged += (_, args) => heading.Margin = new Thickness(0, 0, args.NewSize.Width * .31, 0);
        var stateHint = Secondary("");

        var ring = Identify(RotationRing(64), "RotationCountdown");
        var seconds = Text("", 21, "ChirpAccent");
        var unit = Secondary(T("秒", "sec"), 12);
        // The progress ring already announces the remaining time as one phrase.
        AutomationProperties.SetAccessibilityView(seconds, AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(unit, AccessibilityView.Raw);
        seconds.HorizontalAlignment = unit.HorizontalAlignment = HorizontalAlignment.Center;
        var digits = Stack(seconds, unit);
        digits.Spacing = 0;
        var center = new Viewbox
        {
            Child = digits, MaxWidth = 44, MaxHeight = 42, IsHitTestVisible = false,
            StretchDirection = StretchDirection.DownOnly
        };
        var countdown = new Grid { Children = { ring, center } };
        var switching = Tile("\uE72C");
        switching.HorizontalAlignment = HorizontalAlignment.Center;
        var clock = new Grid { Width = 64, Children = { countdown, switching } };
        var estimate = Text("", 14, "ChirpAccent");
        var schedule = Secondary("");
        var next = Stack(Heading(T("下次自动更新密钥", "Next automatic key update"), 16), estimate, schedule);
        next.Spacing = 4;
        next.VerticalAlignment = VerticalAlignment.Center;
        var upcoming = Identify(Line(next, clock), "NextRotation");
        var progress = Heading("", 15);
        var readiness = new ProgressBar();
        var confirmations = new ProgressBar();
        var readyValue = Text("", 13);
        var confirmedValue = Text("", 13);
        StackPanel Report(string label, TextBlock value, ProgressBar bar) => Stack(Line(Secondary(label), trailing: value), bar);
        var reports = Identify(Stack(progress, Report(T("设备已就绪", "Devices ready"), readyValue, readiness),
            Report(T("设备已确认新密钥", "Devices that confirmed the new key"), confirmedValue, confirmations),
            Secondary(T("每台设备都会自动核对并更新，无需手动操作。",
                "Each device checks the update automatically. You don’t need to do anything."))), "RotationReports");
        reports.Margin = new Thickness(0, 0, 0, 6);
        static Grid History(string name, string glyph, Tone tone, TextBlock description, TextBlock time)
        {
            var copy = Stack(Heading(name, 16), description, time);
            copy.Spacing = 3;
            var icon = Tile(glyph, tone);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            return Line(copy, new Grid { Width = 64, Children = { icon } });
        }
        var switched = Secondary("");
        var reason = Text("");
        var last = Identify(History(T("上次更新密钥", "Last key update"), "\uE8D7", Tone.Iris, reason, switched), "LastRotation");
        var established = Secondary("");
        var origin = Text("");
        var start = Identify(History(T("建立安全连接", "Secure connection established"), "\uE71B", Tone.Mint, origin, established), "RotationEstablished");
        var permit = Secondary("");
        var history = DetailSection(T("更新记录与通话许可", "History and call permission"), "\uE823",
            Stack(last, start, Rule(), permit), "RotationHistory");
        var details = Stack(upcoming, reports, history);
        var panel = Identify(Stack(banner, stateHint, details), "RotationDetails");

        void UpdateReport(ProgressBar bar, TextBlock caption, string name, long value, long count, bool current)
        {
            bar.Maximum = Math.Max(1, count);
            bar.Value = current ? Math.Clamp(value, 0, count) : 0;
            caption.Text = current ? T($"{value} / {count} 台", $"{value} / {count}") : "—";
            AutomationProperties.SetName(bar, name + "  " + (current ? caption.Text : T("同步中", "Updating")));
        }
        return ReadInCall(T("通话加密详情", "Call encryption"), panel, () =>
        {
            var now = AudioService.Now;
            var view = RefreshRotation(now);
            var status = CurrentCall.Str("status");
            var remaining = Math.Max(0, (CurrentCall.Num("deadline") - now + 999) / 1000);
            var lifetime = remaining < 60 ? T($"{remaining} 秒", $"{remaining}s") :
                T($"{remaining / 60} 分 {remaining % 60} 秒", $"{remaining / 60}m {remaining % 60}s");
            var state = HasPermit ? T("通话已端到端加密", "Encrypted end to end") : Phase(call);
            permit.Text = HasPermit ? T($"当前许可剩余 {lifetime}。若许可到期后未续期，语音和消息会暂停。",
                $"Current permission expires in {lifetime}. Calls and messages pause if it isn’t renewed.") : Phase(call);
            details.Visibility = Visible(view != null);
            stateHint.Visibility = Visible(view == null);
            if (view is not { } timeline)
            {
                subtitle.Text = T("加密与密钥更新", "Encryption and key updates");
                lease.Text = state;
                (title.Text, stateHint.Text) = status switch
                {
                    "reserving" or "queued" or "preparing" or "checking" => (T("正在建立连接", "Connecting"),
                        T("正在为当前成员建立安全连接，新密钥尚未启用。", "Preparing the secure connection for current members. The new keys are not active yet.")),
                    _ => (T("暂未同步", "Awaiting an update"), T("正在等待最新的密钥信息。", "Waiting for the latest key information."))
                };
                return;
            }
            var sample = timeline.Sample;
            var number = sample.Num("Number");
            var members = sample.Num("Members");
            var interval = sample.Num("Interval") / 1000;
            subtitle.Text = T("当前通话状态", "Current call status");
            title.Text = state;
            var round = T($"第 {number} 轮 · {members} 人", members == 1 ? $"Round {number} · 1 member" : $"Round {number} · {members} members");
            lease.Text = timeline.Previous ? T("上次确认的密钥 · ", "Last confirmed keys · ") + round : round;
            var fraction = timeline.CountdownFraction;
            countdown.Visibility = Visible(fraction.HasValue);
            estimate.Visibility = switching.Visibility = Visible(!fraction.HasValue);
            if (fraction.HasValue)
            {
                seconds.Text = timeline.Seconds.ToString(DisplayCulture);
                ring.Value = fraction.Value;
                AutomationProperties.SetName(ring, T($"距下次自动更新密钥约 {timeline.Seconds} 秒", $"Next automatic key update in about {timeline.Seconds}s"));
            }
            else estimate.Text = timeline.Previous ? T("正在更新密钥，等待新的通话许可", "Updating keys and waiting for call permission.") :
                T("等待切换", "Waiting for the switch");
            schedule.Text = T($"每 {interval} 秒自动更新一次。", $"Chirp updates the keys every {interval} seconds.");
            reports.Visibility = Visible(timeline.Reports);
            long target = sample.Num("TargetCount"), ready = sample.Num("Ready"), accepted = sample.Num("Accepted");
            progress.Text = !timeline.ConfirmedCounts ? T("正在同步更新进度", "Checking update progress") :
                accepted == target ? T("已收齐确认，等待切换", "Confirmations complete. Waiting to switch.") :
                sample.Bool("VerifyReady") ? T("等待设备确认新密钥", "Waiting for key confirmations") :
                ready == target ? T("所有设备已就绪", "All devices are ready") :
                sample.Str("CandidateKind") == "add" ? T("正在为新成员准备密钥", "Preparing keys for a new member") :
                T("正在准备新密钥", "Preparing new keys");
            UpdateReport(readiness, readyValue, T("设备已就绪", "Devices ready"), ready, target, timeline.ConfirmedCounts);
            UpdateReport(confirmations, confirmedValue, T("设备已确认新密钥", "Devices that confirmed the new key"), accepted, target, timeline.ConfirmedCounts);
            last.Visibility = Visible(number > 1);
            reason.Text = sample.Str("Reason") switch
            {
                "initial_connection" => T("启用首轮密钥", "First keys activated"),
                "members_changed" => T("房间成员变化", "Membership changed"),
                "scheduled_rotation" => T("按计划自动更新", "Scheduled update"),
                _ => T("恢复通信时更新", "Updated when reconnecting")
            };
            switched.Text = RotationTime(sample.Num("Switched"));
            established.Text = RotationTime(sample.Num("Established"));
            origin.Text = number == 1 ? reason.Text : T("成员变动后，重新计算密钥更新次数", "Counting restarts when membership changes");
        });
    }
}
