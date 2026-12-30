using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    // Only an untouched launch can use the saved choice. A protocol link,
    // a user edit or a lock permanently disarms it for this process.
    private readonly LaunchLogin launch = new();
    internal void DisarmLaunch() => launch.Disarm();
    private bool resumingSaved, cancelledSaved;
    private string LaunchLabel => T("下次自动登录", "Sign in automatically next time");
    private void SuggestContinue() => Notice(T("未能自动登录。点「继续登录」可切回这台电脑。",
        "Couldn't sign in automatically. Select Continue to sign in on this PC."));

    private void TryLaunchLogin()
    {
        if (state == null || state.Bool("locked") || closed || !loaded || stopped || locking || lockedByOS ||
            Online || !state.Bool("restore") || state["lastLogin"] is not { } row) return;
        if (launch.Take(AudioService.Now, ClockReady && pendingCallback == "" && !resumingSaved &&
            !prompting && !accessBusy && Owner.AtFront() && Dialogs.NoticeFor(XamlRoot) == null))
            _ = Run(() => AtAccess(() => ContinueSaved(row, true)));
    }

    private async Task ContinueSaved(JsonNode row, bool automatic)
    {
        DisarmLaunch();
        if (resumingSaved || !ClockReady || !Owner.AtFront()) return;
        if (!automatic) await LocalPresence();
        if (state?["lastLogin"] != row || !Owner.AtFront()) return;
        var owner = sessionNumber;
        resumingSaved = true;
        cancelledSaved = false;
        if (SavedLoginActions != null) SavedLoginActions.Visibility = Visibility.Collapsed;
        var progress = Line(Heading(T("正在登录…", "Signing in…"), 15),
            new ProgressRing { Width = 21, Height = 21, IsActive = true },
            Identify(ActionButton(T("取消", "Cancel"), CancelSavedLogin), "CancelSavedLogin"));
        progress.MaxWidth = 276;
        SavedProgress.Content = progress;
        SavedProgress.Visibility = Visibility.Visible;
        try
        {
            var result = await Rpc("resumeSaved", row.Selector(enabled: automatic));
            if (!cancelledSaved) AcceptState(result);
        }
        catch (ProtocolException) when (cancelledSaved) { }
        catch (ProtocolException e) when (automatic && e.Message == "DENIED")
        {
            SuggestContinue();
        }
        finally
        {
            if (owner == sessionNumber) ClearSavedProgress();
            resumingSaved = false;
        }
    }
    private StackPanel? SavedLoginActions => (Access.Content as StackPanel)?.Tag as StackPanel;
    private void ClearSavedProgress()
    {
        if (SavedLoginActions != null) SavedLoginActions.Visibility = Visibility.Visible;
        SavedProgress.Content = null;
        SavedProgress.Visibility = Visibility.Collapsed;
    }
    private async Task CancelSavedLogin()
    {
        if (!resumingSaved || cancelledSaved) return;
        cancelledSaved = true;
        var status = Heading(T("正在取消…", "Cancelling…"), 15);
        status.HorizontalAlignment = HorizontalAlignment.Center;
        SavedProgress.Content = status;
        AcceptState(await Rpc("stopReconnect"));
    }

    private ToggleSwitch LaunchOption()
    {
        var toggle = Switch(LaunchLabel, state.Bool("restore"));
        Identify(toggle, "LaunchLogin");
        toggle.Toggled += async (_, _) =>
        {
            if (!toggle.IsEnabled || !Online || state.Bool("restore") == toggle.IsOn) return;
            toggle.IsEnabled = false;
            try
            {
                await Run(async () =>
                {
                    if (toggle.IsOn) await LocalPresence();
                    AcceptState(await Rpc("setLaunch", new { enabled = toggle.IsOn }));
                });
            }
            finally
            {
                toggle.IsOn = state.Bool("restore");
                toggle.IsEnabled = true;
            }
        };
        return toggle;
    }
}
