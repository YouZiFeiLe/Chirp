using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private sealed record JoiningPanel(ScrollViewer View, TextBlock Title, TextBlock Hint, TextBlock Time,
        ProgressRing Spinner);

    private JoiningPanel BuildJoiningPanel()
    {
        var art = new Viewbox { Child = Illustration(Gull.Friends, 144) };
        var title = Identify(Heading("", 23), "JoinInstruction");
        AutomationProperties.SetLiveSetting(title, AutomationLiveSetting.Polite);
        var hint = Identify(Secondary("", 15), "JoinHint");
        var time = Identify(Text("", 14, "ChirpAccent"), "JoinTime");
        title.TextAlignment = hint.TextAlignment = time.TextAlignment = TextAlignment.Center;
        var copy = Stack(title, hint, time);
        copy.Spacing = 7;
        var spinner = new ProgressRing { Width = 30, Height = 30 };
        AutomationProperties.SetAccessibilityView(spinner, AccessibilityView.Raw);
        var cancel = Identify(ActionButton(T("取消加入", "Cancel joining"), Leave), "LeaveButton");
        cancel.MinWidth = 132;
        cancel.HorizontalAlignment = HorizontalAlignment.Center;
        var body = Stack(art, copy, spinner, cancel);
        body.VerticalAlignment = VerticalAlignment.Center;
        body.MaxWidth = 460;
        var view = Scroll(new Grid { Children = { body } });
        view.VerticalContentAlignment = VerticalAlignment.Stretch;
        art.Width = art.Height = 140;
        body.Spacing = 18;
        body.Margin = new Thickness(18, 12, 18, 36);
        return new(view, title, hint, time, spinner);
    }

    private bool WaitingExpired => !call.Bool("formal") && call.Rows("waiting").Any(w =>
        w.Bool("self") && w.Str("id") == Entry && w.Num("remaining") <= AudioService.Now - roomSnapshotAt);

    private void RefreshJoiningPanel(JoiningPanel panel)
    {
        var request = call.Rows("waiting").FirstOrDefault(w => w.Bool("self") && w.Str("id") == Entry);
        var left = request.Num("remaining") - (AudioService.Now - roomSnapshotAt);
        var expired = WaitingExpired;
        var title = expired ? T("入房申请已过期", "Request expired") :
            call.Bool("retrying") || request.Bool("retrying") ? T("正在重试加入…", "Retrying…") : Phase(request ?? call);
        Announce(panel.Title, title);
        panel.Hint.Text = expired ? T("请回到房间列表重新加入。", "Join again from the room list.") :
            T("候场时无法收听或收发消息。", "Audio and messages are unavailable while waiting.") +
            (CanMute ? T("正式加入且语音就绪后将开麦。", " Your mic will turn on once admitted and connected.") :
                T("正式加入后麦克风将保持静音。", " Your mic will stay muted once admitted."));
        var timed = request.Bool("expiring") && !expired;
        panel.Time.Visibility = Visible(timed);
        if (timed)
        {
            var seconds = Math.Max(1, (left + 999) / 1000);
            panel.Time.Text = request.Bool("retrying") || call.Bool("retrying")
                ? T($"还会自动重试 {seconds} 秒，超时后请重新加入。", $"Retrying for {seconds}s. Join again after that.")
                : T($"位置还会保留 {seconds} 秒，超时后请重新加入。", $"Your spot is held for {seconds}s. Join again after that.");
        }
        panel.Spinner.IsActive = !expired;
        panel.Spinner.Visibility = Visible(!expired);
    }
}
