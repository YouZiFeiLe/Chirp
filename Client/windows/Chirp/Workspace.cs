using System.Text.Json.Nodes;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.UI.Core;

namespace Chirp;

public sealed partial class MainPage
{
    private static readonly Dictionary<string, AttachmentStatus> transfers = new();
    private bool? showChat;
    private bool syncingChatToggle;
    private readonly Dictionary<string, Action<JsonNode?>> peerStatus = new();
    private static readonly Dictionary<string, Microsoft.UI.Xaml.Media.ImageSource> thumbnails = new();
    private async Task Refresh()
    {
        if (member is null) return;
        if (refreshing) { refreshQueued = true; return; }
        refreshing = true;
        try
        {
            do
            {
                refreshQueued = false;
                var login = member;
                var visibility = directoryVisibility;
                JsonNode? next;
                try { next = await Rpc("state"); }
                catch when (!ReferenceEquals(login, member) || visibility != directoryVisibility || !directoryActive) { continue; }
                catch { MarkDirectoryStale(); throw; }
                if (!ReferenceEquals(login, member) || member is null || directoryVisibility != visibility || !directoryActive) continue;
                var blocked = feedbackState.Maintenance;
                feedbackState.Directory(next, AudioService.Now);
                if (blocked != feedbackState.Maintenance) UpdateWorkAvailability();
                RenderFeedback();
                // The clock advances even when directory and media presence are unchanged.
                next?.AsObject().Remove("server_time");
                var digest = next?.ToJsonString() ?? "";
                if (digest == lastDirectory && !directoryStale) continue;
                profiles.Snapshot(next.List("members"));
                lastDirectory = digest; directory = next; SetDirectoryStale(false);
                if (!directory.List("rooms").Any(r => r.Str("room_id") == selected)) selected = directory.List("rooms").FirstOrDefault().Str("room_id");
                BuildNav();
                if (selectionType == "room") Render();
            } while (refreshQueued && member is not null);
        }
        finally { refreshing = false; }
    }
    private void SetDirectoryStale(bool value)
    {
        directoryStale = value;
        if (profileSyncNotice is { } notice) notice.IsOpen = value;
    }
    private void MarkDirectoryStale()
    {
        if (member is null || directoryStale) return;
        SetDirectoryStale(true);
        BuildNav();
        if (selectionType == "room") Render();
    }
    private static IconElement CallWaveIcon() => (IconElement)((DataTemplate)Application.Current.Resources["CallWaveIcon"]).LoadContent();

