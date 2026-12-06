using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Chirp;

public sealed partial class MainPage
{
    private static bool HasPresence(JsonNode? room) => !directoryStale && room.Str("media_status") == "available";

    private string RoomPresenceLabel(JsonNode? room)
    {
        if (!HasPresence(room)) return T("在线状态待同步", "Presence unavailable");
        var count = room.List("participants").Count;
        return count == 0 ? T("暂无成员", "No one in the room") : MemberCount(count);
    }

    private string MemberCount(int count) => T($"{count} 位成员", count == 1 ? "1 member" : $"{count} members");

    private string verificationMessage = "";

    private void FitVerificationNotice()
    {
        if (!RoomVerificationNotice.IsOpen) return;
        var compact = ActualHeight > 0 && ActualHeight < 560 && VerificationTargets.Children.Count > 0;
        VerificationActions.MaxHeight = compact ? 36 : 88;
        RoomVerificationNotice.Message = compact ? "" : verificationMessage;
        AutomationProperties.SetHelpText(RoomVerificationNotice, compact ? verificationMessage : "");
    }

    private void RenderRoomVerificationNotice(JsonNode? roomCall)
    {
        var pending = roomCall.Str("status") == "verify";
        VisualStateManager.GoToState(this, pending ? "RoomAwaitingVerification" : "NormalRoom", false);
        VerificationTargets.Children.Clear();
        if (!pending)
        {
            RoomVerificationNotice.IsOpen = false;
            RoomVerificationNotice.Visibility = Visibility.Collapsed;
            return;
        }

        var entry = roomCall.Str("entry");
        var targets = roomCall.List("peers").OfType<JsonObject>()
            .Where(p => !p.Bool("self") && !p.Bool("trusted"))
            .Select(p => (Peer: p, Name: DisplayName(p.Str("id"), p.Str("name"))))
            .OrderBy(target => target.Name, StringComparer.CurrentCultureIgnoreCase).ToArray();
        var verification = roomCall?["verification"];
        var busy = verification.Str("Step") == "peerBusy";
        var verifying = verification is not null && !busy;
        if (busy && targets.Any(target => target.Peer.Str("id") == verification.Str("Peer")))
        {
            var name = DisplayName(verification.Str("Peer"), verification.Str("Name"));
            RoomVerificationNotice.Title = T($"对方正忙 · {name}", $"{name} is busy");
            verificationMessage = targets.Length > 1
                ? T("请稍后重新邀请，也可以先核验其他成员。", "Try inviting them again later, or verify another participant.")
                : T("请稍后重新邀请。", "Try inviting them again later.");
        }
        else if (targets.Length == 0)
        {
            RoomVerificationNotice.Title = L("等待其他成员互认");
            verificationMessage = L("你已核验房间内的设备。正在等待其他成员完成互认或同步结果。");
        }
        else
        {
            RoomVerificationNotice.Title = T($"有 {targets.Length} 台设备待核验", targets.Length == 1 ? "1 device needs verification" : $"{targets.Length} devices need verification");
            verificationMessage = verifying
                ? T("语音和聊天已暂停。请先完成当前核验。", "Voice and chat are paused. Finish the current verification first.")
                : T("语音和聊天已暂停。选择成员，核对双方设备上的三组安全码。", "Voice and chat are paused. Choose a participant to compare the three security codes.");
        }
        if (verifying)
        {
            var current = ActionButton(T("查看当前核验", "View current verification"), () =>
            {
                RevealVerification();
                return Task.CompletedTask;
            });
            current.MinHeight = 32;
            VerificationTargets.Children.Add(current);
        }
        var byName = targets.ToLookup(target => target.Name, StringComparer.CurrentCultureIgnoreCase);
        foreach (var (peer, name) in targets)
        {
            var deviceName = byName[name].Count() > 1 && DesktopText.Fingerprint(peer.Str("key")) is { Length: >= 8 } fingerprint
                ? $"{name} · {fingerprint[..8]}" : name;
            var retryID = busy && peer.Str("id") == verification.Str("Peer") ? verification.Str("ID") : null;
            var label = retryID is null ? T($"核验 {deviceName}", $"Verify {deviceName}") :
                T($"重新邀请 {deviceName}", $"Invite {deviceName} again");
            var button = ActionButton(label, () => VerifyRoomPeer(entry, peer, retryID));
            button.Content = new TextBlock { Text = label, TextTrimming = TextTrimming.CharacterEllipsis };
            button.MaxWidth = 260;
            button.MinHeight = 32;
            button.IsEnabled = CanInvitePeer(peer.Str("id"), retryID);
            Label(button, label);
            VerificationTargets.Children.Add(button);
        }
        VerificationActions.Visibility = Visible(VerificationTargets.Children.Count != 0);
        RoomVerificationNotice.Visibility = Visibility.Visible;
        RoomVerificationNotice.IsOpen = true;
        FitVerificationNotice();
    }

