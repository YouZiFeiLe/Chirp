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
    private TextBlock? stageName, stageStatus, stageMic, compactRoom, seatsHeading;
    private FontIcon? stageMicIcon;
    private CallAction? micButton, listenButton, chatButton, leaveButton;
    private JoiningPanel? joiningPanel;
    private ProgressRing? stageCountdown;
    private ToggleButton? seatsTab, chatTab;
    private ContentDialog? roomDialog;
    private readonly Dictionary<string, Seat> seats = new();
    private bool preferChat, hideWideChat;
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
        "queued" => T("排队进入", "Queued"),
        "checking" => T("正在检查通信资格", "Checking access"),
        "preparing" => T("正在建立群组密钥", "Establishing group keys"),
        "waitingPermit" when routeSuspended || call.Bool("interrupted") => T("声音已暂停", "Audio interrupted"),
        "waitingPermit" when readiness.Recovering => T("正在恢复语音", "Restoring audio"),
        "waitingPermit" when RotationPresentation.Switching(call, AudioService.Now) =>
            T("正在换钥", "Switching keys"),
        "waitingPermit" => T("等待内容许可", "Waiting for permission"),
        "active" when !HasPermit => T("许可暂停", "Permission paused"),
        "active" when routeSuspended || call.Bool("interrupted") => T("声音已暂停", "Audio interrupted"),
        "active" when readiness.Delayed => T("语音连接较慢", "Audio delayed"),
        "active" when !MediaOpen || !readiness.Started => T("连接语音中", "Connecting audio"),
        "active" when !audio.Listen => T("通话中 · 未收听", "In call · Not listening"),
        "active" when call.Bool("exhausted") => T("等待换钥后发言", "Waiting for new voice keys"),
        "active" => T("通话中", "In call"),
        _ => T("正在申请位置", "Requesting a place")
    };
    private string CallStatus()
    {
        var view = CurrentCall;
        if (view == null) return "";
        if (!view.Bool("formal")) return T("正在候场", "Waiting to join");
        var status = !readiness.Started && !routeSuspended && !view.Bool("interrupted") &&
            view.Str("status") is "preparing" or "waitingPermit" ? T("正在连接语音…", "Connecting audio…") : Phase(view);
        var elapsed = AudioService.Now - view.Num("sampledAt");
        var preparing = view.Rows("waiting").Where(w => !w.Bool("self") && w.Num("remaining") > elapsed).ToArray();
        if (preparing.Length > 0)
        {
            status += T($" · {preparing.Length} 人正在加入", $" · {preparing.Length} joining");
            if (preparing.Any(w => w.Bool("retrying"))) status += T("（重试中）", " (retrying)");
        }
        return status;
    }

    private void UpdateStageStatus()
    {
        if (stageName == null || stageStatus == null || stageMic == null || stageMicIcon == null || compactRoom == null) return;
        var live = MicLive;
        var status = CallStatus();
        var mic = live ? T("麦克风已开启", "Mic on") : CanMute ? MicPendingText.TrimStart(' ', '·') :
            T("麦克风已静音", "Mic muted");
        stageStatus.Text = status;
        stageMicIcon.Glyph = live ? "\uE720" : "\uEC54";
        stageMic.Text = mic;
        var compact = call.Bool("formal") ? $"{stageName.Text}  ·  {status}  ·  {mic}" : stageName.Text;
        if (compactRoom.Text == compact) return;
        compactRoom.Text = compact;
        ToolTipService.SetToolTip(compactRoom, compact);
    }

    private void UpdateDock()
    {
        RefreshVerificationControls();
        Owner.UpdateTrayStatus();
        if (call == null || !Online) return;
        var count = UnreadCount;
        if (roomUnread != count) RefreshLobby();
        if (micButton == null || listenButton == null || chatButton == null || leaveButton == null) return;
        var listen = audio.Listen && CurrentCall.Bool("listening");
        micButton.Update(MicAction, CanMute || CanOpenMic, CanMute ? "\uEC54" : "\uE720");
        listenButton.Update(listen ? T("停止收听", "Deafen") : T("收听", "Listen"),
            !changingListening && !routeSuspended && !call.Bool("interrupted") && call.Bool("formal"), listen ? "\uE74F" : "\uE767");
        bool chatOn = section == "stage" && stageColumns?.RightVisible == true;
        var chatLabel = chatOn ? T("收起聊天", "Hide chat") : T("聊天", "Chat");
        chatButton.Update(count == 0 ? chatLabel : $"{chatLabel} ({count})", call.Bool("formal"));
        leaveButton.Update(T("离开", "Leave"), true);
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
        preferChat = hideWideChat = false;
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
        stageName = stageStatus = stageMic = compactRoom = seatsHeading = null;
        stageMicIcon = null;
        micButton = listenButton = chatButton = leaveButton = null;
        audioNotice = null;
        audioAction = "";
        seatList = null;
        announcement = null;
        joiningPanel = null;
        stageCountdown = null;
        verificationShortcut = null;
        shownInvitation = null;
        shortcutCaption = null;
        seatsTab = chatTab = null;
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
        hideWideChat = stageColumns.Wide;
        SelectCallTab(false);
        chatButton?.Control.Focus(FocusState.Keyboard);
    }
    private void ShowChat()
    {
        if (call == null || !call.Bool("formal")) return;
        hideWideChat = false;
        preferChat = true;
        Navigate("stage");
        SelectCallTab(true);
        DispatcherQueue.TryEnqueue(() => { if (ChatVisible) composer?.Focus(FocusState.Keyboard); });
    }
    private void SelectCallTab(bool chat)
    {
        if (stageColumns == null || chatTab == null || seatsTab == null) return;
        var previous = stageColumns.RightVisible;
        preferChat = chat && call.Bool("formal");
        if (preferChat) hideWideChat = false;
        stageColumns.Fit(preferChat, hideWideChat || !call.Bool("formal"));
        FitNotices();
        if (previous != stageColumns.RightVisible && stageColumns.Host.IsLoaded && section == "stage")
            Reveal(stageColumns.Host, 5, 170);
        seatsTab.IsChecked = !preferChat;
        chatTab.IsChecked = preferChat;
        chatTab.IsEnabled = call.Bool("formal");
        if (preferChat) CheckRead();
        UpdateActivityTimer();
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
        bar.SizeChanged += (_, args) =>
        {
            var showLabels = args.NewSize.Width >= (english ? 414 : 374) * systemUI.TextScaleFactor;
            foreach (var action in actions)
            {
                action.Caption.Visibility = Visible(showLabels);
                ((Grid)action.Control.Content).ColumnSpacing = showLabels ? 7 : 0;
            }
        };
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
            var small = width < 510;
            stageName.FontSize = small ? 22 : 26;
            shade.Padding = new Thickness(small ? 16 : 24, 14, width * (small ? .3 : .36), 14);
            shade.Style = Design(small ? "ChirpNarrowCover" : "ChirpCover");
        };
        stageCountdown = RotationRing(24);
        AutomationProperties.SetAccessibilityView(stageCountdown, AccessibilityView.Raw);
        var lockIcon = Glyph("\uE72E", 11);
        lockIcon.Style = Design("ChirpQuietIcon");
        var keys = Identify(Tool(new Grid { Children = { stageCountdown, lockIcon } },
            T("房间与换钥", "Room and keys"), RoundDetails), "StageKeys");
        seatsTab = Identify(new ToggleButton { Content = T("成员", "People"), IsChecked = !preferChat }, "ShowPeople");
        chatTab = Identify(new ToggleButton { Content = T("聊天", "Chat"), IsChecked = preferChat }, "ShowChat");
        seatsTab.Click += (_, _) => SelectCallTab(false);
        chatTab.Click += (_, _) => SelectCallTab(true);
        var tabs = new Grid { ColumnSpacing = 8 };
        tabs.ColumnDefinitions.Add(new ColumnDefinition());
        tabs.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(chatTab, 1);
        foreach (var tab in new[] { seatsTab, chatTab })
        {
            tab.HorizontalAlignment = HorizontalAlignment.Stretch;
            tab.MinHeight = 36;
            tab.CornerRadius = new CornerRadius(9);
            tabs.Children.Add(tab);
        }
        seatsHeading = Heading(T("成员", "People"), 19);
        seatList = new Grid();
        seatList.Loaded += (_, _) => UpdateActivityTimer();
        seatList.Unloaded += (_, _) => UpdateActivityTimer();
        audioNotice = Identify(new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Warning }, "AudioNotice");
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
        verificationShortcut = new ContentControl { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
        var tools = new StackPanel
        {
            Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center,
            Children = { verificationShortcut, keys }
        };
        var toolbar = Line(new Grid { Children = { seatsHeading, tabs } }, trailing: tools);
        toolbar.SizeChanged += (_, args) =>
        {
            if (verificationShortcut?.Parent == tools) FitShortcut(args.NewSize.Width);
        };
        compactRoom = Heading("", 16);
        compactRoom.MaxLines = 1;
        compactRoom.TextTrimming = TextTrimming.CharacterEllipsis;
        compactRoom.Margin = new Thickness(16, 7, 16, 7);
        announcement = BuildSecurityStrip();
        var summary = Stack(cover, compactRoom, announcement.Bar);
        summary.Spacing = 0;
        // Clip the cover and the security strip together, flush with both pane edges.
        var header = new Border { CornerRadius = new CornerRadius(18), Child = summary };
        var controls = CallControls();
        var chatView = ChatView();
        static double MemberWidth(double width)
        {
            return width - Math.Clamp(Math.Round(width * .435), 294, 500);
        }
        var layout = stageColumns = new Columns(toolbar, people, chatView.Page, 662, MemberWidth, (controls, chatView.Editor));
        controls.SizeChanged += (_, _) => FitNotices();
        chatView.Editor.SizeChanged += (_, _) => FitNotices();
        layout.Host.Style = Design("ChirpLobbyCanvas");
        stagePage = Split(header, layout.Host);
        stagePage.Style = Design("ChirpLobbyCanvas");
        stagePage.RowSpacing = 0;
        stagePage.SizeChanged += (_, args) =>
        {
            if (layout != stageColumns) return;
            var height = args.NewSize.Height;
            var shortWindow = height < 494;
            var inset = args.NewSize.Width < 720 ? 12 : args.NewSize.Width < 820 ? 16 : 22;
            RenderSecurity();
            stagePage.Padding = new Thickness(inset, shortWindow ? 6 : 14, inset, 0);
            stagePage.RowSpacing = shortWindow ? 0 : 6;
            cover.Visibility = Visible(!shortWindow);
            cover.MinHeight = Math.Clamp(height * .17, 96, 148);
            compactRoom.Visibility = Visible(shortWindow);
        };
        layout.Host.SizeChanged += (_, _) =>
        {
            if (layout != stageColumns) return;
            tabs.Visibility = Visible(!layout.Wide);
            seatsHeading.Visibility = Visible(layout.Wide);
            var shortWindow = layout.Host.ActualHeight < 380;
            var pad = shortWindow ? 6 : 10;
            toolbar.Padding = new Thickness(0, pad, layout.Wide ? 10 : 0, pad);
            controls.Margin = new Thickness(0, shortWindow ? 4 : 10, layout.Wide ? 12 : 0, shortWindow ? 6 : 16);
            FitNotices();
            UpdateActivityTimer();
            UpdateDock();
            if (layout.RightVisible) CheckRead();
        };
        SelectCallTab(preferChat);
        RefreshStage();
        return stagePage;
    }
    // Smooth the small countdown and poll decoded audio while the stage is
    // visible. Room snapshots arrive about once a second and can miss a word.
    private readonly DispatcherTimer activityClock = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private void UpdateActivityTimer()
    {
        bool visible = !closed && section == "stage" && Owner.IsForeground &&
            seatList?.IsLoaded == true && stageColumns?.LeftVisible == true && call.Bool("formal") && !locking && !lockedByOS;
        if (!visible) activityClock.Stop();
        else if (!activityClock.IsEnabled) activityClock.Start();
    }

    private void ArrangeSeats()
    {
        if (seatList is not { Parent: Grid host } grid) return;
        int count = grid.Children.Count;
        if (count == 0 || host.ActualWidth <= 0) return;
        var gutter = stageColumns?.Wide == true && stageColumns.RightVisible ? 12 : 0;
        // A warning shares the scroll viewport with the roster. Reserve its
        // measured height, including any wrapped text, before sizing the rows.
        var notice = audioNotice is { IsOpen: true } ? audioNotice : null;
        if (notice != null) notice.Margin = new Thickness(0, 0, gutter, 0);
        var top = notice == null ? 4 : 10;
        var height = host.MinHeight - (notice?.ActualHeight ?? 0);
        var gap = count > 6 || height < 240 ? 8 : 12;
        var width = host.ActualWidth - gutter;
        var minimum = count > 6 ? 116 : 139;
        int capacity = Math.Clamp((int)((width + gap) / (minimum * systemUI.TextScaleFactor + gap)), 1, 5);
        int rows = (count + capacity - 1) / capacity;
        // Balance the rows (four people at a three-column width form a 2×2 grid).
        int columns = (count + rows - 1) / rows;
        grid.MaxWidth = columns * 250 + (columns - 1) * gap;
        grid.Margin = new Thickness(0, top, gutter, 6);
        grid.VerticalAlignment = VerticalAlignment.Center;
        grid.RowSpacing = grid.ColumnSpacing = gap;
        while (grid.RowDefinitions.Count > rows) grid.RowDefinitions.RemoveAt(grid.RowDefinitions.Count - 1);
        while (grid.RowDefinitions.Count < rows) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        double minHeight = Math.Clamp(Math.Floor((height - top - 8 + gap) / rows) - gap, 0, 188);
        foreach (var row in grid.RowDefinitions) row.MinHeight = minHeight;
        var dense = minHeight < 128 || width / columns < 138;
        var tiny = minHeight < 92;
        foreach (var seat in seats.Values)
        {
            // Keep the same controls, focus and speaking ring as the grid changes density.
            seat.Portrait.Height = tiny ? Math.Clamp(minHeight - 48, 28, 34) : dense ? 40 : minHeight < 160 ? 58 : 70;
            seat.Title.FontSize = dense ? 14 : 16;
            seat.Microphone.FontSize = seat.Speaker.FontSize = tiny ? 14 : 16;
            seat.Body.Spacing = tiny ? 2 : dense ? 3 : 8;
            seat.Body.Margin = tiny ? new Thickness(4, 2, 4, 2) :
                dense ? new Thickness(6, 4, 6, 4) : new Thickness(10, 11, 10, 14);
        }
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

    private Grid SeatPortrait(JsonNode row, Border ring, double size)
    {
        if (row.Bool("formal") && systemUI.AnimationsEnabled)
            ring.OpacityTransition = new ScalarTransition { Duration = TimeSpan.FromMilliseconds(120) };
        var face = row.Bool("confirmed") ? Portrait(row, size) : new PersonPicture { Width = size, Height = size };
        return new Grid { Width = size + 10, Height = size + 10, VerticalAlignment = VerticalAlignment.Center, Children = { face, ring } };
    }

    private sealed record Seat(Border Card, StackPanel Body, Viewbox Portrait, TextBlock Title, Button Info,
        Border Ring, FontIcon Microphone, FontIcon Speaker, StackPanel Voice, TextBlock Volume)
    {
        internal (bool Speaking, bool? Mic, bool? Listening, bool Pending, double Volume)? Shown;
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
        var portrait = new Viewbox { Child = SeatPortrait(row, ring, 60), Height = 70 };
        var body = Stack(portrait, title, status);
        body.VerticalAlignment = VerticalAlignment.Center;
        var info = Identify(MemberInfoButton(id, MemberName(row)), "PeerDevice_" + id);
        info.HorizontalAlignment = HorizontalAlignment.Right;
        info.VerticalAlignment = VerticalAlignment.Top;
        info.Margin = new Thickness(4);
        var platform = Identify(PlatformBadge(row, compact: true, subtle: true), "PeerPlatform_" + id);
        platform.Visibility = Visible(row.Bool("confirmed"));
        platform.VerticalAlignment = VerticalAlignment.Top;
        platform.Margin = new Thickness(10);
        var card = Identify(new Border
        {
            Style = Design("ChirpVoiceSeat"), ContextFlyout = info.ContextFlyout,
            Child = new Grid { Children = { body, platform, info } }
        }, "PeerSeat_" + id);
        body.Tapped += (_, _) => info.ContextFlyout?.ShowAt(info);
        // Resolve theme changes before animating the next speaking transition.
        card.Loaded += (_, _) =>
        {
            if (systemUI.AnimationsEnabled)
                card.BackgroundTransition = new BrushTransition { Duration = TimeSpan.FromMilliseconds(135) };
        };
        card.Unloaded += (_, _) => card.BackgroundTransition = null;
        return new Seat(card, body, portrait, title, info, ring, mic, speaker, voice, volume);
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
        var shown = (speaking, mic, listening, self && !live && CanMute, volume);
        if (!refresh && seat.Shown == shown) return;
        seat.Shown = shown;
        seat.Voice.Visibility = Visible(speaking && volume > 0);
        seat.Volume.Visibility = Visible(volume != 100);
        seat.Volume.Style = Design(volume == 0 ? "ChirpAmberText" : "ChirpAccent");
        seat.Volume.Text = volume == 0 ? T("本机静音", "Muted here") : $"{volume:0}%";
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
        seatsHeading.Text = T($"成员 · {count}", $"People · {count}");
        seatsTab!.Content = seatsHeading.Text;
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
            seat.Title.Text = row.Bool("confirmed") ? MemberName(row) + (self ? T(" · 我", " · You") : "") :
                T("正在确认身份", "Confirming identity");
            ShowActivity(seat, view, now, true);
        }
        foreach (var key in seats.Keys.Where(k => !present.Contains(k)).ToArray())
        {
            seatList.Children.Remove(seats[key].Card);
            seats.Remove(key);
            seatsChanged = true;
        }
        if (seatsChanged) ArrangeSeats();
        chatTab!.Content = UnreadCount == 0 ? T("聊天", "Chat") : T($"聊天 ({UnreadCount})", $"Chat ({UnreadCount})");
        if (chatTab.IsEnabled != call.Bool("formal")) SelectCallTab(preferChat);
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
        Action? update = null, Func<bool>? canConfirm = null, Func<bool>? current = null, bool danger = false, string? dismiss = null)
    {
        if (Entry == "" || roomDialog != null) return false;
        var entry = Entry;
        var owner = sessionNumber;
        var box = roomDialog = Dialogs.Box(XamlRoot, title, content,
            dismiss ?? (action == "" ? T("关闭", "Close") : T("取消", "Cancel")), action, false, danger: danger);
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
