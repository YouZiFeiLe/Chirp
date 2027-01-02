using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private RoomReturn? roomReturn;
    private bool returnBlocked;

    private string ReturnProgress(long n) => T($"正在重连（{n}/3）", $"Reconnecting ({n}/3)");

    private string ReturnMic(bool open) => open ? T("接通后将开麦。", "Your mic will turn on when connected.") :
        T("接通后保持静音。", "You’ll stay muted.");

    private string ReturnStatus(EntryAttempt attempt) =>
        ReturnProgress(attempt.ReturnNumber) + T("，", ". ") + ReturnMic(attempt.WantsMic);

    private string ReturnError(string reason) => reason == "CONNECTION_LOST" ?
        T("未能重连原房间。请检查网络后重新加入。", "Couldn’t reconnect to the room. Check your connection and join again.") :
        Error(reason);

    private void ShowReturnProgress(EntryAttempt? attempt)
    {
        if (lobbyNavigation?.ReturnProgress is not { } host) return;
        if (attempt == null)
        {
            host.Visibility = Visibility.Collapsed;
            host.Content = host.Tag = null;
            return;
        }
        var target = RoomName(attempt.Target);
        var stamp = $"{attempt.Id}|{attempt.WantsMic}|{target}";
        if (host.Tag as string == stamp) return;
        host.Tag = stamp;
        var name = Heading(target, 15);
        name.MaxLines = 1;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        ToolTipService.SetToolTip(name, target);
        var progress = Line(Text(ReturnProgress(attempt.ReturnNumber), 14),
            new ProgressRing { Width = 16, Height = 16, IsActive = true });
        var cancel = CancelEntryButton(attempt);
        cancel.HorizontalAlignment = HorizontalAlignment.Stretch;
        AutomationProperties.SetHelpText(cancel, target + " · " + ReturnStatus(attempt));
        var status = Stack(name, progress, Secondary(ReturnMic(attempt.WantsMic), 13), cancel);
        status.Spacing = 6;
        status.Margin = new Thickness(9, 7, 9, 4);
        AutomationProperties.SetLiveSetting(status, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        host.Content = status;
        host.Visibility = Visibility.Visible;
    }

    private void RoomEnded(JsonNode departure)
    {
        var reason = departure.Str("reason");
        var offer = departure["rejoin"];
        var recoverable = reason is "GROUP_LEASE_EXPIRED" or "CONNECTION_LOST";
        var pending = roomReturn;
        if (departure.Str("entry") == Entry)
        {
            // The pipe reader has already revoked the old audio lease. A
            // queued mute, missing device or unfinished unmute wins over it.
            if (callMic is { On: true } mic && !audio.ClosedWithEntry(mic.Entry, mic.Epoch)) mic.Mute();
            if (pending == null)
            {
                rejoinMute = RejoinMute.Remember(state, sessionNumber, call, callMic, reason);
                if (recoverable && offer != null && readiness.Started && joining == null && !returnBlocked && !confirmingLeave &&
                    callMic != null && callMic.Matches(sessionNumber, call) && !call.Bool("interrupted") &&
                    !call.Bool("exhausted") && RejoinMute.For(state, call.Str("room")) is { } owner)
                {
                    var open = callMic.On && callMic.Started && rejoinMute == null;
                    if (!open) rejoinMute = owner;
                    pending = new(offer.Str("id"), owner, offer.Num("until"), open);
                }
            }
            EndCall();
        }
        else if (joining is { } ended) ClearAttempt(ended);
        if (recoverable && pending != null && pending.Matches(state, offer, AudioService.Now))
        {
            roomReturn = pending;
            StartReturning(offer);
            return;
        }
        if (recoverable && pending is { Open: false } && pending.Owner.AppliesTo(state)) rejoinMute = pending.Owner;
        roomReturn = null;
        if (offer != null) CancelReturn(offer.Str("id"));
        if (reason != "")
            Notice(pending != null ? ReturnError(reason) : Error(reason), reason is "TRUST_REPORT_INVALID" or "IDENTITY_CHANGED" or
                "IDENTITY_BLACKLISTED" or "AUTHORIZATION_STALE" ? InfoBarSeverity.Error : InfoBarSeverity.Warning,
                untilConnected: recoverable);
    }

    private void CancelReturn(string id) => protocol?.Notify("cancelRejoin", new { id });

    private void StopReturning(bool notify = true)
    {
        if (roomReturn is not { } pending) return;
        roomReturn = null;
        if (!pending.Open && pending.Owner.AppliesTo(state)) rejoinMute = pending.Owner;
        if (joining is { ReturnNumber: > 0 } attempt)
        {
            attempt.Cancelled = true;
            if (attempt.Entry != "") StopMicrophone(attempt.Entry);
            ClearAttempt(attempt);
        }
        else if (Entry != "" && pending.Owner.Matches(state, call.Str("room")))
        {
            // A fresh group can exist while the first playback is pending.
            returnBlocked = true;
            audio.EndEntry(Entry);
            MuteLocally();
        }
        if (notify) CancelReturn(pending.Id);
    }

    private bool CheckReturnDevices()
    {
        if (!routeSuspended && !audio.InputFaulted && !audio.TestBusy && audio.InputAvailable(resolvedInput) &&
            resolvedOutput != "" && AudioService.ActiveId(false, audio.OutputId) == resolvedOutput) return true;
        StopReturning();
        Notice(Error("AUDIO_DEVICE_UNAVAILABLE"), InfoBarSeverity.Error, untilConnected: true);
        return false;
    }

    private void StartReturning(JsonNode? offer)
    {
        if (roomReturn is not { } pending) return;
        if (!Online || joining != null || call != null || exchange != null ||
            !pending.Matches(state, offer, AudioService.Now) || routeSuspended || audio.InputFaulted)
        {
            StopReturning();
            return;
        }
        var attempt = joining = new EntryAttempt(sessionNumber, pending.Owner.Room, "", pending.Open)
        {
            ReturnNumber = offer.Num("number"), Reporting = true, Reserving = true
        };
        RefreshLobby();
        RefreshEntryNotice();
        _ = Run(() => ReturnToRoom(pending, attempt, offer.Num("next")), false);
    }

    private async Task ReturnToRoom(RoomReturn pending, EntryAttempt attempt, long next)
    {
        bool Current() => roomReturn == pending && joining == attempt && !attempt.Cancelled &&
            sessionNumber == attempt.Login && Online;
        try
        {
            // Never bring the window forward or start a fresh capture in a
            // hidden window. Login recovery and focus share the same budget.
            while (Current())
            {
                var now = AudioService.Now;
                if (now >= pending.Until) throw new IOException("CONNECTION_LOST");
                if (now >= next && Owner.AtFront()) break;
                await Task.Delay((int)Math.Min(pending.Until - now, now < next ? next - now : 250));
            }
            if (!Current() || !CheckReturnDevices()) return;
            var result = await Rpc("rejoin", new { id = pending.Id, room = attempt.Target,
                index = attempt.ReturnNumber, session = state.Str("loginSession") });
            if (!Current() || result == null) return; // login transition, cancellation or late reply
            if (result["retry"] is { } retry)
            {
                ClearAttempt(attempt);
                StartReturning(retry);
                return;
            }
            var entry = result.Str("entry");
            if (entry == "" || result.Str("room") != attempt.Target || AudioService.Now >= pending.Until)
                throw new IOException("ROOM_CHANGED");
            attempt.Receipt = new(attempt.Login, attempt.Target, entry, attempt.Open && pending.Open);
            attempt.Open = false;
            if (!attempt.WantsMic) StopMicrophone(entry);
            FinishEntry(attempt);
        }
        catch (Exception error)
        {
            if (!Current()) return;
            StopReturning();
            if (error is IOException { Message: "CONNECTION_LOST" })
            {
                Notice(ReturnError(error.Message), InfoBarSeverity.Warning, untilConnected: true);
                return;
            }
            throw;
        }
    }
}