    private void RevealVerification()
    {
        if (CompactWorkspace && ChatPanel.Visibility == Visibility.Visible)
        {
            showChat = false;
            chatClosing = false;
            LayoutChat();
        }
        StageScroll.ChangeView(null, 0, null, true);
    }

    private bool CanInvitePeer(string peer, string? retryID)
    {
        var current = call?["verification"];
        if (retryID is not null)
            return call.Bool("canRetryVerification") && current.Str("Peer") == peer && current.Str("ID") == retryID;
        return current is null || current.Str("Step") == "peerBusy" && current.Str("Peer") != peer;
    }

    private async Task VerifyRoomPeer(string entry, JsonObject target, string? retryID = null)
    {
        if (selectionType != "room" || selected != call.Str("room") || ownEntry != entry ||
            call.Str("status") != "verify") return;
        var id = target.Str("id");
        var peer = call.List("peers").FirstOrDefault(p => p.Str("id") == id);
        if (!CanInvitePeer(id, retryID) || peer is null || peer.Bool("self") || peer.Bool("trusted") ||
            peer.Str("key") != target.Str("key") || peer.Str("root") != target.Str("root")) return;
        RevealVerification();
        await Rpc("verify", new { action = retryID is null ? "start" : "retry", peer = id, id = retryID });
    }

    private string CallStatus() => routeSuspended ? T("系统音频已中断", "System audio interrupted")
        : call.Bool("ready") ? T("加密通话已就绪", "Encrypted call ready")
        : call.Str("status") switch
        {
            "verify" => T("等待成员互相验证", "Waiting for mutual verification"),
            "securing" => T("正在建立安全连接", "Establishing a secure connection"),
            "connecting" or "" => T("正在建立语音连接", "Connecting to voice"),
            "reconnecting" => T("连接暂时中断，正在重试…", "Connection interrupted. Reconnecting…"),
            "audioInterrupted" => T("系统音频已中断", "System audio interrupted"),
            "paused" => T("通话已暂停", "Call paused"),
            var other => ErrorText(other)
        };

