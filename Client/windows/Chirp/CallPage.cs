using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace Chirp;

public sealed partial class MainPage
{
    private Grid? stagePage;
    private Columns? stageColumns;
    private Grid? seatList;
    private TextBlock? stageName, stageStatus, stageMic, seatsHeading;
    private FontIcon? stageMicIcon;
    private CallAction? micButton, listenButton, chatButton, leaveButton;
    private JoiningPanel? joiningPanel;
    private ProgressRing? stageCountdown;
    private ContentDialog? roomDialog;
    private readonly Dictionary<string, Seat> seats = new();
    private bool chatHidden;
    private long roomSnapshotAt;
    private bool HasPermit => RoomSecurity.Permitted(CurrentCall, AudioService.Now);
    private static string PanelTime(long milliseconds)
    {
        var seconds = Math.Max(0, (milliseconds + 999) / 1000);
        return $"{seconds / 60}:{seconds % 60:00}";
    }
    private string Phase(JsonNode? value) => value.Str("status") switch
    {
        "queued" when value.Bool("retrying") => T("等待重试", "Awaiting retry"),
        "queued" => T("正在排队", "Waiting in line"),
        "checking" => T("正在确认能否加入房间", "Checking room access"),
        "preparing" => T("正在建立加密通话", "Setting up the encrypted call"),
        "waitingPermit" when routeSuspended || call.Bool("interrupted") => T("声音已暂停", "Audio interrupted"),
        "waitingPermit" when readiness.Recovering => T("正在恢复语音", "Restoring audio"),
        "waitingPermit" when RotationPresentation.Switching(call, AudioService.Now) =>
            T("正在更新通话加密", "Updating call encryption"),
        "waitingPermit" => T("等待通话授权", "Waiting for call access"),
        "active" when !HasPermit => T("通话许可已暂停", "Call permission paused"),
        "active" when routeSuspended || call.Bool("interrupted") => T("声音已暂停", "Audio interrupted"),
        "active" when readiness.Delayed => T("语音连接较慢", "Audio delayed"),
        "active" when !MediaOpen || !readiness.Started => T("连接语音中", "Connecting audio"),
        "active" when !audio.Listen => T("通话中 · 已暂停收听", "In call · Listening paused"),
        "active" when call.Bool("exhausted") => T("请等加密更新完成后再发言", "Wait for the encryption update before speaking"),
        "active" => T("通话中", "In call"),
        _ => T("正在申请位置", "Requesting a place")
    };
    private string CallStatus()
    {
        var view = CurrentCall;
        if (view == null) return "";
        if (!view.Bool("formal")) return WaitingExpired ? T("候场已结束", "Wait ended") : T("尚未接通", "Not connected yet");
        var status = !readiness.Started && !routeSuspended && !view.Bool("interrupted") &&
            view.Str("status") is "preparing" or "waitingPermit" ? T("正在连接语音…", "Connecting audio…") : Phase(view);
        var elapsed = AudioService.Now - view.Num("sampledAt");
        var preparing = view.Rows("waiting").Where(w => !w.Bool("self") && w.Num("remaining") > elapsed).ToArray();
        if (preparing.Length > 0)
        {
            status += T($" · 另有 {preparing.Length} 人候场，暂时听不到通话", $" · {preparing.Length} waiting outside the call, unable to hear you");
            if (preparing.Any(w => w.Bool("retrying"))) status += T("（重试中）", " (retrying)");
        }
        return status;
    }

    private void UpdateStageStatus()
    {
        if (stageName == null || stageStatus == null || stageMic == null || stageMicIcon == null) return;
        var live = MicLive;
        var status = CallStatus();
        var mic = live ? T("麦克风已开启", "Mic on") : CanMute ? MicPendingText.TrimStart(' ', '·') :
            T("麦克风已静音", "Mic muted");
        stageStatus.Text = status;
        stageMicIcon.Glyph = live ? "\uE720" : "\uEC54";
        stageMic.Text = mic;
    }