    private static NavigationViewItem NavItem(string title, string tag, IconElement icon, string? detail = null, InfoBadge? badge = null, bool paneOpen = true)
    {
        var item = new NavigationViewItem { Content = title, Tag = tag, Icon = icon, InfoBadge = badge };
        if (detail is not null)
        {
            var label = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = FontWeights.SemiBold, FontSize = 13.5 };
            var summary = Secondary(detail, 12);
            summary.TextWrapping = TextWrapping.NoWrap;
            summary.TextTrimming = TextTrimming.CharacterEllipsis;
            var lines = Stack(label, summary);
            lines.Spacing = 1;
            item.Content = lines;
            item.MinHeight = paneOpen ? 48 : 40;
        }
        Label(item, detail is null ? title : title + " · " + detail);
        return item;
    }

    private void UpdateReturnCallBanner()
    {
        var awayFromCall = call is not null && (selectionType != "room" || selected != call.Str("room"));
        ReturnCallButton.Visibility = Visible(awayFromCall);
        if (!awayFromCall) return;
        var roomName = directory.List("rooms").FirstOrDefault(r => r.Str("room_id") == call.Str("room")).Str("display_name");
        ReturnCallRoom.Text = roomName.Length > 0 ? roomName : CallStatus();
        Label(ReturnCallButton, T("返回通话", "Return to call") + (roomName.Length > 0 ? " · " + roomName : ""));
    }

    private void BuildNav()
    {
        buildingNav = true;
        try
        {
            Nav.MenuItems.Clear();
            Nav.FooterMenuItems.Clear();
            Nav.MenuItems.Add(new NavigationViewItemHeader { Content = T("房间", "Rooms") });
            var paneOpen = Nav.IsPaneOpen;
            foreach (var room in directory.List("rooms"))
            {
                var id = room.Str("room_id");
                var inCall = call.Str("room") == id;
                var count = inCall ? call.List("peers").Count : HasPresence(room) ? room.List("participants").Count : 0;
                var badge = count > 0 ? new InfoBadge { Value = count } : null;
                if (badge is not null)
                    AutomationProperties.SetAccessibilityView(badge, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
                var icon = inCall ? CallWaveIcon() : Glyph(room.Bool("password_required") ? "\uE72E" : count > 0 ? "\uE716" : "\uE95B");
                var detail = inCall ? T("当前通话", "Current call") : RoomPresenceLabel(room);
                var title = room.Str("display_name");
                var item = NavItem(title, "room:" + id, icon, detail, badge, paneOpen);
                if (inCall && count > 0) Label(item, $"{title} · {detail} · {MemberCount(count)}");
                Nav.MenuItems.Add(item);
                if (selectionType == "room" && selected == id) Nav.SelectedItem = item;
            }
            var contacts = NavItem(T("好友", "Friends"), "friends", Glyph("\uE716"));
            Nav.FooterMenuItems.Add(contacts);
            if (selectionType == "friends") Nav.SelectedItem = contacts;
            var preferences = NavItem(T("设置", "Settings"), "settings", Glyph("\uE713"));
            Nav.FooterMenuItems.Add(preferences);
            if (selectionType == "settings") Nav.SelectedItem = preferences;
            UpdateReturnCallBanner();
            UpdateSidebarIdentity();
        }
        finally { buildingNav = false; }
    }

    private void UpdateSidebarIdentity()
    {
        var id = member.Str("id");
        var name = DisplayName(id, member.Str("display_name"));
        if (SidebarAvatar.Content is not null && SidebarName.Text == name) return;
        SidebarName.Text = name;
        SidebarAvatar.Content = ProfilePicture(id, 28, name);
    }

    private void Navigated(NavigationView sender, NavigationViewSelectionChangedEventArgs e)
    {
        if (buildingNav || member is null || e.SelectedItem is not NavigationViewItem { Tag: string tag }) return;
        if (tag.StartsWith("room:", StringComparison.Ordinal))
        {
            selectionType = "room";
            selected = tag[5..];
        }
        else selectionType = tag;
        LogUI(selectionType);
        UpdateReturnCallBanner();
        StageScroll.ChangeView(null, 0, null, true);
        Render();
        MoveSurface(StageScroll, y: 12);
    }

    private void NavInvoked(NavigationView sender, NavigationViewItemInvokedEventArgs args)
    {
    }

    private JsonNode? SelectedRoom() => directory.List("rooms").FirstOrDefault(r => r.Str("room_id") == selected);

    private void Render()
    {
        pageGeneration++;
        Stage.Children.Clear();
        HeaderBadges.Children.Clear();
        peerStatus.Clear();
        themeChoice = null;
        var room = selectionType == "room" ? SelectedRoom() : null;
        RenderRoomVerificationNotice(room is not null && selected == call.Str("room") ? call : null);
        RoomCover.Visibility = Visible(room is not null);
        RoomKindIcon.Visibility = Visibility.Collapsed;
        RoomDescription.Visibility = RoomDetails.Visibility = Visible(room is not null && room.Str("description").Length > 0);
        RoomDetails.Visibility = Visible(room is not null);
        if (selectionType == "settings")
        {
            WorkspaceTitle.Text = T("设置", "Settings");
            WorkspaceSubtitle.Text = T("管理声音、外观、账号和这台电脑上的数据。", "Manage audio, appearance, your account and data on this PC.");
            RenderSettings();
        }
        else if (selectionType == "friends")
        {
            WorkspaceTitle.Text = T("好友", "Friends");
            WorkspaceSubtitle.Text = T("查看好友及已信任的设备。", "View your friends and their trusted devices.");
            _ = Run(() => RenderFriends(pageGeneration));
        }
        else
        {
            WorkspaceTitle.Text = room?.Str("display_name") ?? T("语音房间", "Voice rooms");
            WorkspaceSubtitle.Text = "";
            if (room is not null)
            {
                RoomDescription.Text = room.Str("description");
                RoomDescription.Visibility = Visible(RoomDescription.Text.Length > 0);
                HeaderBadges.Children.Add(StatusPill(
                    room.Bool("is_default") ? T("主房间", "Main room") : T("语音房间", "Voice room"),
                    "\uE95B", emphasized: call.Str("room") == selected));
                HeaderBadges.Children.Add(StatusPill(
                    room.Bool("password_required") ? T("需要密码", "Password required") : T("开放加入", "Open to members"),
                    room.Bool("password_required") ? "\uE72E" : "\uE716"));
                HeaderBadges.Children.Add(StatusPill(
                    T("端到端加密", "End-to-end encrypted"), "\uE8D7", emphasized: true));
                RenderRoom(room);
            }
            else if (directory is null && !directoryStale)
                Stage.Children.Add(Line(Text(T("正在读取房间…", "Loading rooms…")), new ProgressRing { IsActive = true, Width = 20, Height = 20 }));
            else if (directoryStale)
                Stage.Children.Add(EmptyState(T("暂时无法加载房间", "Rooms couldn’t be loaded"),
                    T("连接恢复后会自动更新房间列表。", "The room list will update when the connection resumes."), IconTile("\uF384")));
            else
                Stage.Children.Add(EmptyState(T("暂未找到房间", "No rooms available"),
                    T("可加入的房间会显示在这里。", "Available rooms will appear here."), IconTile("\uE95B")));
        }
        HeaderContext.Visibility = Visible(WorkspaceSubtitle.Text.Length > 0);
        HeaderBadges.Visibility = Visible(HeaderBadges.Children.Count > 0);
        FitHeader();
        RenderDock();
        LayoutChat();
    }

    private void RenderVerification(JsonObject verification)
    {
        var peer = verification.Str("Peer"); var id = verification.Str("ID"); var step = verification.Str("Step");
        Task Verify(string action) => Rpc("verify", new { action, peer, id });
        var title = step switch
        {
            "sent" => L("等待朋友接受邀请"),
            "incoming" => L("朋友邀请你核验设备"),
            "accepted" => L("正在生成安全码"),
            "compare" => L("一起核对这三组数字"),
            "confirmed" => L("你已确认，等待朋友"),
            "completed" => L("设备互认完成"),
            "trustPending" => L("设备信任尚未同步"),
            "mismatch" => L("安全码不一致，已停止核验"),
            "timedOut" => L("核验等待超时"),
            "peerBusy" => T("对方正忙", "Participant busy"),
            "peerCancelled" => L("朋友已取消这次核验"),
            "roomChanged" => L("房间成员已变化"),
            "cancelled" => T("已取消设备互认", "Device verification cancelled"),
            _ => L("这次核验未完成")
        };
        var content = Stack(Line(Stack(Heading(title, 18), Secondary(verification.Str("Name"))), IconTile("\uE8D7")));
        if (step is "sent" or "incoming" or "accepted" or "compare" or "confirmed")
        {
            var number = step == "compare" ? 2 : step == "confirmed" ? 3 : 1;
            var stage = number == 1 ? L("准备核验") : number == 2 ? L("比较安全码") : L("双方确认");
            var caption = T($"第 {number} 步，共 3 步 · {stage}", $"Step {number} of 3 · {stage}");
            var progress = new ProgressBar { Minimum = 0, Maximum = 3, Value = number };
            AutomationProperties.SetName(progress, caption);
            content.Children.Add(Stack(Secondary(caption), progress));
        }
        var actions = Row();
        if (step == "incoming")
        {
            content.Children.Add(Text(L("先确认你正在与本人联系，再接受邀请。接受邀请不会立即建立信任。")));
            actions.Children.Add(ActionButton(T("接受并显示安全码", "Accept and show code"), () => Verify("accept"), true));
        }
        else if (step is "compare" or "confirmed")
        {
            content.Children.Add(SecurityCode(verification, "Decimals"));
            content.Children.Add(Text(L("请当面或通过另一条已认证的渠道核对全部三组数字。不要通过本房间或未经核验的聊天核对。")));
            if (step == "compare")
            {
                actions.Children.Add(ActionButton(T("三组数字全部一致", "All three groups match"), () => Verify("confirm"), true));
                actions.Children.Add(ActionButton(T("数字不一致", "Numbers differ"), () => Verify("mismatch")));
            }
            else content.Children.Add(Text(L("请让朋友也点击「三组数字全部一致」。双方都确认后，才会保存设备信任。")));
        }
        else content.Children.Add(Text(step switch
        {
            "completed" => L("你已信任朋友的当前设备。以后使用同一台设备相聚时，可复用这份信任。"),
            "trustPending" => L("安全码已由双方确认，但信任记录尚未同步。请保持联网后重试同步，无需再次比较数字。"),
            "timedOut" => L("对方可能暂时离开或网络不稳定。这次核验已结束，联系上对方后可以重新开始。"),
            "peerBusy" => T("对方正在核验设备，请稍后重新邀请。", "This participant is verifying a device. Try inviting them again later."),
            "peerCancelled" => L("这次核验没有建立新的设备信任。可以先联系对方，准备好后再试一次。"),
            "cancelled" => L("这次核验已取消，没有建立新的设备信任。准备好后可以重新开始。"),
            "mismatch" => L("这次核验没有建立新的设备信任。请先通过可信渠道确认联系的是本人，再重新核验。"),
            "roomChanged" => L("为确保核验的是当前参与的设备，这次核验已结束。请确认对方仍在房间后重新开始。"),
            "failed" => L("核验遇到了问题，没有建立新的设备信任。请检查网络与对方的在线状态后重试。"),
            "sent" => L("邀请已准备好。请提醒对方打开 Chirp，接受设备互认邀请；安全码会自动出现。"),
            _ => L("双方正在交换核验信息，请保持 Chirp 打开，稍候片刻。")
        }));
        if (step == "trustPending") actions.Children.Add(ActionButton(T("重试同步", "Retry sync"), () => Verify("retryTrust"), true));
        if (step == "peerBusy" && call.Bool("canRetryVerification"))
            actions.Children.Add(ActionButton(T("重新邀请", "Invite again"), () => Verify("retry"), true));
        else if (call.Bool("canRetryVerification"))
            actions.Children.Add(ActionButton(L("重新准备核验"), () => MemberInfo(peer, id), true));
        else if (call.List("peers").Any(p => p.Str("id") == peer))
            actions.Children.Add(ActionButton(L("账号与设备详情"), () => MemberInfo(peer)));
        if (step is "sent" or "incoming" or "accepted" or "compare" or "confirmed")
            actions.Children.Add(ActionButton(T("取消核验", "Cancel verification"), () => Verify("cancel")));
        else actions.Children.Add(ActionButton(L("返回房间"), () => Verify("dismiss")));
        content.Children.Add(actions);
        Stage.Children.Add(Card(content));
    }

    private FrameworkElement SecurityCode(JsonNode? data, string key)
    {
        var groups = Row();
        var number = 0;
        foreach (var value in data.List(key))
        {
            var digits = value?.GetValue<int>().ToString("0000", System.Globalization.CultureInfo.InvariantCulture) ?? "";
            var position = ++number;
            var caption = SecurityCodeGroupLabel(position);
            var code = Text(digits, 24, "ChirpHeading");
            code.FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Cascadia Mono, Consolas");
            code.HorizontalAlignment = HorizontalAlignment.Center;
            var sep = Secondary(caption, 12);
            sep.HorizontalAlignment = HorizontalAlignment.Center;
            var block = Stack(sep, code);
            block.Spacing = 2;
            groups.Children.Add(new Border
            {
                Style = Design("ChirpInset"),
                BorderBrush = ThemeBrush("EdgeBrush"),
                BorderThickness = new Thickness(1),
                MinWidth = 88,
                Padding = new Thickness(14, 8, 14, 8),
                Child = block
            });
        }
        return groups;
    }

    private string PeerIdentityStatus(JsonNode? peer) => peer.Bool("self") ? L("当前设备") :
        peer.Bool("trusted") ? T("已核验的设备", "Verified device") : T("设备待核验", "Unverified device");

    private void ShowMemberFlyout(FrameworkElement anchor, string id)
    {
        var p = call.List("peers").FirstOrDefault(x => x.Str("id") == id);
        if (p is null) return;
        var self = p.Bool("self");
        var entry = ownEntry;
        string? retryID = null;
        if (call?["verification"] is JsonObject current && current.Str("Step") == "peerBusy" && current.Str("Peer") == id)
            retryID = current.Str("ID");
        bool Current() => ownEntry == entry && call.List("peers").Any(x =>
            x.Str("id") == id && x.Str("key") == p.Str("key") && x.Str("root") == p.Str("root"));
        bool CanStart() => Current() && CanInvitePeer(id, retryID);

        var nameText = Text(DisplayName(id, p.Str("name")), 16, "ChirpHeading");
        nameText.MaxLines = 2;
        nameText.TextTrimming = TextTrimming.CharacterEllipsis;
        var relationText = Secondary("", 12);
        var badgeHost = new ContentPresenter();
        var headerCopy = Stack(nameText, relationText, badgeHost);
        headerCopy.Spacing = 3;
        var header = Line(headerCopy, ProfilePicture(id, 48, DisplayName(id, p.Str("name"))));

        var audioStatus = MemberAudioIndicators(showLabels: true);
        var body = new StackPanel { Width = 296, Spacing = 12 };
        body.Children.Add(header);
        body.Children.Add(new Border { Style = Design("ChirpDivider") });
        body.Children.Add(audioStatus.View);

        var flyout = new Flyout { Content = body };
        Slider? volume = null;
        Button? muteBtn = null;
        Button? verifyBtn = null;
        Button? addFriendBtn = null;
        StackPanel? soundPanel = null;

        if (!self)
        {
            volume = VolumeSlider(T("成员音量", "Participant volume"), audio.PeerVolume(id), v =>
            {
                if (Current() && v != audio.PeerVolume(id)) { audio.SetPeerVolume(id, v); LogUI("memberVolume"); }
            }, "%");
            var unmuted = volume.Value > 0 ? volume.Value : 100;
            muteBtn = ActionButton("", () =>
            {
                if (volume.Value == 0) volume.Value = unmuted;
                else { unmuted = volume.Value; volume.Value = 0; }
                return Task.CompletedTask;
            });
            muteBtn.MinHeight = 32;
            muteBtn.Padding = new Thickness(10, 4, 10, 4);
            var resetBtn = ActionButton(T("恢复 100%", "Reset 100%"), () => { volume.Value = 100; return Task.CompletedTask; });
            resetBtn.MinHeight = 32;
            resetBtn.Padding = new Thickness(10, 4, 10, 4);
            soundPanel = Stack(volume, Secondary(T("只影响你听到的声音", "Only affects what you hear"), 12), Row(muteBtn, resetBtn));
            soundPanel.Spacing = 6;
            body.Children.Add(new Border { Style = Design("ChirpInset"), Padding = new Thickness(12, 10, 12, 10), Child = soundPanel });

            verifyBtn = ActionButton(p.Bool("trusted") ? T("重新核验设备", "Verify again") : T("验证身份", "Verify identity"), async () =>
            {
                if (!CanStart()) return;
                flyout.Hide();
                await Rpc("verify", new { action = retryID is null ? "start" : "retry", peer = id, id = retryID });
            }, primary: !p.Bool("trusted"), glyph: "\uE8D7");
            verifyBtn.HorizontalAlignment = HorizontalAlignment.Stretch;

            addFriendBtn = ActionButton(T("添加好友", "Add friend"), async () =>
            {
                if (!Current()) return;
                await Rpc("friend", new { peer = id });
                await RefreshFriendNames();
                Show(() => T("已加入好友", "Friend added"), InfoBarSeverity.Success);
            }, glyph: "\uE8FA");
            addFriendBtn.HorizontalAlignment = HorizontalAlignment.Stretch;
            body.Children.Add(Stack(verifyBtn, addFriendBtn));
        }

        var detailsBtn = ActionButton(T("指纹与连接诊断…", "Fingerprints & diagnostics…"), async () =>
        {
            flyout.Hide();
            await MemberInfo(id, retryID);
        }, glyph: "\uE946");
        detailsBtn.HorizontalAlignment = HorizontalAlignment.Stretch;
        body.Children.Add(detailsBtn);

        void SetMuteLabel()
        {
            if (muteBtn is not null && volume is not null)
                muteBtn.Content = volume.Value == 0 ? T("恢复收听", "Unmute locally") : T("本机静音", "Mute locally");
        }
        if (volume is not null) volume.ValueChanged += (_, _) => SetMuteLabel();

        void RefreshFlyout()
        {
            var peer = ownEntry == entry ? call.List("peers").FirstOrDefault(x => x.Str("id") == id) : null;
            if (peer is null) { flyout.Hide(); return; }
            nameText.Text = DisplayName(id, peer.Str("name"));
            relationText.Text = peer.Bool("self") ? T("你的账号", "Your account") : peer.Str("friendName").Length > 0 ? L("你的好友") : L("房间成员");
            var trusted = peer.Bool("self") || peer.Bool("trusted");
            badgeHost.Content = StatusPill(PeerIdentityStatus(peer), trusted ? "\uE8D7" : "\uE7BA", emphasized: trusted);
            audioStatus.Update(peer);
            if (verifyBtn is not null) verifyBtn.IsEnabled = CanStart();
            if (addFriendBtn is not null) addFriendBtn.Visibility = Visible(peer.Str("friendName").Length == 0);
            if (volume is not null) volume.Value = audio.PeerVolume(id);
            SetMuteLabel();
        }

        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) => RefreshFlyout();
        ScreenLog? logSpan = null;
        flyout.Opened += (_, _) => { logSpan = LogScreen("memberInfo"); RefreshFlyout(); timer.Start(); };
        flyout.Closed += (_, _) => { timer.Stop(); logSpan?.Dispose(); logSpan = null; };
        RefreshFlyout();
        flyout.ShowAt(anchor);
    }

    private async Task MemberInfo(string id, string? retryID = null)
    {
        using var screen = LogScreen("memberInfo");
        var p = call.List("peers").FirstOrDefault(x => x.Str("id") == id); if (p is null) return;
        var badgeHost = new ContentPresenter();
        var friendStatus = Secondary("", 13);
        var audioStatus = MemberAudioIndicators(showLabels: true);
        var keys = new Expander
        {
            Header = T("身份指纹", "Identity fingerprints"),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = Stack(
                FingerprintBox(DesktopText.Fingerprint(p.Str("key")), T("设备指纹", "Device fingerprint")),
                FingerprintBox(DesktopText.Fingerprint(p.Str("root")), T("账号指纹", "Account fingerprint")))
        };
        var diagnosticsHost = new StackPanel { Spacing = 8 };
        var rows = Stack(
            audioStatus.View,
            FingerprintBox(id.Split('.')[0], T("成员账号", "Account ID")),
            keys,
            new Expander
            {
                Header = T("连接诊断", "Connection diagnostics"),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Content = Stack(Secondary(L("这些信息来自本机接收侧观测。"), 12), diagnosticsHost, Secondary(L("静音时事件可能不更新，不代表音频连接中断。"), 12))
            });
        var entry = ownEntry;
        bool Current() => ownEntry == entry && call.List("peers").Any(x =>
            x.Str("id") == id && x.Str("key") == p.Str("key") && x.Str("root") == p.Str("root"));
        if (retryID is null && call?["verification"] is JsonObject current &&
            current.Str("Step") == "peerBusy" && current.Str("Peer") == id)
            retryID = current.Str("ID");
        bool CanStart() => Current() && CanInvitePeer(id, retryID);
        var volume = VolumeSlider(T("成员音量", "Participant volume"), audio.PeerVolume(id), v => { if (Current() && v != audio.PeerVolume(id)) { audio.SetPeerVolume(id, v); LogUI("memberVolume"); } }, "%");
        var unmuted = volume.Value > 0 ? volume.Value : 100;
        var mute = ActionButton("", () =>
        {
            if (volume.Value == 0) volume.Value = unmuted;
            else { unmuted = volume.Value; volume.Value = 0; }
            return Task.CompletedTask;
        });
        var sound = Card(volume, Secondary(T("只影响你听到的声音", "Only affects what you hear"), 12), Row(mute,
            ActionButton(T("恢复默认音量", "Reset volume"), () => { volume.Value = 100; return Task.CompletedTask; })));
        if (!p.Bool("self")) rows.Children.Insert(1, sound);
        var headerCopy = Stack(friendStatus, badgeHost);
        headerCopy.Spacing = 4;
        rows.Children.Insert(0, Line(headerCopy, ProfilePicture(id, 56, DisplayName(id, p.Str("name")))));
        Button? addFriend = null;
        if (!p.Bool("self"))
        {
            addFriend = ActionButton(T("添加好友", "Add friend"), async () =>
            {
                if (!Current()) return;
                await Rpc("friend", new { peer = id });
                await RefreshFriendNames();
                Show(() => T("已加入好友", "Friend added"), InfoBarSeverity.Success);
            }, glyph: "\uE8FA");
            var friendBlock = Stack(Secondary(L("添加好友是单向操作，不代表已核验设备。"), 12), addFriend);
            rows.Children.Add(friendBlock);
        }
        var box = Dialogs.Box(XamlRoot, DisplayName(id, p.Str("name")), new ScrollViewer { Content = rows, MaxHeight = 460 }, T("关闭", "Close"), defaultPrimary: false);
        if (!p.Bool("self"))
            box.PrimaryButtonText = p.Bool("trusted") ? T("重新核验", "Verify again") : T("验证身份", "Verify identity");
        void SetMuteLabel() => mute.Content = volume.Value == 0 ? T("恢复收听", "Unmute locally") : T("本机静音", "Mute locally");
        volume.ValueChanged += (_, _) => SetMuteLabel();
        void Update()
        {
            var peer = ownEntry == entry ? call.List("peers").FirstOrDefault(x => x.Str("id") == id) : null;
            box.IsPrimaryButtonEnabled = CanStart();
            friendStatus.Text = peer is null ? T("成员已离房", "Participant left the room")
                : peer.Bool("self") ? T("你的账号", "Your account") : peer.Str("friendName").Length > 0 ? L("你的好友") : L("房间成员");
            if (addFriend is not null) addFriend.Visibility = Visible(peer is not null && peer.Str("friendName").Length == 0);
            sound.Visibility = Visible(peer is not null);
            var trusted = peer is not null && (peer.Bool("self") || peer.Bool("trusted"));
            badgeHost.Content = peer is null
                ? StatusPill(T("成员已离房", "Participant left the room"))
                : StatusPill(PeerIdentityStatus(peer), trusted ? "\uE8D7" : "\uE7BA", emphasized: trusted);
            audioStatus.View.Visibility = Visible(peer is not null);
            if (peer is null) return;
            audioStatus.Update(peer);
            box.Title = DisplayName(id, peer.Str("name"));
            RenderTrackDiagnostics(diagnosticsHost, peer);
            volume.Value = audio.PeerVolume(id);
            SetMuteLabel();
        }
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) }; timer.Tick += (_, _) => Update();
        Update(); timer.Start();
        try
        {
            if (await box.ShowAsync() == ContentDialogResult.Primary && CanStart())
                await Rpc("verify", new { action = retryID is null ? "start" : "retry", peer = id, id = retryID });
        }
        finally { timer.Stop(); }
    }
    private string DisplayName(string entry, string fallback)
    {
        var id = entry.Split('.')[0];
        var peer = call.List("peers").FirstOrDefault(p => p.Str("id") == entry);
        if (peer.Str("friendName") is { Length: > 0 } boundName) return boundName;
        var profile = profiles.Profile(id);
        if (profile.Str("display_name") is { Length: > 0 } name) return name;
        return fallback.Length > 0 ? fallback : id.Length > 0 ? id : L("房间成员");
    }
    private async Task Join(JsonNode room)
    {
        if (joinProgress is not null || feedbackState.Maintenance) return;
        var login = member;
        var id = room.Str("room_id");
        var name = room.Str("display_name");
        JoinProgress? attempt = null;
        if (room.Bool("password_required"))
        {
            var input = new PasswordBox { Header = T("房间密码", "Room password") };
            var feedback = new InfoBar { IsClosable = false };
            var hint = call is null ? T("输入房间密码，加入时麦克风会保持静音。", "Enter the room password. Your microphone starts muted.") :
                T("输入密码即可加入。验证通过前，你会留在当前通话中。", "Enter the password to join. You will stay in your current call until verification succeeds.");
            using var screen = LogScreen("joinPrompt");
            var dialog = Dialogs.Box(XamlRoot, name, Stack(Text(hint), input, feedback), T("取消", "Cancel"), T("验证并加入", "Verify and join"));
            var dismissed = false;
            var handedOff = false;
            void SetFeedback(string message, InfoBarSeverity severity)
            {
                feedback.Severity = severity;
                feedback.Message = message;
                feedback.IsOpen = true;
            }
            void Progress(string text, bool ask)
            {
                if (dismissed || handedOff) return;
                if (!ask) { SetFeedback(text, InfoBarSeverity.Informational); return; }
                // The password has passed preflight. Release the dialog slot
                // without cancelling the request or asking for the password again.
                handedOff = true;
                dialog.Hide();
            }
            dialog.PrimaryButtonClick += async (_, click) =>
            {
                click.Cancel = true;
                if (dismissed || handedOff || !dialog.IsPrimaryButtonEnabled) return;
                if (System.Text.Encoding.UTF8.GetByteCount(input.Password) > 512)
                {
                    SetFeedback(T("房间密码不能超过 512 字节。", "The room password must be at most 512 bytes."), InfoBarSeverity.Error);
                    return;
                }
                dialog.IsPrimaryButtonEnabled = input.IsEnabled = false;
                passwordProgress = Progress;
                try { if (await Submit(input.Password) && !dismissed && !handedOff) dialog.Hide(); }
                catch (Exception ex)
                {
                    if (handedOff) ReportError(ex);
                    else if (!dismissed) SetFeedback(ErrorText(ex), InfoBarSeverity.Error);
                }
                finally
                {
                    if (passwordProgress == Progress) passwordProgress = null;
                    if (!dismissed && !handedOff)
                    {
                        dialog.IsPrimaryButtonEnabled = input.IsEnabled = true;
                        input.Focus(FocusState.Programmatic);
                    }
                }
            };
            dialog.Closing += (_, _) =>
            {
                dismissed = true;
                if (!handedOff && attempt is not null && joinProgress == attempt)
                    _ = Run(CancelJoin);
            };
            try { await dialog.ShowAsync(); }
            finally
            {
                input.Password = "";
                if (passwordProgress == Progress) passwordProgress = null;
                if (attempt is not null && joinProgress == attempt) RenderJoinProgress();
            }
            return;
        }
        try { await Submit(""); }
        catch (Exception ex) { ReportError(ex); }

        void ReportError(Exception ex)
        {
            // The confirmation may still be closing when the engine rejects the request.
            if (!closed && ReferenceEquals(login, member)) Show(() => ErrorText(ex), InfoBarSeverity.Error, Notice);
        }

        async Task<bool> Submit(string password)
        {
            if (member is null || !ReferenceEquals(login, member) || joinProgress is not null) return false;
            if (feedbackState.Maintenance) throw new IOException("MAINTENANCE_ACTIVE");
            var key = Guid.NewGuid().ToString("D");
            var current = attempt = joinProgress = new JoinProgress(key, id, name);
            bool Current() => joinProgress == current && !current.Cancelling && ReferenceEquals(login, member);
            try
            {
                audio.CancelTest();
                RedrawRooms();
                await Rpc("join", new { id, password, key, askFallback = true });
                if (!Current()) return false;
                var joined = await Rpc("room");
                if (!Current()) return false;
                ApplyCall(joined);
                return true;
            }
            catch (ProtocolException e) when (e.Message == "JOIN_CANCELLED") { return false; }
            catch when (!Current()) { return false; }
            catch (Exception ex) { RefreshAfterRejection(ex.Message); throw; }
            finally
            {
                attempt = null;
                if (joinProgress == current && !current.Cancelling) FinishJoin();
            }
        }
    }
    private async Task CancelJoin()
    {
        if (joinProgress is not { Cancelling: false } current) return;
        current.Cancel();
        RenderJoinProgress();
        try { await Rpc("cancelJoin", new { key = current.Key }); }
        finally { if (joinProgress == current) FinishJoin(); }
    }
    private void RedrawRooms()
    {
        BuildNav();
        if (selectionType == "room") Render();
        else RenderDock();
    }
    private async Task Leave() { audio.Reset(); await Rpc("leave"); }
    private async Task Mute()
    {
        if (changingMicrophone || ownEntry == "") return;
        var enable = call.Bool("muted");
        captureFailedEntry = "";
        var entry = ownEntry;
        JsonNode? next = null;
        changingMicrophone = true;
        try
        {
            if (!enable) audio.StopCapture();
            await Rpc("mute", new { entry, group = call.Str("group"), enabled = !enable });
            if (ownEntry == entry) next = await Rpc("room");
        }
        finally { changingMicrophone = false; }
        ApplyCall(next);
    }
    private async Task RoomInfo()
    {
        using var screen = LogScreen("roomInfo");
        var room = SelectedRoom();
        if (room is null) return;
        var id = selected;
        var entry = ownEntry;
        var inRoom = call.Str("room") == id && entry.Length > 0;
        var rules = Stack(
            Line(Text(room.Bool("password_required") ? T("入房需要密码", "A password is required to join") : T("已登录成员可以入房", "Signed-in members can join")),
                Glyph(room.Bool("password_required") ? "\uE72E" : "\uE716", 14)),
            Line(Text(T("人数不限", "No participant limit")), Glyph("\uE95B", 14)),
            Line(Text(T("入房麦克风默认静音", "Microphones are muted on entry")), Glyph("\uEC54", 14)),
            Line(Text(T("成员互相验证设备后，才能收发语音、聊天和附件。", "Participants verify each other’s devices before sharing voice, messages or files.")), Glyph("\uE8D7", 14)));
        if (inRoom) rules.Children.Add(StatusPill("MLS · Chirp V5", "\uE8D7", emphasized: true));
        var progressHost = new StackPanel { Spacing = 8 };
        var description = CopyText(RoomDescription.Text);
        description.Visibility = Visible(RoomDescription.Text.Length > 0);
        var rulesExpander = new Expander
        {
            Header = T("房间规则与协议", "Room rules and protocol"),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = rules
        };
        FrameworkElement details = inRoom ? Stack(progressHost, rulesExpander) : Card(rules);
        var content = new ScrollViewer { Content = Stack(description, details), MaxHeight = 460 };
        void Update()
        {
            progressHost.Children.Clear();
            var now = AudioService.Now;
            var observed = call.Num("informationObservedAt");
            var info = call?["information"];
            if (ownEntry != entry || call.Str("room") != id)
            { progressHost.Children.Add(StatusPill(T("已离开房间", "You have left this room"))); return; }
            if (call.Str("status") == "verify")
            { progressHost.Children.Add(Card(Text(T("等待设备互认；完成后建立安全连接并安排换钥。", "Waiting for device verification before establishing the connection and scheduling key rotation.")))); return; }
            if (info is null)
            { progressHost.Children.Add(StatusPill(T("房间安全状态待同步", "Waiting for room security information"))); return; }
            var fresh = !call.Bool("informationUnavailable") && RoomClock.Fresh(observed, now);
            string At(string key) => info.Num(key) is > 0 and <= 253402300799999 ? DateTimeOffset.FromUnixTimeMilliseconds(info.Num(key)).ToLocalTime().ToString("G", DisplayCulture) : L("尚未建立");
            var seconds = RoomClock.Remaining(observed, now, info.Num("server_time_ms"), info.Num("next_rotation_at_ms"));
            var rotation = info.Str("rotation_phase");
            var phase = rotation switch {
                "collecting" or "welcoming" => T("正在准备新密钥", "Preparing new keys"),
                "confirming" or "ready" => T("等待全员确认", "Waiting for confirmation"),
                "switching" => T("正在切换与确认", "Switching keys"),
                _ => info.Num("established_at_ms") > 0 ? T("本轮已完成", "Complete") : T("等待建立安全连接", "Establishing secure connection") };
            var reason = info.Str("update_reason") switch {
                "initial_connection" => T("首次建立连接", "Initial connection"), "members_changed" => T("房间成员变化", "Membership changed"),
                "scheduled_rotation" => T("例行换钥", "Scheduled rotation"), _ => T("重新建立连接", "Connection recovery") };
            var pending = T("等待同步", "Waiting for synchronization");
            var next = !fresh ? pending : rotation == "switching" ? T("等待全员完成", "Waiting for all devices")
                : seconds switch { null => L("尚未安排"), 0 => L("正在更新"), _ => At("next_rotation_at_ms") + T($"（约 {seconds} 秒后）", $" (in about {seconds} s)") };
            var epoch = info["key_epoch"]?.GetValue<ulong>() ?? 0;
            progressHost.Children.Add(StatusPill(
                fresh ? T("已同步当前房间状态", "Current room state synchronized") : T("房间状态暂时无法同步", "Room state is temporarily unavailable"),
                fresh ? "\uE73E" : "\uE7BA", emphasized: fresh));
            var kv = new List<(string Label, string Value)>
            {
                (T("密钥轮次", "Key round"), fresh ? (epoch + 1).ToString() : pending),
                (T("本次安全连接建立", "Connection established"), At("established_at_ms")),
                (T("上次确认的换钥", "Last confirmed rotation"), At("last_rotation_at_ms")),
                (T("下次计划换钥", "Next planned rotation"), next),
                (T("换钥阶段", "Rotation phase"), fresh ? phase : pending),
                (T("最近更新原因", "Last update reason"), reason),
                (L("例行计划间隔"), T($"{info.Num("rotation_interval_ms") / 1000} 秒", $"{info.Num("rotation_interval_ms") / 1000} s"))
            };
            if (fresh && rotation.Length > 0)
            {
                kv.Add((T("已确认设备", "Confirmed devices"), $"{info.Num("confirmed_members")} / {info.Num("member_count")}"));
                kv.Add((T("已切换设备", "Switched devices"), $"{info.Num("activated_members")} / {info.Num("member_count")}"));
            }
            progressHost.Children.Add(KeyValueGroup(kv));
        }
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        timer.Tick += (_, _) => Update();
        if (inRoom) { Update(); timer.Start(); }
        var subscription = RoomDescription.RegisterPropertyChangedCallback(TextBlock.TextProperty, (_, _) =>
        {
            if (selected == id)
            {
                description.Text = RoomDescription.Text;
                description.Visibility = Visible(RoomDescription.Text.Length > 0);
            }
        });
        try { await Dialogs.Box(XamlRoot, room.Str("display_name"), content, T("关闭", "Close")).ShowAsync(); }
        finally
        {
            RoomDescription.UnregisterPropertyChangedCallback(TextBlock.TextProperty, subscription);
            timer.Stop();
        }
    }
    private void RenderTrackDiagnostics(StackPanel host, JsonNode? peer)
    {
        host.Children.Clear();
        var diagnostic = peer?["diagnostic"];
        var tracks = diagnostic.List("tracks");
        host.Children.Add(KeyValueGroup([(T("已解密的语音包", "Decrypted packets"), peer.Num("packets").ToString())]));
        if (tracks.Count == 0) host.Children.Add(KeyValueGroup(TrackRows(diagnostic)));
        for (var index = 0; index < tracks.Count; index++)
            host.Children.Add(KeyValueGroup(TrackRows(tracks[index]), tracks.Count > 1 ? T($"音轨 {index + 1}", $"Track {index + 1}") : null));
    }

    private string TrackEncryption(JsonNode? track) => track.Str("encryption") switch
    {
        "verified" => T("解密正常", "Verified"),
        "missingKey" => T("缺少密钥", "Missing key"),
        "decryptionFailed" => T("解密失败", "Decryption failed"),
        "waiting" => T("等待已加密数据包", "Waiting for encrypted packets"),
        _ => T("暂无音轨", "No audio track")
    };

    private List<(string Label, string Value)> TrackRows(JsonNode? track)
    {
        string Count(string key) => track?[key]?.ToString() is { Length: > 0 } n ? n : "—";
        var rows = new List<(string Label, string Value)>
        {
            (T("订阅", "Subscription"), track.Bool("subscriptionFailed") ? T("失败", "Failed") : track.Bool("subscribed") ? T("已订阅", "Subscribed") : T("未订阅", "Unsubscribed")),
            (T("加密状态", "Encryption"), TrackEncryption(track)),
            (T("接收包数", "Packets received"), Count("packetsReceived")),
            (T("丢包数", "Packets lost"), Count("packetsLost")),
            (T("抖动", "Jitter"), DesktopText.Milliseconds(track?["jitterMs"], DisplayCulture)),
            (T("往返时间", "Round-trip time"), DesktopText.Milliseconds(track?["roundTripMs"], DisplayCulture)),
            (T("连接质量", "Connection quality"), track.Str("quality") switch
            {
                "excellent" => L("网络良好"), "good" => L("网络正常"),
                "poor" => L("网络较差"), "lost" => L("网络连接丢失"), _ => L("网络状态待确认")
            })
        };
        if (track.Bool("muted")) rows.Insert(1, (T("音轨", "Track"), T("静音", "Muted")));
        if (track?["lastDecryptionEventAgeMs"] is not null)
        {
            var seconds = Math.Clamp(track.Num("lastDecryptionEventAgeMs") / 1000, 0, 86_400);
            rows.Add((T("最近成功解密", "Last decryption"), T($"{seconds} 秒前", seconds == 1 ? "1 s ago" : $"{seconds} s ago")));
        }
        return rows;
    }
    private void OnNotification(string kind, JsonNode? data)
    {
        if (kind == "mediaLease")
        {
            var entry = data.Str("entry"); var group = data.Str("group"); var deadline = data.Num("deadline");
            if (!routeSuspended && audio.Renew(entry, group, deadline, data.Num("revision"), data.Str("previousGroup")) && deadline <= AudioService.Now)
                DispatcherQueue.TryEnqueue(() => { if (ownEntry == entry && !audio.Permitted(entry, call.Str("group"))) audio.StopCapture(); });
            return;
        }
        if (kind == "audio")
        {
            try { audio.Play(data.Str("entry"), data.Str("group"), data.Str("sender"), Convert.FromBase64String(data.Str("packet")), data.Num("deadline")); }
            catch (Exception ex) { DispatcherQueue.TryEnqueue(() => ShowError(ex)); }
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (closed) return;
            switch (kind)
            {
                case "directoryChanged": if (directoryActive && directoryWatch == data.Str("watch")) _ = Run(Refresh); break;
                case "directoryStale": if (directoryActive && directoryWatch == data.Str("watch")) MarkDirectoryStale(); break;
                case "joinProgress":
                    if (joinProgress?.Update(data) == true) RenderJoinProgress();
                    break;
                case "deliveries": ApplyDeliveries(data); break;
                case "room": ApplyCall(data); break;
                case "joined":
                    ClearCall(); ownEntry = data.Str("identity"); audio.BeginEntry(ownEntry); ApplyAttachmentScope(data);
                    RefreshDiagnostics();
                    _ = Run(PublishListening);
                    break;
                case "left": ClearCall(); RefreshDiagnostics(); RedrawRooms(); break;
                case "authorizationError":
                case "roomError": ShowError(data?.ToString() ?? ""); break;
                case "chat":
                    if (data.Str("entry") != ownEntry || (data?["file"] is not null && !AttachmentCurrent(data))) break;
                    var sender = data.Str("sender");
                    if (sender == ownEntry && data?["file"] is null) break;
                    var name = sender == ownEntry ? T("你", "You") : DisplayName(sender, call.List("peers").FirstOrDefault(p => p.Str("id") == sender).Str("name"));
                    transcript.Receive(name, data.Str("text"), data?["file"], mine: sender == ownEntry, senderId: sender);
                    if (data.Str("thumbnail") is { Length: > 0 } thumb && data?["file"] is { } item) _ = LoadThumbnail(item.Str("id"), thumb, data.Str("entry"), data.Str("revision"));
                    DrawMessages(followLocal: sender == ownEntry); break;
                case "attachmentError":
                    if (AttachmentCurrent(data)) ShowError(data.Str("error"));
                    break;
                case "transfer":
                    ApplyTransfer(data); break;
                case "cacheCleared":
                    if (data.Str("entry") == ownEntry && (attachmentRevision == data.Str("previous") || clearingRevision == data.Str("previous")))
                    {
                        RetireAttachments(data.Str("previous"));
                        attachmentRevision = data.Str("revision");
                        clearingRevision = "";
                        DrawMessages();
                    }
                    break;
                case "signedOut":
                    SignedOut(reason: data?.ToString() ?? "UNAUTHORIZED");
                    break;
                case "stopped":
                    if (App.Exiting) break;
                    SignedOut(restore: false, reason: data?.ToString() ?? "PROTOCOL_STOPPED");
                    break;
            }
        });
    }
    private void ApplyCall(JsonNode? next)
    {
        if (next is null || ownEntry.Length == 0 || next.Str("entry") != ownEntry) return;
        if ((!next.Bool("ready") || routeSuspended) && transcript.Pending is { } pending) FinishSend(pending, false);
        call = next;
        KeepRoomOutput();
        ApplyAttachmentScope(next);
        var ready = !routeSuspended && next.Bool("ready") && next.Num("deadline") > AudioService.Now;
        var currentMedia = !routeSuspended && audio.Renew(ownEntry, ready ? next.Str("group") : "", ready ? next.Num("deadline") : 0, next.Num("leaseRevision"), next.Str("previousGroup"));
        if (currentMedia && !ready && transcript.Pending is { } sending) FinishSend(sending, false);
        if (ready && audio.Permitted(ownEntry, next.Str("group")))
        {
            transcript.Activate();
            foreach (var joined in presence.Confirm(next.List("peers").Select(p => p.Str("id")), ownEntry)) Sound(joined);
        }
        else if (next.Str("status") is "reconnecting" or "MEDIA_DISCONNECTED") { StopCues(); presence.Resynchronize(); }
        if (currentMedia && (!ready || next.Bool("muted"))) audio.StopCapture();
        else if (currentMedia && ready && !next.Bool("muted") && !audio.Capturing(next.Str("group")) && !changingMicrophone && captureFailedEntry != ownEntry)
        {
            try { audio.StartCapture(next.Str("group")); }
            catch (Exception e) { CaptureFailed(e.Message); }
        }
        UpdateCallView(next);
    }
    private void UpdatePeerIndicators(JsonNode? roomCall)
    {
        foreach (var peer in roomCall.List("peers"))
            if (peerStatus.TryGetValue(peer.Str("id"), out var update)) update(peer);
    }

    private void UpdateCallView(JsonNode next)
    {
        UpdatePeerIndicators(next);
        var roster = string.Join(",", next.List("peers").Select(p =>
            p.Str("id") + p.Str("name") + p.Str("friendName") + p.Bool("trusted") + p.Str("root") + p.Str("key")));
        var fingerprint = string.Join("|", next.Str("room"), next.Str("status"), next.Bool("ready"), transcript.Activated, roster,
            next?["verification"]?.ToJsonString(), next.Bool("canRetryVerification"));
        if (fingerprint == lastRoomRender)
        {
            if (lastDockMuted != next.Bool("muted") || lastDockListening != audio.Listen) RenderDock();
            return;
        }
        if (lastRoomRender.Length == 0 || lastCallCount != next.List("peers").Count)
        {
            lastCallCount = next.List("peers").Count;
            BuildNav();
        }
        lastRoomRender = fingerprint;
        if (selectionType == "room") Render();
        else RenderDock();
    }
    private async Task LoadThumbnail(string id, string base64, string entry, string revision)
    {
        try
        {
            var bytes = Convert.FromBase64String(base64);
            if (bytes.Length > 6144) return;
            Microsoft.UI.Xaml.Media.ImageSource image;
            try { image = await DecodeAttachmentForDisplay(bytes, 256); }
            finally { Array.Clear(bytes); }
            if (!AttachmentCurrent(entry, revision) || unavailableFiles.Contains(id)) return;
            thumbnails[id] = image;
            RefreshAttachment(id);
        }
        catch (Exception ex) when (ex is IOException or FormatException or ArgumentException or System.Runtime.InteropServices.COMException) { }
    }
    private void ClearChat()
    {
        transcript.Clear(); transfers.Clear(); thumbnails.Clear(); ResetAttachmentScope(); ResetDraft();
        ResetMessageViews();
        followChatEnd = true;
        ChatEmpty.Visibility = Visibility.Visible;
        lastReadSequence = 0;
        showChat = null;
        chatClosing = false;
    }
    private void ClearCall()
    {
        InvalidateDiagnostics();
        call = null; ownEntry = ""; captureFailedEntry = ""; nextPlaybackCheck = 0; presence.Reset(); StopCues(); audio.Reset(); ClearChat();
        lastRoomRender = "";
        RenderRoomVerificationNotice(null);
    }
    private void SignedOut(bool restore = true, string? reason = null)
    {
        InterruptUnlock();
        loginLock.Clear();
        onlineExpires = 0;
        onlineLogin = resumption = "";
        SetLoginDeadline(0);
        LogUI("login");
        directoryActive = false; directoryWatch = ""; directoryVisibility++;
        profiles.Reset();
        refresh.Stop(); ClearCall(); member = directory = null; connection = null; lastDirectory = ""; friends = new(); authGeneration++;
        ResetFeedback();
        Dialogs.Dismiss(XamlRoot);
        Stage.Children.Clear(); peerStatus.Clear(); Nav.MenuItems.Clear(); Nav.FooterMenuItems.Clear();
        SidebarAvatar.Content = null; SidebarName.Text = ""; RoomDock.Visibility = Visibility.Collapsed;
        ReturnCallButton.Visibility = Visibility.Collapsed;
        Owner.SetWorkspaceChrome(false);
        UpdateLoginStage();
        LoginNotice.IsOpen = Notice.IsOpen = false;
        LoginNotice.Tag = Notice.Tag = null;
        StopMotions();
        Nav.Visibility = AuthActions.Visibility = Visibility.Collapsed; LoginGrid.Visibility = Visibility.Visible;
        if (reason is not null) Show(() => ErrorText(reason), InfoBarSeverity.Error, LoginNotice);
        if (restore) _ = Run(RestoreConfirmed);
    }
    private bool CompactWorkspace => WorkspaceGrid.ActualWidth < 660;

    private void UpdateChatActivity(bool visible)
    {
        if (visible) lastReadSequence = transcript.LatestSequence;
        var unread = transcript.UnreadAfter(lastReadSequence);
        ChatUnread.Value = unread;
        ChatUnread.Visibility = Visible(unread != 0);
        AutomationProperties.SetName(ChatToggle, unread == 0 ? T("房间聊天", "Room chat") :
            T($"房间聊天，{unread} 条新消息", unread == 1 ? "Room chat, 1 new message" : $"Room chat, {unread} new messages"));
        Attach.IsEnabled = CanStartUpload;
        UpdateSendButton();
    }

    private void LayoutChat()
    {
        if (ChatPanel is null) return;
        var wasVisible = ChatPanel.Visibility == Visibility.Visible;
        var available = transcript.Activated && selectionType == "room" && call is not null && call.Str("room") == selected;
        var narrow = CompactWorkspace;
        var visible = available && (showChat ?? !narrow);
        var presented = visible || (available && chatClosing);
        ChatToggle.Visibility = Visible(available);
        syncingChatToggle = true;
        try { ChatToggle.IsChecked = visible; }
        finally { syncingChatToggle = false; }
        ChatToggleLabel.Text = T("聊天", "Chat");
        ToolTipService.SetToolTip(ChatToggle, visible ? T("收起聊天 (Ctrl+Shift+B)", "Hide chat (Ctrl+Shift+B)") :
            T("打开聊天 (Ctrl+Shift+B)", "Show chat (Ctrl+Shift+B)"));
        StageScroll.Visibility = Visible(!(presented && narrow));
        var chatWidth = Math.Clamp(WorkspaceGrid.ActualWidth * 0.37, 292, 396);
        StageWidth.Width = new GridLength(presented && narrow ? 0 : 1, GridUnitType.Star);
        ChatWidth.Width = presented ? (narrow ? new GridLength(1, GridUnitType.Star) : new GridLength(chatWidth)) : new GridLength(0);
        Grid.SetRowSpan(ChatPanel, narrow ? 1 : 2);
        ChatPanel.CornerRadius = narrow ? new CornerRadius(0) : new CornerRadius(0, 0, 7, 0);
        Grid.SetColumnSpan(RoomDock, narrow ? 2 : 1);
        RoomDock.CornerRadius = presented && !narrow ? new CornerRadius(0, 0, 0, 7) : new CornerRadius(0, 0, 7, 7);
        ChatPanel.Visibility = Visible(presented);
        if (visible && !wasVisible && followChatEnd) QueueChatEnd();
        ChatPanel.IsHitTestVisible = visible;
        ChatPanel.BorderThickness = narrow ? new Thickness(0) : new Thickness(1, 0, 0, 0);
        var shortPane = WorkspaceGrid.ActualHeight < 300;
        EmptyChatDetail.Visibility = ChatEmptyIcon.Visibility = Visible(!shortPane);
        ChatHeader.Padding = shortPane ? new Thickness(12, 8, 12, 8) : new Thickness(16, 12, 16, 10);
        ChatTitle.Visibility = Visible(!shortPane);
        ChatComposer.Padding = shortPane ? new Thickness(8) : new Thickness(12, 10, 12, 10);
        Draft.MaxHeight = shortPane ? 64 : 104;
        Draft.IsEnabled = available;
        var blocked = routeSuspended || !call.Bool("ready");
        ChatInputHint.Visibility = Visible(blocked);
        ChatInputHint.Text = routeSuspended ? T("恢复音频后可继续发送。", "Resume audio to send messages.") :
            call.Str("status") == "verify" ? T("设备互认完成后可发送消息和附件。", "Verify devices to send messages and attachments.") :
            !call.Bool("ready") ? T("安全连接建立后可继续发送。", "You can send when the secure connection is ready.") : "";
        UpdateChatActivity(visible);
    }

    private void ChatToggled(object sender, RoutedEventArgs args)
    {
        if (syncingChatToggle) return;
        showChat = ChatToggle.IsChecked == true;
        LogUI("roomChat", enabled: showChat == true);
        chatClosing = showChat == false && ChatPanel.Visibility == Visibility.Visible;
        LayoutChat();
        if (chatClosing)
            MoveSurface(ChatPanel, x: 16, leaving: true, finished: () =>
            {
                chatClosing = false;
                LayoutChat();
            });
        else if (ChatPanel.Visibility == Visibility.Visible)
            MoveSurface(ChatPanel, x: 20);
    }

    private void ChatShortcut(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (ChatToggle.Visibility != Visibility.Visible) return;
        args.Handled = true;
        ChatToggle.IsChecked = ChatToggle.IsChecked != true;
        if (ChatToggle.IsChecked == true) Draft.Focus(FocusState.Keyboard);
        else ChatToggle.Focus(FocusState.Keyboard);
    }

    private void DrawMessages(bool followLocal = false)
    {
        UpdateChatActivity(ChatToggle.IsChecked == true);
        DrawMessagesHere(followLocal);
    }
    private sealed record MessageView(FrameworkElement View, bool Grouped, Action? FinishSend = null);
    private readonly Dictionary<ChatTimeline.Message, MessageView> messageViews = new();

    private void ResetMessageViews()
    {
        Messages.Items.Clear();
        Messages.Header = Messages.Footer = null;
        messageViews.Clear();
        attachmentViews.Clear();
        restoreButtons.Clear();
    }

    private static bool SameCluster(ChatTimeline.Message? previous, ChatTimeline.Message current)
    {
        if (previous is null || previous.Mine != current.Mine) return false;
        if ((current.Time - previous.Time).Duration() > TimeSpan.FromMinutes(2)) return false;
        if (current.Mine) return true;
        return previous.SenderId.Length > 0 && current.SenderId.Length > 0
            ? previous.SenderId == current.SenderId
            : previous.Sender == current.Sender;
    }

    private MessageView MessageCard(ChatTimeline.Message row, bool grouped)
    {
        var bubbleContent = new StackPanel { Spacing = 5 };
        if (row.FileId.Length != 0)
        {
            var view = new AttachmentView(row);
            attachmentViews[row.FileId] = view;
            bubbleContent.Children.Add(view.Details);
            bubbleContent.Children.Add(view.Progress);
            bubbleContent.Children.Add(view.Caption);
            bubbleContent.Children.Add(view.DeliveryPanel);
            bubbleContent.Children.Add(view.Actions);
        }
        else
        {
            var body = Text(row.Text, 14);
            body.IsTextSelectionEnabled = true;
            bubbleContent.Children.Add(body);
        }

        var bubble = new Border
        {
            Style = Design(row.Mine ? "ChirpOwnMessage" : "ChirpMessage"),
            CornerRadius = row.Mine
                ? (grouped ? new CornerRadius(8, 6, 8, 8) : new CornerRadius(8, 2, 8, 8))
                : (grouped ? new CornerRadius(6, 8, 8, 8) : new CornerRadius(2, 8, 8, 8)),
            Child = bubbleContent
        };

        var timeText = row.Time.ToLocalTime().ToString("t", DisplayCulture);
        if (row.Mine)
        {
            var stack = new StackPanel
            {
                Spacing = 3,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(32, grouped ? 2 : 8, 2, 1)
            };
            if (!grouped)
            {
                var meta = Secondary(T("你", "You") + " · " + timeText, 11.5);
                meta.HorizontalAlignment = HorizontalAlignment.Right;
                stack.Children.Add(meta);
            }
            if (row.FileId.Length == 0 && row.Status == ChatTimeline.Delivery.Sending)
            {
                // Use the existing left gutter for progress. An acknowledgement changes
                // neither the bubble nor the height of the row being read.
                var gutter = new Border { Width = 16 };
                var line = Line(bubble, leading: gutter);
                line.Margin = new Thickness(-28, 0, 0, 0);
                line.HorizontalAlignment = HorizontalAlignment.Right;
                stack.Children.Add(line);
                _ = ShowPendingSend(row, gutter);
                return new(stack, grouped, () =>
                {
                    gutter.Child = null;
                    if (row.Status == ChatTimeline.Delivery.Failed) AddSendFailure(stack, row);
                });
            }
            stack.Children.Add(bubble);
            if (row.Status == ChatTimeline.Delivery.Failed) AddSendFailure(stack, row);
            return new(stack, grouped);
        }

        var incomingColumn = new StackPanel { Spacing = 3, HorizontalAlignment = HorizontalAlignment.Left };
        if (!grouped)
        {
            var sender = Text(row.Sender, 12, "ChirpSecondary");
            sender.FontWeight = FontWeights.SemiBold;
            sender.TextTrimming = TextTrimming.CharacterEllipsis;
            sender.MaxLines = 1;
            var metaRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            metaRow.Children.Add(sender);
            metaRow.Children.Add(Secondary(timeText, 11));
            incomingColumn.Children.Add(metaRow);
        }
        incomingColumn.Children.Add(bubble);

        var rowGrid = new Grid
        {
            ColumnSpacing = 8,
            Margin = new Thickness(2, grouped ? 2 : 8, 24, 1)
        };
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (!grouped)
        {
            var avatarId = row.SenderId.Length > 0 ? row.SenderId : row.Sender;
            var avatar = ProfilePicture(avatarId, 28, row.Sender);
            avatar.VerticalAlignment = VerticalAlignment.Top;
            avatar.Margin = new Thickness(0, 2, 0, 0);
            rowGrid.Children.Add(avatar);
        }
        Grid.SetColumn(incomingColumn, 1);
        rowGrid.Children.Add(incomingColumn);
        return new(rowGrid, grouped);
    }

    private void DrawMessagesHere(bool followLocal = false, bool languageChanged = false)
    {
        var scroller = ObserveChatScroller();
        var offset = scroller?.VerticalOffset ?? 0;
        var follow = followLocal || followChatEnd;
        if (languageChanged) ResetMessageViews();
        if (transcript.Trimmed && Messages.Header is null)
        {
            var trimNote = Secondary(T("较早的消息已清理，仅保留最近 1000 条。", "Earlier messages were removed. The latest 1,000 are kept."), 12);
            trimNote.HorizontalAlignment = HorizontalAlignment.Center;
            trimNote.Margin = new Thickness(8, 4, 8, 8);
            Messages.Header = trimNote;
        }
        if (preparingAttachment is null)
        {
            if (Messages.Footer is not null) Messages.Footer = null;
        }
        else if (Messages.Footer is null)
        {
            var prep = Line(Secondary(T("正在准备附件…", "Preparing attachment…"), 12.5),
                leading: new ProgressRing { IsActive = true, Width = 16, Height = 16 },
                trailing: ActionButton(T("取消", "Cancel"), () => { preparingAttachment?.Cancel(); return Task.CompletedTask; }));
            Messages.Footer = new Border { Style = Design("ChirpCard"), Padding = new Thickness(12, 8, 12, 8), Margin = new Thickness(2, 6, 2, 2), Child = prep };
        }

        var retained = transcript.Messages.ToHashSet();
        foreach (var row in messageViews.Keys.Where(row => !retained.Contains(row)).ToArray())
        {
            Messages.Items.Remove(messageViews[row].View);
            messageViews.Remove(row);
            attachmentViews.Remove(row.FileId);
            restoreButtons.Remove(row);
        }

        var appended = false;
        var sending = SendingAttachment;
        ChatTimeline.Message? previous = null;
        foreach (var row in transcript.Messages)
        {
            var grouped = SameCluster(previous, row);
            previous = row;
            if (!messageViews.TryGetValue(row, out var view))
            {
                var card = MessageCard(row, grouped);
                messageViews.Add(row, card);
                Messages.Items.Add(card.View);
                appended = true;
            }
            else if (view.Grouped != grouped)
            {
                var card = MessageCard(row, grouped);
                Messages.Items[Messages.Items.IndexOf(view.View)] = card.View;
                messageViews[row] = card;
            }
            if (row.FileId.Length != 0) UpdateAttachmentView(row.FileId, sending);
        }
        ChatEmpty.Visibility = Visible(Messages.Items.Count == 0 && preparingAttachment is null);
        if (appended && follow)
        {
            followChatEnd = true;
            QueueChatEnd();
        }
        else if (languageChanged && scroller is not null) { Messages.UpdateLayout(); scroller.ChangeView(null, offset, null, true); }
    }
    private async void SendClick(object sender, RoutedEventArgs args) => await Run(SendDraft);
    private async void DraftKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Enter || composing || InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down)) return;
        args.Handled = true; await Run(SendDraft);
    }
    private async void AttachClick(object sender, RoutedEventArgs args) => await Run(async () =>
    {
        var entry = ownEntry;
        var revision = attachmentRevision;
        var group = call.Str("group");
        var generation = uploadGeneration;
        bool Current() => !closed && generation == uploadGeneration && !feedbackState.Maintenance && !routeSuspended &&
            AttachmentCurrent(entry, revision) && call.Str("group") == group && call.Bool("ready");
        if (!Current() || SendingAttachment) return;
        var path = await LogPicker("selectFile", () => Dialogs.Open(Owner, "*"));
        if (path is null || !Current() || SendingAttachment) return;
        using var preparation = new CancellationTokenSource();
        preparingAttachment = preparation;
        DrawMessages();
        byte[]? thumbnail = null;
        try
        {
            thumbnail = await Images.Thumbnail(path, preparation.Token);
            if (!Current() || preparation.IsCancellationRequested) return;
            var result = await Rpc("upload", new { path, file = thumbnail, entry, revision, group });
            if (!AttachmentCurrent(result)) return;
            if (preparation.IsCancellationRequested) { await Rpc("cancelFile", new { id = result.Str("id"), entry, revision }); return; }
            var id = result.Str("id");
            if (transfers.TryAdd(id, new AttachmentStatus(Path.GetFileName(path), true)) && transcript.BeginUpload(id))
                DrawMessages(followLocal: true);
        }
        catch (OperationCanceledException) when (preparation.IsCancellationRequested) { }
        catch (ProtocolException ex) when (ex.Message == "MAINTENANCE_ACTIVE")
        {
            if (AttachmentCurrent(entry, revision)) ShowError(ex.Message);
        }
        finally
        {
            if (thumbnail is not null) Array.Clear(thumbnail);
            if (preparingAttachment == preparation) preparingAttachment = null;
            DrawMessages();
        }
    });
}