    private void RenderRoom(JsonNode room)
    {
        var joined = call.Str("room") == selected;
        if (!joined && call is not null)
        {
            var switchRoom = ActionButton(T("切换到此房间", "Switch to this room"), () => Join(room), true, "\uE717");
            switchRoom.KeyboardAccelerators.Add(new KeyboardAccelerator { Key = VirtualKey.Enter, Modifiers = VirtualKeyModifiers.Control });
            switchRoom.IsEnabled = joinProgress is null && !feedbackState.Maintenance;
            Stage.Children.Add(Card(Heading(T("切换房间", "Switch rooms"), 17),
                Secondary(T("新房间通过入房检查后会接替当前通话，麦克风默认静音。",
                    "After access is verified, you’ll move to the new room with your microphone muted.")), switchRoom));
        }

        var members = joined ? call.List("peers") : room.List("participants");
        var known = joined || HasPresence(room);
        if (joined && call?["verification"] is JsonObject verification)
            RenderVerification(verification);
        else if (!known)
            Stage.Children.Add(new InfoBar
            {
                IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational,
                Message = members.Count > 0
                    ? T("暂时无法取得最新成员，当前显示上次同步的名单。", "Live presence is unavailable. Showing the last known roster.")
                    : T("暂时无法取得最新成员，稍后会自动更新。", "Live presence is unavailable. The roster will update automatically.")
            });

        var rosterTitle = Heading(T("房间成员", "Participants"), 18);
        Stage.Children.Add(Line(rosterTitle, trailing: known ? StatusPill(MemberCount(members.Count), "\uE716") : null));
        if (members.Count == 1)
            Stage.Children.Add(MemberTile(members[0], joined, solo: true));
        else if (members.Count > 1)
        {
            var tiles = new List<UIElement>(members.Count);
            foreach (var person in members) tiles.Add(MemberTile(person, joined));
            Stage.Children.Add(new ItemsRepeater
            {
                ItemsSource = tiles,
                Layout = new UniformGridLayout
                {
                    MinItemWidth = 176, MinRowSpacing = 12, MinColumnSpacing = 12,
                    ItemsStretch = UniformGridLayoutItemsStretch.Fill, Orientation = Orientation.Horizontal
                }
            });
        }
        else
        {
            var title = joined ? T("正在为你连接", "Connecting you") : known ? T("房间里还没有人", "No one is in this room") : T("等待房间状态", "Waiting for room status");
            var detail = joined ? CallStatus() : known
                ? T("你可以先静音加入，等朋友进来。", "Join with your microphone muted and wait for a friend.")
                : T("连接恢复后会自动更新成员名单。", "Participants will appear when the connection resumes.");
            var badge = BrandEmblem(48);
            badge.HorizontalAlignment = HorizontalAlignment.Center;
            var copy = Stack(badge, Heading(title, 20), Secondary(detail, 14));
            copy.Spacing = 8;
            copy.MaxWidth = 420;
            copy.HorizontalAlignment = HorizontalAlignment.Center;
            foreach (var child in copy.Children.OfType<TextBlock>()) child.TextAlignment = TextAlignment.Center;
            Stage.Children.Add(new Border { Style = Design("ChirpCard"), Padding = new Thickness(24, 34, 24, 34), Child = copy });
        }
    }

