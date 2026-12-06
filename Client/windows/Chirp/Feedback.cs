using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private FeedbackState feedbackState = new();
    private readonly DispatcherTimer feedbackTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private JoinProgress? joinProgress;
    private (ContentDialog Box, TextBlock Time)? fallbackDialog;
    private long uploadGeneration;
    private Action<string, bool>? passwordProgress;
    private bool CanStartUpload => !feedbackState.Maintenance && Draft.IsEnabled && !routeSuspended && call.Bool("ready") && !SendingAttachment;

    private void ResetFeedback()
    {
        feedbackTimer.Stop();
        InvalidateDiagnostics();
        feedbackState = new();
        joinProgress = null;
        DismissFallback();
        passwordProgress = null;
        MaintenanceNotice.IsOpen = ExpiryNotice.IsOpen = JoinNotice.IsOpen = false;
    }

    private void TickFeedback()
    {
        if (closed || member is null || !directoryActive) return;
        RenderFeedback();
        RefreshDeliveryViews();
        if (AudioService.Now >= nextDiagnostics) RefreshDiagnostics();
        DrawDiagnostics();
    }

    private string TimeLeft(long seconds)
    {
        if (seconds <= 0) return T("已到期", "Due now");
        if (seconds >= 86400) return T($"{seconds / 86400} 天 {seconds / 3600 % 24} 小时", $"{seconds / 86400}d {seconds / 3600 % 24}h");
        if (seconds >= 3600) return T($"{seconds / 3600} 小时 {seconds / 60 % 60} 分钟", $"{seconds / 3600}h {seconds / 60 % 60}m");
        if (seconds >= 60) return T($"{seconds / 60} 分 {seconds % 60} 秒", $"{seconds / 60}m {seconds % 60}s");
        return T($"{seconds} 秒", $"{seconds}s");
    }

    private void UpdateWorkAvailability()
    {
        // Invalidate selections still in the picker or thumbnail encoder. A
        // submitted upload may already have a valid reservation.
        if (feedbackState.Maintenance) uploadGeneration++;
        Attach.IsEnabled = CanStartUpload;
        lastRoomRender = "";
        RedrawRooms();
    }

    private void RefreshAfterRejection(string code)
    {
        if (member is null || closed || code is not ("MAINTENANCE_ACTIVE" or "ADMISSION_EXPIRED" or "JOIN_ABORTED" or "JOIN_TIMED_OUT")) return;
        if (code == "MAINTENANCE_ACTIVE")
        {
            feedbackState.BlockNewWork();
            UpdateWorkAvailability();
            RenderFeedback();
        }
        if (directoryActive) _ = Run(Refresh);
    }

    private void DismissExpiry(InfoBar sender, object args) => feedbackState.Reminders(AudioService.Now, dismiss: true);

    private void RenderFeedback()
    {
        if (member is null || closed) return;
        var tick = AudioService.Now;
        var now = feedbackState.Now(tick);
        MaintenanceNotice.IsOpen = feedbackState.Maintenance;
        if (feedbackState.Maintenance)
        {
            MaintenanceNotice.Title = T("服务器维护中", "Server maintenance");
            var left = feedbackState.Deadline - now;
            MaintenanceNotice.Message = T("暂停加入、切换房间和发送新附件。", "Joining, switching rooms and new uploads are paused. ") +
                (left > 0 ? T($"距计划时间还有 {TimeLeft(left)}。", $"Planned maintenance in {TimeLeft(left)}.") :
                    T("等待服务器解除维护。", "Waiting for the server to reopen."));
        }
        var reminders = feedbackState.Reminders(tick);
        ExpiryNotice.IsOpen = reminders.Login || reminders.Device;
        if (ExpiryNotice.IsOpen)
        {
            var login = TimeLeft(feedbackState.LoginExpiry - now);
            var device = TimeLeft(feedbackState.DeviceExpiry - now);
            ExpiryNotice.Message = string.Join(" ", new[] {
                reminders.Login ? T($"登录将在 {login} 后到期，请安排重新登录。", $"Sign-in expires in {login}. Plan to sign in again.") : "",
                reminders.Device ? T($"本机证书将在 {device} 后到期，请在管理设备中检查并安排重新登记。", $"This device certificate expires in {device}. Check Manage devices and plan to register again.") : ""
            }).Trim();
        }
        RenderJoinProgress();
    }

    private void FinishJoin()
    {
        joinProgress = null;
        DismissFallback();
        JoinNotice.IsOpen = false;
        RedrawRooms();
    }

    private async void CancelJoinClick(object sender, RoutedEventArgs args) => await Run(CancelJoin);

    private string JoinStatus(JoinProgress progress, long now)
    {
        if (progress.Cancelling) return T("正在取消加入", "Cancelling");
        if (progress.Expired(now) || progress.Phase == "fallback" && feedbackState.Maintenance)
            return T("正在确认申请结果", "Checking the request status");
        var text = progress.Phase switch
        {
            "waiting" => T($"等待加入，当前第 {progress.Position} 位", $"Waiting to join, position {progress.Position}"),
            "full" => T("队列已满，将自动重试", "Queue full. Retrying automatically"),
            "checkingRoom" => T("正在查看房间成员", "Checking room occupancy"),
            "checking" => L("正在核对入房设备"),
            "preparing" => L("正在协商房间密钥"),
            "confirming" => L("正在确认入房"),
            "joining" => L("正在建立语音连接"),
            "fallback" => T("等待确认普通入房", "Waiting for you to confirm"),
            _ => L("正在验证入房")
        };
        if (progress.Phase is "waiting" or "full")
        {
            var seconds = progress.SecondsLeft(now);
            text += T($" · 最多再等 {seconds} 秒", $" · Up to {seconds}s left");
        }
        return text;
    }

    private void DismissFallback()
    {
        var dialog = fallbackDialog;
        fallbackDialog = null;
        dialog?.Box.Hide();
    }

    private async Task ConfirmNormalJoin(JoinProgress progress)
    {
        var target = call is null
            ? T($"暂时无法平滑加入「{progress.Name}」。", $"A smooth join is unavailable for “{progress.Name}”.")
            : T($"加入「{progress.Name}」后，你会离开当前通话，麦克风默认静音。取消可留在当前通话中。",
                $"Joining “{progress.Name}” will end your current call and start the new one muted. Cancel to stay in your current call.");
        var body = Stack(Text(target), Text(T("普通入房会更新房间密钥。如果房内有人，语音可能短暂中断。身份和密钥仍会照常核验。",
            "Joining normally updates the room keys. Anyone already in the room may hear a brief pause. All identity and key checks still apply.")));
        var time = Secondary("");
        body.Children.Add(time);
        var dialog = Dialogs.Box(XamlRoot, T("改用普通入房？", "Join with a key change?"), body,
            close: "", primary: T("取消", "Cancel"), defaultPrimary: false);
        // WinUI places Secondary on the right. Accent it without making Enter approve by default.
        dialog.SecondaryButtonText = T("普通入房", "Join normally");
        dialog.SecondaryButtonStyle = Design("AccentButtonStyle");
        AutomationProperties.SetAutomationId(dialog, "ConfirmNormalJoin");
        fallbackDialog = (dialog, time);
        dialog.Closing += (sender, args) =>
        {
            if (fallbackDialog?.Box != sender || joinProgress != progress) return;
            fallbackDialog = null;
            if (args.Result != ContentDialogResult.Secondary)
            {
                _ = Run(CancelJoin);
                return;
            }
            if (progress.Approve(AudioService.Now, feedbackState.Maintenance))
                protocol?.Notify("continueJoin", new { key = progress.Key });
            RenderJoinProgress();
        };
        try { await dialog.ShowAsync(); }
        finally { if (fallbackDialog?.Box == dialog) fallbackDialog = null; }
    }

    private void RenderJoinProgress()
    {
        if (joinProgress is not { } progress) return;
        var now = AudioService.Now;
        var ask = progress.CanApprove(now, feedbackState.Maintenance);
        var text = JoinStatus(progress, now);
        if (passwordProgress is { } show) { show(text, ask); return; }
        // WinUI permits one dialog per window. The feedback timer retries after
        // an unrelated dialog closes, always checking this attempt's deadline.
        if (!ask) DismissFallback();
        else if (fallbackDialog is null && Dialogs.NoticeFor(XamlRoot) is null)
            _ = Run(() => ConfirmNormalJoin(progress));
        if (fallbackDialog is { } prompt)
        {
            var seconds = progress.SecondsLeft(now);
            prompt.Time.Text = T($"请在 {seconds} 秒内确认。也可以取消，稍后再试。",
                $"Confirm within {seconds}s, or cancel and try again later.");
        }
        var inDock = JoiningInDock;
        JoinNotice.IsOpen = !inDock && fallbackDialog is null;
        if (inDock)
        {
            DockTitle.Text = progress.Name;
            DockDetail.Text = text;
            DockCancel.IsEnabled = !progress.Cancelling;
            ToolTipService.SetToolTip(DockStatus, $"{progress.Name}\n{text}");
        }
        else
        {
            JoinNotice.Title = progress.Name;
            JoinNotice.Message = text;
            CancelJoinButton.Content = T("取消加入", "Cancel joining");
            CancelJoinButton.IsEnabled = !progress.Cancelling;
        }
    }
}