    private void UpdateDock()
    {
        RefreshVerificationControls();
        Owner.UpdateTrayStatus();
        if (call == null || !Online) return;
        UpdateReturnShortcut();
        var count = UnreadCount;
        if (roomUnread != count) RefreshLobby();
        if (micButton == null || listenButton == null || chatButton == null || leaveButton == null) return;
        var listen = audio.Listen && CurrentCall.Bool("listening");
        micButton.Update(MicAction, CanMute || CanOpenMic, CanMute ? "\uEC54" : "\uE720");
        listenButton.Update(listen ? T("暂停收听", "Pause audio") : T("恢复收听", "Resume"),
            !changingListening && !routeSuspended && !call.Bool("interrupted") && call.Bool("formal"), listen ? "\uE74F" : "\uE767");
        bool chatOn = section == "stage" && stageColumns?.RightVisible == true;
        var chatLabel = chatOn ? T("收起聊天", "Hide chat") : T("展开聊天", "Show chat");
        chatButton.Update(chatOn || count == 0 ? chatLabel : T($"聊天 ({count})", $"Chat ({count})"), call.Bool("formal"));
        leaveButton.Update(roomReturn != null ? T("取消重连", "Cancel") : T("离开", "Leave"), true);
    }
    private void UpdateCall(JsonNode? value)
    {
        if (value == null || value.Str("entry") == "" || !Online) return;
        if (joining is { Reserving: true, Cancelled: false } attempt && attempt.Login == sessionNumber &&
            value.Str("room") == attempt.Target && value.Str("entry") != attempt.Previous)
        {
            if (attempt.Receipt is { } receipt && !receipt.Matches(sessionNumber, value)) return;
            if (value.Str("entry") == attempt.Snapshot.Str("entry") &&
                value.Num("leaseRevision") < attempt.Snapshot.Num("leaseRevision")) return;
            attempt.Snapshot = value;
            if (value.Bool("interrupted")) RevokeEntryMic();
            FinishEntry(attempt);
            return;
        }
        if (callMic == null || !callMic.Matches(sessionNumber, value)) return;
        var first = call == null;
        if (first)
        {
            Volatile.Write(ref mayCapture, false);
            audio.CancelTest();
            audio.BeginEntry(value.Str("entry"));
        }
        // Also covers snapshots read before the enter receipt was dispatched.
        // Never reapply an older projection over the reader's current lease.
        if (!routeSuspended && !audio.Renew(value, dispatched: true))
        {
            ApplyAudio();
            if (first || CurrentCall == call) return;
        }
        value = audio.Latest(value)!;
        if (!first && call?["security"].Str("session") != value["security"].Str("session"))
        {
            StopCues();
            presence.Reset();
            audio.KeepAlerts(0);
        }
        call = value;
        RefreshSecurity();
        audio.KeepAlerts(securityView.Level is "solo" or "unsafe" ? 0 : value["security"].Num("rosterRevision"));
        roomSnapshotAt = Math.Min(value.Num("sampledAt"), AudioService.Now);
        if (first)
        {
            UpdateShell();
            if (routeSuspended) protocol?.Notify("interrupt", new { entry = Entry, enabled = true });
            Navigate("stage");
        }
        ApplyAudio();
        ObserveAudio();
        TryJoinMic();
        UpdateDock();
        NotifyPresence();
        UpdateInvitations();
        RefreshLobby();
        RefreshStage();
    }
    private void EndCall()
    {
        callMic = null;
        ClearAudio();
        bool wasOnStage = section == "stage";
        if (roomDialog?.IsLoaded == true) roomDialog.Hide();
        roomDialog = null;
        call = null;
        RefreshContacts();
        RefreshSecurity();
        RefreshVerificationControls();
        Owner.UpdateTrayStatus();
        UpdateInvitations();
        readiness = new();
        ClearTranscript();
        DropStage();
        chatHidden = false;
        if (Online && wasOnStage) Navigate("rooms");
        if (loaded && !closed) UpdateShell();
        RefreshLobby();
        if (Online && joining != null) FinishEntry(joining);
    }
    private void DropStage()
    {
        activityClock.Stop();
        seats.Clear();
        if (stagePage != null && roomPanes is { } panes && panes.Page.Children.Contains(stagePage))
            panes.Page.Children.Remove(stagePage);
        stagePage = null;
        stageColumns = null;
        stageName = stageStatus = stageMic = seatsHeading = null;
        stageMicIcon = null;
        micButton = listenButton = chatButton = leaveButton = null;
        audioNotice = null;
        audioAction = "";
        seatList = null;
        announcement = null;
        stageAdvisory = null;
        joiningPanel = null;
        stageCountdown = null;
        verificationShortcut = null;
        shownInvitation = null;
        shortcutCaption = null;
    }
    private void TickCall()
    {
        RefreshSecurity();
        if (CanMute || audio.HasInput && !audio.TestBusy) ApplyAudio();
        KeepRoomOutput();
        ObserveAudio();
        TryJoinMic();
        NotifyPresence();
        RefreshStage();
        if (UnreadCount > 0 && ChatVisible) CheckRead();
        UpdateDock();
    }
    private void ToggleChat()
    {
        if (call == null || !call.Bool("formal")) return;
        if (section != "stage" || stageColumns?.RightVisible != true) { ShowChat(); return; }
        chatHidden = true;
        UpdateChatVisibility();
        chatButton?.Control.Focus(FocusState.Keyboard);
    }
    private void ShowChat()
    {
        if (call == null || !call.Bool("formal")) return;
        chatHidden = false;
        Navigate("stage");
        UpdateChatVisibility();
        DispatcherQueue.TryEnqueue(() => { if (ChatVisible) composer?.Focus(FocusState.Keyboard); });
    }
    private void UpdateChatVisibility()
    {
        if (stageColumns == null) return;
        var visible = !chatHidden && call.Bool("formal");
        if (visible == stageColumns.RightVisible) return;
        stageColumns.ShowChat(visible);
        FitNotices();
        if (stageColumns.Host.IsLoaded && section == "stage") Reveal(stageColumns.Host, 5, 170);
        if (visible) CheckRead();
        UpdateDock();
    }