    private FrameworkElement MemberTile(JsonNode? person, bool joined, bool solo = false)
    {
        var id = person.Str("id");
        var name = DisplayName(id, person.Str(joined ? "name" : "display_name"));
        var self = joined && person.Bool("self");
        var trusted = self || (joined && person.Bool("trusted"));
        var title = Text(name + (self ? T("（你）", " (you)") : ""), solo ? 19 : 15.5, "ChirpHeading");
        title.TextAlignment = TextAlignment.Center;
        title.MaxLines = 2;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        FrameworkElement nameHeader = title;
        if (trusted)
        {
            var shield = Glyph("\uE8D7", 13);
            shield.Style = Design("ChirpBrandIcon");
            shield.VerticalAlignment = VerticalAlignment.Center;
            var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, HorizontalAlignment = HorizontalAlignment.Center };
            nameRow.Children.Add(title);
            nameRow.Children.Add(shield);
            nameHeader = nameRow;
        }
        var statusText = joined ? PeerIdentityStatus(person) : T("已加入房间", "In the room");
        FrameworkElement statusView;
        if (joined && !trusted)
        {
            var unverifiedPill = StatusPill(statusText, "\uE7BA");
            unverifiedPill.HorizontalAlignment = HorizontalAlignment.Center;
            statusView = unverifiedPill;
        }
        else
        {
            var status = Secondary(statusText, 12);
            status.TextAlignment = TextAlignment.Center;
            statusView = status;
        }
        var avatarSize = solo ? 68 : 54;
        var portrait = new Grid { Width = avatarSize + 28, Height = avatarSize + 28, HorizontalAlignment = HorizontalAlignment.Center };
        portrait.Children.Add(ProfilePicture(id, avatarSize, name));
        var copy = Stack(nameHeader, statusView);
        copy.Spacing = 4;
        var identity = Stack(portrait, copy);
        identity.Spacing = solo ? 10 : 7;
        var tile = new Grid { Padding = new Thickness(4, solo ? 14 : 6, 4, solo ? 14 : 6) };
        tile.Children.Add(identity);
        if (!joined)
        {
            var card = new Border { Style = Design("ChirpCard"), Padding = new Thickness(14), Child = tile };
            if (solo) card.MaxWidth = 340;
            return card;
        }
        var audioStatus = MemberAudioIndicators(showLabels: false);
        identity.Children.Add(audioStatus.View);
        var halo = new SpeakingHalo();
        portrait.Children.Add(halo);
        var button = new Button { Style = Design("ChirpSurfaceButton"), Content = tile };
        if (solo) button.MaxWidth = 340;
        button.Click += (_, _) => ShowMemberFlyout(button, id);
        var menu = new MenuFlyout();
        var infoItem = new MenuFlyoutItem { Text = T("成员详情与诊断", "Details and diagnostics"), Icon = new FontIcon { Glyph = "\uE946" } };
        infoItem.Click += async (_, _) => await Run(() => MemberInfo(id));
        menu.Items.Add(infoItem);
        if (!self)
        {
            var muteItem = new MenuFlyoutItem { Icon = new FontIcon { Glyph = "\uE74F" } };
            muteItem.Click += (_, _) =>
            {
                var nextVol = audio.PeerVolume(id) == 0 ? 100 : 0;
                audio.SetPeerVolume(id, nextVol);
                LogUI("memberVolume");
            };
            var resetItem = new MenuFlyoutItem { Text = T("恢复 100% 音量", "Reset to 100%"), Icon = new FontIcon { Glyph = "\uE767" } };
            resetItem.Click += (_, _) =>
            {
                if (audio.PeerVolume(id) != 100) { audio.SetPeerVolume(id, 100); LogUI("memberVolume"); }
            };
            menu.Opening += (_, _) => muteItem.Text = audio.PeerVolume(id) == 0 ? T("取消本机静音", "Unmute locally") : T("本机静音此成员", "Mute locally");
            menu.Items.Add(muteItem);
            menu.Items.Add(resetItem);
        }
        button.ContextFlyout = menu;
        var action = self ? T("成员信息", "Participant details") : T("成员信息与音量", "Participant details and volume");
        AutomationProperties.SetName(button, name + " · " + action);
        ToolTipService.SetToolTip(button, action);
        var wasSpeaking = false;
        void Update(JsonNode? current)
        {
            var audioSummary = audioStatus.Update(current);
            var speaking = IsSpeaking(current);
            halo.Update(speaking, motionSettings.AnimationsEnabled);
            if (wasSpeaking != speaking)
            {
                button.Style = Design(speaking ? "ChirpSpeakingTile" : "ChirpSurfaceButton");
                wasSpeaking = speaking;
            }
            AutomationProperties.SetHelpText(button, statusText + " · " + audioSummary);
        }
        peerStatus[id] = Update;
        Update(person);
        return button;
    }

    private readonly HashSet<Button> pendingDockActions = new();
    private bool lastDockMuted;
    private bool lastDockListening = true;

    private async Task ToggleListen()
    {
        if (call is null) return;
        audio.Listen = !audio.Listen;
        SyncLogAudio();
        if (!audio.Listen) StopCues();
        RenderDock();
        if (ownEntry.Length != 0) await PublishListening();
    }

    private bool JoiningInDock => call is null && joinProgress is { } progress &&
        selectionType == "room" && selected == progress.Room && RoomDock.Visibility == Visibility.Visible;

    private void RenderDock()
    {
        UpdateReturnCallBanner();
        var joined = call is not null;
        var room = selectionType == "room" ? SelectedRoom() : null;
        RoomDock.Visibility = Visible(joined || room is not null);
        if (RoomDock.Visibility == Visibility.Collapsed) { RenderJoinProgress(); return; }

        var joining = joinProgress is not null;
        var joiningHere = JoiningInDock;
        DockDetail.MaxLines = joiningHere ? 3 : 1;
        var here = joined && selectionType == "room" && selected == call.Str("room");
        var muted = lastDockMuted = call.Bool("muted");
        var listening = lastDockListening = audio.Listen;
        var ready = call.Bool("ready") && !routeSuspended;
        var activeName = here ? "" : directory.List("rooms").FirstOrDefault(r => r.Str("room_id") == call.Str("room")).Str("display_name");
        DockStatusIcon.Glyph = !joined ? "\uE717" : routeSuspended ? "\uE7BA" : !ready ? "\uE72E" : muted ? "\uEC54" : "\uE720";
        DockStatusTile.Style = Design(joined && ready && !muted ? "ChirpActiveInset" : "ChirpInset");
        if (joined)
        {
            var microphone = muted ? T("麦克风已静音", "Microphone muted") : ready
                ? T("麦克风已开启", "Microphone on") : T("麦克风暂停发送", "Microphone transmission paused");
            var playback = listening ? "" : " · " + T("收听已暂停", "Deafened");
            if (!listening && ready) microphone = muted ? T("已静音", "Muted") : T("已开麦", "Mic on");
            DockTitle.Text = activeName.Length > 0 ? activeName : CallStatus();
            DockDetail.Text = (activeName.Length > 0 ? $"{CallStatus()} · {microphone}" : microphone) + playback;
        }
        else
        {
            DockTitle.Text = T("加入语音通话", "Join voice");
            DockDetail.Text = T("入房麦克风默认静音", "Your microphone starts muted");
        }
        var pendingMic = pendingDockActions.Contains(DockMic);
        var leaving = pendingDockActions.Contains(DockLeave);
        var resuming = resumingAudio || pendingDockActions.Contains(DockResume);
        var pending = joiningHere || pendingMic || leaving || resuming || joined && !routeSuspended &&
            call.Str("status") is "connecting" or "reconnecting" or "securing";
        DockProgress.IsActive = pending;
        DockProgress.Visibility = Visible(pending);
        DockStatusIcon.Visibility = Visible(!pending);
        if (leaving) DockDetail.Text = L("正在离开语音");
        else if (resuming) DockDetail.Text = L("正在恢复音频与安全连接");
        else if (pendingMic) DockDetail.Text = L("正在更新麦克风");
        DockResume.Content = T("恢复音频", "Resume audio");
        DockCancel.Content = T("取消加入", "Cancel joining");
        ButtonLabel(DockJoin, T("加入语音", "Join voice"), "\uE717");
        DockUnmuteText.Text = T("开启麦克风", "Unmute");
        DockMuteText.Text = T("静音", "Mute");
        DockUnmuteAction.Opacity = muted ? 1 : 0;
        DockMuteAction.Opacity = muted ? 0 : 1;
        Label(DockMic, muted ? DockUnmuteText.Text : DockMuteText.Text);
        DockMic.Style = Design(joined && !muted && ready ? "ChirpActiveButton" : "ChirpButton");
        DockListenIcon.Glyph = listening ? "\uE767" : "\uE74F";
        DockListen.Style = Design(joined && !listening ? "ChirpActiveButton" : "ChirpButton");
        Label(DockListen, listening ? T("暂停本机收听", "Pause room audio") : T("恢复本机收听", "Resume room audio"));
        ButtonLabel(DockLeave, T("离开房间", "Leave room"), "\uE778");
        void Present(Button button, bool visible, bool enabled = true)
        {
            button.Visibility = Visible(visible);
            button.IsEnabled = enabled && !pendingDockActions.Contains(button);
        }
        Present(DockAudio, true);
        Present(DockResume, joined && routeSuspended, !resumingAudio);
        Present(DockCancel, joiningHere, joinProgress?.Cancelling != true);
        Present(DockJoin, !joined && !joiningHere, !joining && !feedbackState.Maintenance);
        Present(DockMic, joined, ready || !muted);
        Present(DockListen, joined, !routeSuspended);
        Present(DockLeave, joined);
        ToolTipService.SetToolTip(DockStatus, $"{DockTitle.Text}\n{DockDetail.Text}");
        RenderJoinProgress();
    }

    private async void DockActionClick(object sender, RoutedEventArgs args)
    {
        var button = (Button)sender;
        if (!button.IsEnabled || !pendingDockActions.Add(button)) return;
        RenderDock();
        try
        {
            await Run(button.Name switch
            {
                nameof(DockAudio) => AudioSettings,
                nameof(DockListen) => ToggleListen,
                nameof(DockResume) => ResumeAudio,
                nameof(DockCancel) => CancelJoin,
                nameof(DockJoin) => () => SelectedRoom() is { } room ? Join(room) : Task.CompletedTask,
                nameof(DockMic) => Mute,
                nameof(DockLeave) => Leave,
                _ => throw new InvalidOperationException()
            });
        }
        finally
        {
            pendingDockActions.Remove(button);
            if (!closed) RenderDock();
        }
    }

}