    private sealed record CallAction(Button Control, FontIcon Icon, TextBlock Caption)
    {
        internal void Update(string caption, bool enabled, string? glyph = null)
        {
            if (glyph != null && Icon.Glyph != glyph) Icon.Glyph = glyph;
            if (Control.IsEnabled != enabled) Control.IsEnabled = enabled;
            if (Caption.Text == caption) return;
            Caption.Text = caption;
            Label(Control, caption);
        }
    }

    private Grid CallControls()
    {
        var bar = Identify(new Grid { MaxWidth = 510, ColumnSpacing = 12, VerticalAlignment = VerticalAlignment.Bottom }, "CallBar");
        var group = new Grid { Style = Design("ChirpCallGroup") };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3.4, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition());
        bar.Children.Add(group);
        static CallAction Add(string id, string glyph, string style = "ChirpCallAction")
        {
            var icon = Glyph(glyph, 18);
            var caption = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            var pair = Line(caption, icon);
            pair.ColumnSpacing = 7;
            var button = Identify(new Button { Content = pair, Style = Design(style) }, id);
            return new CallAction(button, icon, caption);
        }
        micButton = Add("MicButton", "\uE720", "ChirpMicAction");
        listenButton = Add("ListenButton", "\uE74F");
        chatButton = Add("ChatButton", "\uE8BD");
        leaveButton = Add("LeaveButton", "\uE778", "ChirpLeaveCall");
        var actions = new[] { micButton, listenButton, chatButton, leaveButton };
        foreach (var action in actions[..3])
        {
            int index = group.ColumnDefinitions.Count;
            group.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(index == 0 ? .82 : 1, GridUnitType.Star) });
            Grid.SetColumn(action.Control, index);
            group.Children.Add(action.Control);
            if (index == 0) continue;
            var edge = Rule();
            edge.Height = 18;
            edge.Width = 1;
            edge.HorizontalAlignment = HorizontalAlignment.Left;
            edge.IsHitTestVisible = false;
            Grid.SetColumn(edge, index);
            group.Children.Add(edge);
        }
        Grid.SetColumn(leaveButton.Control, 1);
        bar.Children.Add(leaveButton.Control);
        var boundMic = callMic;
        micButton.Control.Click += async (_, _) => { if (boundMic == callMic) await Run(ToggleMic); };
        listenButton.Control.Click += async (_, _) => await Run(ToggleListening);
        chatButton.Control.Click += (_, _) => ToggleChat();
        leaveButton.Control.Click += async (_, _) => await Run(Leave);
        return bar;
    }

    private Grid StageView()
    {
        if (stagePage != null) { RefreshStage(); return stagePage; }
        stageName = Heading(RoomName(call.Str("room")), 26);
        stageName.MaxLines = 1;
        stageName.TextTrimming = TextTrimming.CharacterEllipsis;
        stageName.Style = Design("ChirpOnCover");
        stageName.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
        stageStatus = Identify(Text("", 14, "ChirpOnCover"), "CallStatus");
        stageMic = Identify(Text("", 14, "ChirpOnCover"), "StageMicrophone");
        stageMicIcon = CoverIcon("\uEC54", 15);
        var connection = Line(stageStatus, CoverIcon("\uE717", 15));
        connection.Margin = new Thickness(0, 0, 10, 0);
        var microphone = Line(stageMic, stageMicIcon);
        connection.ColumnSpacing = microphone.ColumnSpacing = 7;
        var state = Row(connection, microphone);
        var heading = Stack(stageName, state);
        heading.Spacing = 9;
        heading.VerticalAlignment = VerticalAlignment.Center;
        var shade = new Grid { Style = Design("ChirpCover"), Children = { heading } };
        var cover = new Grid { Children = { RoomPanorama(SceneFor(call.Str("room"))), shade } };
        cover.SizeChanged += (_, args) =>
        {
            var width = args.NewSize.Width;
            if (width <= 0 || width == args.PreviousSize.Width) return;
            shade.Padding = new Thickness(24, 14, width * .36, 14);
        };
        stageCountdown = RotationRing(24);
        AutomationProperties.SetAccessibilityView(stageCountdown, AccessibilityView.Raw);
        var lockIcon = Glyph("\uE72E", 11);
        lockIcon.Style = Design("ChirpQuietIcon");
        var keyContent = new Grid { Children = { stageCountdown, lockIcon } };
        var keys = Identify(Tool(keyContent, T("查看通话加密详情", "Call encryption details"), RoundDetails), "StageKeys");
        seatsHeading = Heading(T("成员", "People"), 19);
        seatList = new Grid();
        seatList.Loaded += (_, _) => UpdateActivityTimer();
        seatList.Unloaded += (_, _) => UpdateActivityTimer();
        audioNotice = Identify(new InfoBar
        {
            IsClosable = false, Severity = InfoBarSeverity.Warning, Style = Design("ChirpAudioNotice")
        }, "AudioNotice");
        audioNotice.SizeChanged += (_, _) => ArrangeSeats();
        var rows = Split(audioNotice, seatList);
        rows.RowSpacing = 0;
        var people = Scroll(rows);
        people.SizeChanged += (_, args) =>
        {
            rows.MinHeight = args.NewSize.Height;
            ArrangeSeats();
        };
        rows.SizeChanged += (_, args) =>
        {
            if (args.NewSize.Width != args.PreviousSize.Width) ArrangeSeats();
        };
        // Keep the status and key ring in place. Only the invitation or resume
        // action uses the remaining width, even with a long sender name.
        verificationShortcut = new ContentControl
        {
            IsTabStop = false, VerticalAlignment = VerticalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Right, Margin = new Thickness(8, 0, 0, 0)
        };
        announcement = BuildSecurityStrip(verificationShortcut);
        var peopleIcon = Glyph("\uE716", 17);
        peopleIcon.Visibility = Visibility.Collapsed;
        var peopleTitle = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 5, Children = { peopleIcon, seatsHeading }
        };
        var roster = Line(announcement.Bar, peopleTitle);
        roster.ColumnSpacing = 10;
        verificationShortcut.RegisterPropertyChangedCallback(ContentControl.ContentProperty, (sender, _) =>
        {
            // Keep long English verification actions and their countdown visible.
            var active = ((ContentControl)sender).Content != null;
            peopleIcon.Visibility = Visible(english && active);
            UpdateSeatCount(CurrentCall.List("peers").Count);
        });
        var toolbar = Line(verificationShortcut, roster, keys);
        toolbar.ColumnSpacing = 0;
        stageAdvisory = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Stretch, CornerRadius = new CornerRadius(0),
            Visibility = Visibility.Collapsed, Padding = new Thickness(20, 5, 10, 5)
        };
        var summary = Stack(cover, stageAdvisory);
        summary.Spacing = 0;
        var header = new Border { CornerRadius = new CornerRadius(18), Child = summary };
        var controls = CallControls();
        var chatView = ChatView();
        static double MemberWidth(double width)
        {
            return width - Math.Clamp(Math.Round(width * .435), 294, 500);
        }
        var layout = stageColumns = new Columns(toolbar, people, chatView.Page, MemberWidth, (controls, chatView.Editor));
        controls.SizeChanged += (_, _) => FitNotices();
        chatView.Editor.SizeChanged += (_, _) => FitNotices();
        layout.Host.Style = Design("ChirpLobbyCanvas");
        stagePage = Split(header, layout.Host);
        stagePage.Style = Design("ChirpLobbyCanvas");
        stagePage.Padding = new Thickness(22, 14, 22, 0);
        stagePage.RowSpacing = 8;
        toolbar.Padding = new Thickness(0, 10, 10, 10);
        controls.Margin = new Thickness(0, 10, 12, 16);
        stagePage.SizeChanged += (_, args) =>
        {
            if (layout != stageColumns) return;
            RenderSecurity();
            cover.MinHeight = Math.Clamp(args.NewSize.Height * .155, 96, 142);
        };
        layout.Host.SizeChanged += (_, _) =>
        {
            if (layout != stageColumns) return;
            FitNotices();
            UpdateActivityTimer();
            UpdateDock();
            if (layout.RightVisible) CheckRead();
        };
        UpdateChatVisibility();
        RefreshStage();
        return stagePage;
    }
    // Smooth the small countdown and poll decoded audio while the stage is
    // visible. Room snapshots arrive about once a second and can miss a word.
    private readonly DispatcherTimer activityClock = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private void UpdateActivityTimer()
    {
        bool visible = !closed && section == "stage" && Owner.IsForeground &&
            seatList?.IsLoaded == true && call.Bool("formal") && !locking && !lockedByOS;
        if (!visible) activityClock.Stop();
        else if (!activityClock.IsEnabled) activityClock.Start();
    }

    private void ArrangeSeats()
    {
        if (seatList is not { Parent: Grid host } grid) return;
        int count = grid.Children.Count;
        if (count == 0 || host.ActualWidth <= 0) return;
        var gutter = stageColumns?.RightVisible == true ? 12 : 0;
        // A warning shares the scroll viewport with the roster. Reserve its
        // measured height, including any wrapped text, before sizing the rows.
        var notice = audioNotice is { IsOpen: true } ? audioNotice : null;
        if (notice != null) notice.Margin = new Thickness(0, 0, gutter, 0);
        var top = notice == null ? 4 : 10;
        var height = host.MinHeight - (notice?.ActualHeight ?? 0);
        var width = host.ActualWidth - gutter;
        // At seven to ten people in a conversation, use horizontal cards.
        // When chat is hidden, two rows of larger portraits use the extra space.
        bool horizontal = count > 6 && width < 700;
        int columns = horizontal ? 2 : count switch
        {
            <= 3 => count,
            4 when width < 640 => 2,
            4 => 4,
            <= 6 when width < 820 => 3,
            5 => 5,
            6 => 3,
            <= 8 => 4,
            _ => 5
        };
        int rows = (count + columns - 1) / columns;
        double gap = horizontal ? 8 : 12;
        grid.MaxWidth = columns * (horizontal ? 302 : 250) + (columns - 1) * gap;
        grid.Margin = new Thickness(0, top, gutter, 6);
        grid.VerticalAlignment = VerticalAlignment.Center;
        grid.RowSpacing = grid.ColumnSpacing = gap;
        while (grid.RowDefinitions.Count > rows) grid.RowDefinitions.RemoveAt(grid.RowDefinitions.Count - 1);
        while (grid.RowDefinitions.Count < rows) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        // Include both outer margins and fractional-DPI rounding in the budget.
        var available = Math.Floor((height - top - 8 - (rows - 1) * gap) / rows);
        var cardHeight = Math.Clamp(available, horizontal ? 60 : 112, horizontal ? 102 : 196);
        foreach (var row in grid.RowDefinitions) row.MinHeight = cardHeight;
        foreach (var seat in seats.Values) LayoutSeat(seat, horizontal, cardHeight, width / columns);

        // Two tracks per seat allow a short last row to be centered by half a seat.
        while (grid.ColumnDefinitions.Count > 2 * columns) grid.ColumnDefinitions.RemoveAt(grid.ColumnDefinitions.Count - 1);
        while (grid.ColumnDefinitions.Count < 2 * columns) grid.ColumnDefinitions.Add(new ColumnDefinition());
        for (int i = 0; i < count; i++)
        {
            var item = (Border)grid.Children[i];
            var row = i / columns;
            int offset = row == rows - 1 ? columns * rows - count : 0;
            Grid.SetRow(item, row);
            Grid.SetColumn(item, 2 * (i % columns) + offset);
            Grid.SetColumnSpan(item, 2);
        }
    }

    private static void LayoutSeat(Seat seat, bool horizontal, double height, double width)
    {
        // Move the existing controls. Keyboard focus, the open member menu and
        // the animated speaking ring survive roster and chat changes.
        var size = horizontal ? Math.Clamp(height - 14, 42, 56) : Math.Clamp(height - 84, 44, width < 162 ? 68 : 78);
        seat.Portrait.Width = seat.Portrait.Height = size;
        seat.Body.Margin = horizontal ? new Thickness(9, 4, 4, 4) : new Thickness(6);
        seat.Body.RowSpacing = horizontal ? 3 : height < 146 ? 5 : 9;
        Grid.SetColumnSpan(seat.Portrait, horizontal ? 1 : 3);
        Grid.SetRowSpan(seat.Portrait, horizontal ? 2 : 1);
        var platformHost = horizontal ? seat.Body : (Grid)seat.Card.Child;
        if (seat.Platform.Parent is Grid oldHost && oldHost != platformHost)
        {
            oldHost.Children.Remove(seat.Platform);
            platformHost.Children.Add(seat.Platform);
        }
        Grid.SetColumn(seat.Platform, horizontal ? 1 : 0);
        seat.Platform.Margin = horizontal ? new Thickness(6, 0, 4, 0) : new Thickness(10);
        seat.Platform.VerticalAlignment = horizontal ? VerticalAlignment.Center : VerticalAlignment.Top;
        Grid.SetColumn(seat.Title, horizontal ? 2 : 0);
        Grid.SetColumnSpan(seat.Title, horizontal ? 1 : 3);
        Grid.SetRow(seat.Title, horizontal ? 0 : 1);
        seat.Title.Margin = horizontal ? new Thickness(0, 0, 34, 0) : default;
        seat.Title.TextAlignment = horizontal ? TextAlignment.Left : TextAlignment.Center;
        seat.Title.FontSize = horizontal ? 15 : 16;
        Grid.SetColumn(seat.Status, horizontal ? 1 : 0);
        Grid.SetColumnSpan(seat.Status, horizontal ? 2 : 3);
        Grid.SetRow(seat.Status, horizontal ? 1 : 2);
        seat.Status.Margin = horizontal ? new Thickness(9, 0, 0, 0) : default;
        seat.Status.Spacing = horizontal ? 6 : 8;
        seat.Status.HorizontalAlignment = horizontal ? HorizontalAlignment.Left : HorizontalAlignment.Center;
        seat.Microphone.FontSize = seat.Speaker.FontSize = horizontal ? 15 : 16;
        seat.Info.Margin = horizontal ? new Thickness(0, 2, 4, 0) : new Thickness(4);
        seat.Info.Width = seat.Info.Height = horizontal ? 34 : 32;
        if (seat.Info.Content is FontIcon details) details.FontSize = horizontal ? 18 : 16;
    }

    private Grid SeatPortrait(JsonNode row, Border ring, Border badge)
    {
        if (row.Bool("formal") && systemUI.AnimationsEnabled)
            ring.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(120) };
        var face = row.Bool("confirmed") ? Portrait(row, 60) : new PersonPicture { Width = 60, Height = 60 };
        return new Grid { Width = 70, Height = 70, Children = { face, ring, badge } };
    }

    private sealed record Seat(Border Card, Grid Body, Viewbox Portrait, TextBlock Title, Button Info,
        Border Ring, FontIcon Microphone, FontIcon Speaker, StackPanel Voice, TextBlock Volume,
        Border Platform, StackPanel Status, Border Badge)
    {
        internal (bool Speaking, bool? Mic, bool? Listening, bool Pending, double Volume, PairStatus? Verification)? Shown;
        internal JsonNode? Peer;
    }

    private Seat BuildSeat(JsonNode row)
    {
        var id = row.Str("id");
        var ring = new Border { Style = Design("ChirpVoiceRing"), Opacity = 0, IsHitTestVisible = false };
        var title = Heading("", 16);
        title.MaxLines = 1;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        title.TextAlignment = TextAlignment.Center;
        var mic = Identify(Glyph("", 16), "PeerMic_" + id);
        var speaker = Identify(Glyph("", 16), "PeerListening_" + id);
        var voice = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        foreach (var height in new[] { 6, 13, 9, 16, 6 })
            voice.Children.Add(new Border { Width = 2, Height = height, Style = Design("ChirpSeatMember"), VerticalAlignment = VerticalAlignment.Center });
        var volume = Identify(Text("", 12, "ChirpAccent"), "SeatVolume_" + id);
        var status = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center,
            Spacing = 8, Children = { mic, speaker, voice, volume }
        };
        var badge = new Border
        {
            Style = Design("ChirpApprovalBadge"), Child = Glyph("", 14), Visibility = Visibility.Collapsed,
            BorderThickness = new Thickness(2.5), Padding = new Thickness(4)
        };
        var portrait = new Viewbox { Child = SeatPortrait(row, ring, badge), HorizontalAlignment = HorizontalAlignment.Center };
        var body = new Grid { VerticalAlignment = VerticalAlignment.Center };
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.ColumnDefinitions.Add(new ColumnDefinition());
        for (int i = 0; i < 3; i++) body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.Children.Add(portrait);
        body.Children.Add(title);
        body.Children.Add(status);
        var info = Identify(MemberInfoButton(id, MemberName(row)), "PeerDevice_" + id);
        info.HorizontalAlignment = HorizontalAlignment.Right;
        info.VerticalAlignment = VerticalAlignment.Top;
        info.Margin = new Thickness(4);
        var platform = Identify(PlatformBadge(row, compact: true, subtle: true), "PeerPlatform_" + id);
        platform.Visibility = Visible(row.Bool("confirmed"));
        body.Children.Add(platform);
        var card = Identify(new Border
        {
            Style = Design("ChirpVoiceSeat"), ContextFlyout = info.ContextFlyout,
            Child = new Grid { Children = { body, info } }
        }, "PeerSeat_" + id);
        card.Tapped += (_, e) =>
        {
            if (e.Handled || !info.IsLoaded || info.ContextFlyout?.IsOpen == true) return;
            info.ContextFlyout?.ShowAt(info);
        };
        // Resolve theme changes before animating the next speaking transition.
        card.Loaded += (_, _) =>
        {
            if (systemUI.AnimationsEnabled)
                card.BackgroundTransition = new BrushTransition { Duration = TimeSpan.FromMilliseconds(135) };
        };
        card.Unloaded += (_, _) => card.BackgroundTransition = null;
        return new Seat(card, body, portrait, title, info, ring, mic, speaker, voice, volume, platform, status, badge);
    }

    // A tick can overtake a queued room notification. Use one installed
    // snapshot for the entire sweep, including expiry with no activity change.
    private void ActivityTick()
    {
        var view = CurrentCall;
        var now = AudioService.Now;
        if (view == null || !Online) return;
        if (roomDialog == null) RefreshRotation(now);
        if (view != displayedSecurity || now >= nextEvidence)
        {
            RefreshSecurity();
            RenderSecurity();
            UpdateDock();
            UpdateStageStatus();
        }
        foreach (var seat in seats.Values) ShowActivity(seat, view, now, false);
    }

    private void ShowActivity(Seat seat, JsonNode? view, long now, bool refresh)
    {
        if (seat.Peer is not { } previous) return;
        var id = previous.Str("id");
        var row = view.Rows("peers").FirstOrDefault(p => p.Str("id") == id);
        var self = previous.Bool("self");
        bool live = self && MicLive;
        var speaking = !routeSuspended && RoomSecurity.MediaOpen(view, now) &&
            (self ? live && audio.Speaking : audio.PeerSpeaking(id));
        var (mic, listening) = self ? ((bool?)live, (bool?)(audio.Listen && view.Bool("listening"))) :
            RoomSecurity.Controls(view, row, now);
        var volume = self ? 100 : audio.PeerVolume(id);
        var verification = self || row == null ? null : securityView.With(id)?.Status;
        var shown = (speaking, mic, listening, self && !live && CanMute, volume, verification);
        if (!refresh && seat.Shown == shown) return;
        if (seat.Shown == null || seat.Shown?.Verification != verification)
        {
            seat.Badge.Visibility = Visible(verification is PairStatus.Complete or PairStatus.CheckDevice or PairStatus.WaitingForPeer);
            if (seat.Badge.Visibility == Visibility.Visible && verification is { } state)
            {
                var complete = state == PairStatus.Complete;
                var symbol = (FontIcon)seat.Badge.Child;
                seat.Badge.Style = Design(complete ? "ChirpApprovalBadge" : "ChirpCheckBadge");
                symbol.Glyph = complete ? "\uE73E" : state == PairStatus.CheckDevice ? "\uE7BA" : "\uE823";
                symbol.Style = Design(complete ? "ChirpMintIcon" : "ChirpAmberIcon");
                Label(seat.Badge, PairText(state));
            }
        }
        seat.Shown = shown;
        seat.Voice.Visibility = Visible(speaking && volume > 0);
        seat.Volume.Visibility = Visible(volume != 100);
        seat.Volume.Style = Design(volume == 0 ? "ChirpAmberText" : "ChirpAccent");
        seat.Volume.Text = volume == 0 ? T("本机静音", "Muted here") : T($"本机 {volume:0}%", $"Local {volume:0}%");
        if (seat.Ring.Opacity != (speaking ? 1 : 0)) seat.Ring.Opacity = speaking ? 1 : 0;
        var active = Design(speaking ? "ChirpVoiceActive" : "ChirpVoiceSeat");
        if (seat.Card.Style != active) seat.Card.Style = active;
        var micText = self && !live && CanMute
            ? callMic?.On == true ? T("发送暂停", "Sending paused") : T("等待开麦", "Waiting to unmute")
            : mic switch
            {
                true => T("麦克风已开", "Mic on"), false => T("麦克风已关", "Mic off"),
                null => T("麦克风状态未知", "Mic status unknown")
            };
        var listenText = listening switch
        {
            true => T("收听中", "Listening"), false => T("未收听", "Not listening"),
            null => T("收听状态未知", "Listening status unknown")
        };
        UpdateStatusIcon(seat.Microphone, mic, "\uE720", "\uEC54", micText, speaking);
        UpdateStatusIcon(seat.Speaker, listening, "\uE767", "\uE74F", listenText);
        var status = micText + " · " + listenText;
        if (verification != null) status += " · " + PairText(verification.Value);
        if (speaking) status += T(" · 正在说话", " · Speaking");
        if (volume != 100)
        {
            var level = volume == 0 ? T("已在本机静音", "Muted on this PC") :
                T($"本机音量 {volume:0}%", $"Volume on this PC {volume:0}%");
            status += " · " + level;
            ToolTipService.SetToolTip(seat.Volume, level);
        }
        if (AutomationProperties.GetHelpText(seat.Info) != status) AutomationProperties.SetHelpText(seat.Info, status);
    }

    private static void UpdateStatusIcon(FontIcon icon, bool? on, string enabled, string disabled, string label, bool speaking = false)
    {
        var glyph = on switch { true => enabled, false => disabled, null => "\uE9CE" };
        if (icon.Glyph != glyph) icon.Glyph = glyph;
        var style = Design(speaking || on == true ? "ChirpToolIcon" : "ChirpQuietIcon");
        if (icon.Style != style) icon.Style = style;
        if (AutomationProperties.GetName(icon) != label) Label(icon, label);
    }
    private void UpdateSeatCount(int count)
    {
        if (seatsHeading == null) return;
        var label = T($"成员 · {count}", count == 1 ? "1 person" : $"{count} people");
        seatsHeading.Text = english && verificationShortcut?.Content != null ? count.ToString() : label;
        AutomationProperties.SetName(seatsHeading, label);
    }

    private void RefreshStage()
    {
        if (stagePage == null || stageColumns == null || seatList == null || seatsHeading == null || call == null || !Online) return;
        if (displayedSecurity != CurrentCall || AudioService.Now >= nextEvidence) RefreshSecurity();
        RenderSecurity();
        var name = RoomName(call.Str("room"));
        if (stageName!.Text != name || ToolTipService.GetToolTip(stageName) == null)
        {
            stageName.Text = name;
            ToolTipService.SetToolTip(stageName, name);
        }
        bool formal = call.Bool("formal");
        UpdateStageStatus();
        if (!formal)
        {
            if (joiningPanel == null)
            {
                joiningPanel = BuildJoiningPanel();
                Grid.SetRow(joiningPanel.View, 1);
                stagePage.Children.Remove(stageColumns.Host);
                stagePage.Children.Add(joiningPanel.View);
            }
            RefreshJoiningPanel(joiningPanel);
            return;
        }
        if (joiningPanel != null)
        {
            stagePage.Children.Remove(joiningPanel.View);
            joiningPanel = null;
            stagePage.Children.Add(stageColumns.Host);
            UpdateInvitations();
        }
        RefreshRotation(AudioService.Now);
        RefreshAudioNotice();
        if (audioNotice != null && audioNotice.Visibility != Visible(audioNotice.IsOpen))
        {
            audioNotice.Visibility = Visible(audioNotice.IsOpen);
            ArrangeSeats();
        }
        var view = CurrentCall!;
        long now = AudioService.Now;
        int count = view.List("peers").Count;
        UpdateSeatCount(count);
        var present = new HashSet<string>();
        int position = 0;
        bool seatsChanged = false;
        foreach (var row in view.Rows("peers"))
        {
            var id = row.Str("id");
            var self = row.Bool("self");
            var key = $"{id}|{row.Bool("confirmed")}|{row.Str("platform")}|{row.Str("avatar")}|{row.Str("name")}|{IdentityDirectory.PrivateLabel(row)}";
            int index = position++;
            present.Add(key);
            if (!seats.TryGetValue(key, out var seat)) seat = seats[key] = BuildSeat(row);
            if (index >= seatList.Children.Count || seatList.Children[index] != seat.Card)
            {
                // The grid keeps its children while the Friends page is open,
                // even when a card has no visual parent.
                seatList.Children.Remove(seat.Card);
                seatList.Children.Insert(index, seat.Card);
                seatsChanged = true;
            }
            seat.Peer = row;
            var suffix = self ? T(" · 我", " · You") : Resumable(row) ? T(" · 核验中", " · Verifying") : "";
            seat.Title.Text = row.Bool("confirmed") ? MemberName(row) + suffix : T("正在确认身份", "Confirming identity");
            ToolTipService.SetToolTip(seat.Title, seat.Title.Text);
            ShowActivity(seat, view, now, true);
        }
        foreach (var key in seats.Keys.Where(k => !present.Contains(k)).ToArray())
        {
            seatList.Children.Remove(seats[key].Card);
            seats.Remove(key);
            seatsChanged = true;
        }
        if (seatsChanged) ArrangeSeats();
        UpdateChatVisibility();
        UpdateActivityTimer();
        UpdateComposer();
    }
    private string Trust(string result) => result switch
    {
        "verified" => T("本机已核验", "Verified here"), "seen" => T("未核验", "Unverified"),
        "newDevice" => T("新设备 · 未核验", "New device · Unverified"),
        "blocked" => T("身份已阻止", "Identity blocked"),
        "unavailable" => T("授权不可用", "Unavailable"), _ => T("等待回报", "Pending")
    };
    private Task ReadInCall(string title, FrameworkElement content, Action update) =>
        InCallDialog(title, content, "", update);

    private async Task<bool> InCallDialog(string title, FrameworkElement content, string action,
        Action? update = null, Func<bool>? canConfirm = null, Func<bool>? current = null, bool danger = false, string? dismiss = null,
        Action<double>? fitPreview = null, bool sidePanel = false)
    {
        if (Entry == "" || roomDialog != null) return false;
        var entry = Entry;
        var owner = sessionNumber;
        var box = Dialogs.Box(XamlRoot, title, content,
            dismiss ?? (action == "" ? T("关闭", "Close") : T("取消", "Cancel")), action, false, danger: danger,
            minWidth: fitPreview == null ? Dialogs.DefaultMinWidth : 738, compactPadding: fitPreview != null || sidePanel, fitContent: fitPreview);
        roomDialog = box;
        if (sidePanel) box.Resources["ContentDialogMaxWidth"] = ComparisonMaxWidth;
        if (fitPreview != null)
        {
            box.Resources["ContentDialogMaxWidth"] = 824d;
            box.Title = NameHeading(title, 19);
        }
        bool Current() => entry == Entry && roomDialog == box && owner == sessionNumber && (current == null || current());
        bool Enabled() => Current() && (canConfirm == null || canConfirm());
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        void RefreshDialog()
        {
            if (!Current())
            {
                timer.Stop();
                if (box.IsLoaded) box.Hide();
                return;
            }
            update?.Invoke();
            if (action != "") box.IsPrimaryButtonEnabled = Enabled();
        }
        if (action.Length == 0) box.FocusCloseOnOpen();
        box.Opened += (_, _) => RefreshDialog();
        box.PrimaryButtonClick += (_, args) => { if (!Enabled()) args.Cancel = true; };
        try
        {
            if (!Current()) return false;
            if (update != null || current != null || canConfirm != null)
            {
                RefreshDialog();
                timer.Tick += (_, _) => RefreshDialog();
                timer.Start();
            }
            var result = await Dialogs.Show(box);
            RequireEntry(entry, owner);
            if (!Current()) throw new IOException("RECIPIENTS_CHANGED");
            return result == ContentDialogResult.Primary && Enabled();
        }
        finally { timer.Stop(); if (roomDialog == box) roomDialog = null; }
    }
}
