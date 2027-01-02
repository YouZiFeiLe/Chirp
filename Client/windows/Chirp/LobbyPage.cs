using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace Chirp;

public sealed partial class MainPage
{
    private ListView? roomList;
    private Grid? lobbyPage;
    private LobbyNavigation? lobbyNavigation;
    private sealed record RoomPanes(StackPanel Header, TextBlock Title, Button Home, Grid Detail, Grid Page);
    private RoomPanes? roomPanes;
    private Columns? roomColumns;
    private ContentControl? roomDetail;
    private TextBlock? roomCount;
    private string selectedRoom = "", lobbySignature = "";
    private string roomDetailStamp = "", roomDetailId = "";
    private readonly WorkspaceList roomRows = new();
    private FrameworkElement? noRooms;
    private int roomUnread;
    private bool renderingRooms;
    private EntryAttempt? joining;
    private RejoinMute? rejoinMute;
    private sealed class EntryAttempt(int login, string target, string previous, bool open)
    {
        internal readonly string Id = Guid.NewGuid().ToString("N");
        internal readonly int Login = login;
        internal readonly string Target = target;
        internal readonly string Previous = previous;
        internal bool Open = open;
        internal bool Cancelled, Reserving, Reporting;
        internal long ReturnNumber;
        internal JsonNode? Snapshot;
        internal CallMicrophone? Receipt;
        internal bool WantsMic => Receipt?.Wanted ?? Open;
        internal string Entry => Receipt?.Entry ?? Snapshot.Str("entry");
        internal void Revoke()
        {
            Open = false;
            Receipt?.Mute();
        }
    }
    // The desktop always has a room directory. In a call the user can hide
    // the conversation, giving all its space to the people in the room.
    private sealed class Columns
    {
        private readonly Grid right;
        private readonly Grid? editor;
        private readonly Func<double, double> leftWidth;
        private readonly ColumnDefinition lead = new(), tail = new();
        internal readonly Grid Host = new() { Style = Design("ChirpRoomWorkspace") };
        internal bool RightVisible => right.Visibility == Visibility.Visible;
        internal double CallBarHeight => editor == null ? 0 : Host.RowDefinitions[2].ActualHeight;

        internal Columns(FrameworkElement header, FrameworkElement left, Grid right,
            Func<double, double> leftWidth, (Grid Controls, Grid Editor)? callBar = null)
        {
            this.right = right;
            this.leftWidth = leftWidth;
            Host.ColumnDefinitions.Add(lead);
            Host.ColumnDefinitions.Add(tail);
            Host.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Host.RowDefinitions.Add(new RowDefinition());
            Host.Children.Add(header);
            Grid.SetRow(left, 1);
            Host.Children.Add(left);
            Grid.SetColumn(right, 1);
            Grid.SetRowSpan(right, 2);
            Host.Children.Add(right);
            if (callBar is { } bar)
            {
                editor = bar.Editor;
                // Bottom-align call controls and the last line of a growing draft.
                Host.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                Grid.SetRow(bar.Controls, 2);
                Grid.SetColumn(editor, 1);
                Grid.SetRow(editor, 2);
                Host.Children.Add(bar.Controls);
                Host.Children.Add(editor);
                right.Style = editor.Style = Design("ChirpWideChatPane");
            }
            else
            {
                right.Style = Design("ChirpLobbyCanvas");
                right.BorderThickness = new Thickness(1, 0, 0, 0);
            }
            Host.SizeChanged += (_, _) => MeasureColumns();
            MeasureColumns();
        }

        internal void ShowChat(bool visible)
        {
            if (editor == null || RightVisible == visible) return;
            right.Visibility = editor.Visibility = Visible(visible);
            MeasureColumns();
        }

        private void MeasureColumns()
        {
            var width = Host.ActualWidth - Host.BorderThickness.Left - Host.BorderThickness.Right;
            lead.Width = RightVisible ? new GridLength(Math.Max(0, leftWidth(width))) : new GridLength(1, GridUnitType.Star);
            tail.Width = RightVisible ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        }
    }

    private static TextBox SearchBox(string prompt, string help)
    {
        var input = new TextBox
        {
            PlaceholderText = prompt, MaxLength = 180, IsSpellCheckEnabled = false, IsTextPredictionEnabled = false
        };
        Label(input, help);
        return input;
    }
    private static Grid SearchField(TextBox input)
    {
        input.Padding = new Thickness(38, 9, 8, 9);
        var icon = Glyph("\uE721", 16);
        icon.Style = Design("ChirpToolIcon");
        icon.HorizontalAlignment = HorizontalAlignment.Left;
        icon.VerticalAlignment = VerticalAlignment.Center;
        icon.Margin = new Thickness(13, 0, 0, 0);
        icon.IsHitTestVisible = false;
        var field = new Grid { Visibility = input.Visibility, Children = { input, icon } };
        input.RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => field.Visibility = input.Visibility);
        return field;
    }
    private static Grid CanvasPage(Grid page)
    {
        page.RowSpacing = 20;
        page.Padding = new Thickness(26, 22, 26, 24);
        return page;
    }
    private sealed record LobbyNavigation(Grid Brand, StackPanel Header, Grid Footer, Grid CallHost, ContentControl ReturnProgress, Button Friends, Button Admin,
        InfoBadge AdminBadge, InfoBadge ProfileBadge, TextBlock Site, Button Profile, Button Settings, ContentControl Portrait, TextBlock Name);

    private LobbyNavigation LobbyLinks()
    {
        Button Link(string target, string label, FrameworkElement content, string id)
        {
            var button = Identify(new Button { Content = content, Style = Design("ChirpLobbyLink") }, id);
            AutomationProperties.SetName(button, label);
            button.Click += (_, _) => Navigate(target);
            return button;
        }
        Button Destination(string target, string title, string glyph, InfoBadge? badge, string id)
        {
            var icon = Glyph(glyph, 18);
            icon.Style = Design("ChirpToolIcon");
            var caption = Text(title, 15);
            caption.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
            var button = Link(target, title, Line(caption, icon, badge), id);
            button.MinHeight = 44;
            return button;
        }

        var mark = new Image { Style = Design("ChirpLobbyMark") };
        AutomationProperties.SetAccessibilityView(mark, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var site = Secondary("", 12);
        site.MaxLines = 1;
        site.TextTrimming = TextTrimming.CharacterEllipsis;
        var wordmark = Stack(Heading("Chirp", 23), site);
        wordmark.Spacing = 0;
        var brand = Line(wordmark, mark);
        brand.Margin = new Thickness(10, 0, 8, 12);
        var due = new InfoBadge { Value = 1 };
        var friends = Destination("friends", T("好友", "Friends"), "\uE716", null, "LobbyFriends");
        var admin = Destination("admin", T("空间管理", "Administration"), "\uEA18", due, "LobbyAdmin");
        var divider = Rule();
        divider.Margin = new Thickness(8, 9, 8, 0);
        var header = Stack(brand, friends, admin, divider);
        header.Spacing = 3;

        var portrait = new ContentControl { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
        var name = Text("", 15, "ChirpHeading");
        name.MaxLines = 1;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var identity = Stack(name, Secondary(T("我的账号", "My account"), 12));
        identity.Spacing = 2;
        var reviews = new InfoBadge();
        var profile = Link("profile", T("我的账号", "My account"), Line(identity, portrait, reviews), "LobbyProfile");
        profile.Padding = new Thickness(8, 6, 8, 6);
        var settings = Identify(Tool("\uE713", SystemSettingsTitle, () =>
        {
            Navigate("settings");
            return Task.CompletedTask;
        }), "LobbySettings");
        var account = Line(profile, trailing: settings);
        account.Margin = new Thickness(0, 8, 5, 10);
        var progress = new ContentControl { IsTabStop = false, Visibility = Visibility.Collapsed,
            HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var callHost = new Grid { Children = { ReturnCall, progress } };
        var footer = Split(callHost, account);
        footer.RowSpacing = 0;
        footer.Margin = new Thickness(4, 0, 4, 0);
        footer.Style = Design("ChirpRoomPane");
        footer.BorderThickness = new Thickness(0, 1, 0, 0);
        callHost.Margin = new Thickness(0, 6, 0, 0);
        lobbyNavigation = new(brand, header, footer, callHost, progress, friends, admin, due, reviews, site, profile, settings, portrait, name);
        UpdateWorkspaceIdentity();
        UpdateAccountBadges();
        return lobbyNavigation;
    }

    private void UpdateWorkspaceIdentity()
    {
        if (lobbyNavigation is not { } nav) return;
        var profile = Online ? lobby?["profile"] ?? me : null;
        string origin = Online ? (state?["site"]).Str("origin") : "";
        nav.Site.Text = origin.StartsWith("https://", StringComparison.Ordinal) ? origin[8..] : origin;
        nav.Site.Visibility = Visible(nav.Site.Text.Length != 0);
        ToolTipService.SetToolTip(nav.Site, origin);
        nav.Name.Text = profile == null ? "" : MemberName(profile);
        Label(nav.Profile, T($"我的账号 · {nav.Name.Text}\n{origin}", $"My account · {nav.Name.Text}\n{origin}"));
        string key = profile == null ? "" : $"{profile.Str("account")}/{profile.Str("avatar")}/{nav.Name.Text}";
        if (Equals(nav.Portrait.Tag, key)) return;
        nav.Portrait.Tag = key;
        nav.Portrait.Content = profile == null ? null : Portrait(profile, 38);
    }

    // The directory, account and call shortcut stay mounted when the right page changes.
    private Grid WorkspaceView()
    {
        if (lobbyPage == null) BuildRooms();
        var links = lobbyNavigation!;
        links.Friends.Style = Design(section == "friends" ? "ChirpSelectedLink" : "ChirpLobbyLink");
        links.Admin.Style = Design(section == "admin" ? "ChirpSelectedLink" : "ChirpLobbyLink");
        links.Profile.Style = Design(section == "profile" ? "ChirpSelectedLink" : "ChirpLobbyLink");
        links.Settings.Style = Design(section == "settings" ? "ChirpSelectedTool" : "ChirpTool");
        var host = roomPanes!.Page;
        FrameworkElement? page = section switch
        {
            "stage" => StageView(), "admin" => AdministrationView(), "friends" => FriendsView(),
            "profile" => ProfileView(), "settings" => SettingsView(), _ => null
        };
        if (page == null || !host.Children.Contains(page))
        {
            host.Children.Clear();
            if (page != null) host.Children.Add(page);
        }
        RefreshLobby(true);
        return lobbyPage!;
    }

    private void BuildRooms()
    {
        var heading = Heading(T("语音房间", "Voice rooms"), 16);
        heading.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        roomCount = Secondary("", 14);
        // The heading announces the count together with its label.
        AutomationProperties.SetAccessibilityView(roomCount, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var caption = Line(roomCount, heading);
        caption.ColumnSpacing = 8;
        roomList = Identify(ListBoxView(T("房间列表", "Room list")), "RoomDirectory");
        roomList.ItemContainerStyle = Design("ChirpRoomItem");
        roomList.Resources["ListViewItemCornerRadius"] = new CornerRadius(12);
        roomList.SelectionMode = ListViewSelectionMode.Single;
        roomList.IsItemClickEnabled = true;
        roomList.SizeChanged += (sender, args) =>
        {
            // The list can briefly collapse to zero when the window is resized.
            // Check the selection once the new viewport has been arranged.
            if (args.NewSize.Height <= 0 ||
                args.PreviousSize.Height > 0 && args.NewSize.Height >= args.PreviousSize.Height) return;
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
            {
                if (ReferenceEquals(sender, roomList) && roomList is { IsLoaded: true, SelectedItem: { } selected })
                    roomList.ScrollIntoView(selected);
            });
        };
        roomList.SelectionChanged += (_, _) =>
        {
            if (!renderingRooms && section == "rooms" && roomList.SelectedItem is FrameworkElement { Tag: string id })
            {
                if (selectedRoom != id) CancelRoomCheck();
                selectedRoom = id;
                ShowRoomDetail();
            }
        };
        roomList.ItemClick += (_, args) =>
        {
            if (args.ClickedItem is not FrameworkElement { Tag: string id }) return;
            if (id == call.Str("room"))
            {
                Navigate("stage");
                return;
            }
            InspectRoom(id);
        };
        roomList.ContainerContentChanging += (_, args) =>
        {
            args.ItemContainer.ContextFlyout = !args.InRecycleQueue && args.Item is FrameworkElement { Tag: string id } item
                ? RoomMenu(item, id) : null;
        };
        // ListViewItem handles its own pointer gestures. Only a double tap
        // inside the selected container may use the same path as JoinRoom.
        roomList.AddHandler(DoubleTappedEvent, new DoubleTappedEventHandler(async (_, args) =>
        {
            if (section != "rooms" || roomList.SelectedItem is not FrameworkElement { Tag: string id } item ||
                roomList.ContainerFromItem(item) is not ListViewItem container) return;
            for (var target = args.OriginalSource as DependencyObject; target != null; target = VisualTreeHelper.GetParent(target))
            {
                if (target != container) continue;
                args.Handled = true;
                await Run(() => OpenRoom(id));
                return;
            }
        }), true);
        roomDetail = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        static ScrollViewer Placeholder(StackPanel message)
        {
            message.VerticalAlignment = VerticalAlignment.Center;
            var host = Scroll(new Grid { Children = { message } });
            host.VerticalContentAlignment = VerticalAlignment.Stretch;
            return host;
        }
        noRooms = Identify(Placeholder(EmptyState(Gull.Friends, T("暂时没有房间", "No rooms yet"),
            T("管理员创建房间后，会显示在这里。", "Rooms created by the administrator will appear here."),
            Identify(QuietButton(T("刷新房间", "Refresh rooms"), Refresh, "\uE72C"), "RefreshEmptyRooms"))), "NoRooms");
        var content = new Grid { Children = { roomList } };
        var links = LobbyLinks();
        var master = new Grid { Children = { content, links.Footer } };
        master.RowDefinitions.Add(new RowDefinition());
        master.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetRow(links.Footer, 1);
        master.Padding = new Thickness(12, 0, 12, 0);
        var refresh = Identify(Tool("\uE72C", T("刷新大厅", "Refresh lobby"), Refresh), "RefreshRooms");
        var home = Identify(QuietButton(T("主页", "Home"), () =>
        {
            Navigate("rooms");
            return Task.CompletedTask;
        }, "\uE80F"), "StageLobby");
        home.Padding = new Thickness(7, 4, 7, 4);
        Label(home, T("返回房间主页", "Back to room overview"));
        var toolbar = new StackPanel { Orientation = Orientation.Horizontal, Children = { home, refresh } };
        var title = Line(caption, trailing: toolbar);
        title.ColumnSpacing = 0;
        title.Margin = new Thickness(9, 0, 0, 0);
        var header = Stack(links.Header, title);
        var page = new Grid();
        var detailPane = new Grid { Children = { roomDetail, page } };
        roomPanes = new(header, heading, home, detailPane, page);
        detailPane.Children.Add(noRooms);
        header.Spacing = 10;
        master.RowSpacing = 7;
        roomColumns = new Columns(header, master, detailPane, width => Math.Clamp(Math.Round(width * .245), 268, 304));
        lobbyPage = roomColumns.Host;
        lobbyPage.Style = Design("ChirpRoomPane");
    }

    private void FitRoomPanes()
    {
        if (roomPanes is not { } panes || roomDetail == null) return;
        var overview = section == "rooms";
        panes.Home.Visibility = Visible(!overview);
        panes.Header.Padding = new Thickness(12, Math.Max(Owner.CaptionHeight, 20), 12, 8);
        panes.Detail.Padding = new Thickness(0, Owner.CaptionHeight, 0, 0);
        roomDetail.Visibility = Visible(overview);
        panes.Page.Visibility = Visible(!overview);
        noRooms!.Visibility = Visible(overview && roomList!.Items.Count == 0);
        PlaceEntryNotice();
    }

    private string RoomName(string id) => lobby.Rows("rooms").FirstOrDefault(x => x.Str("room") == id).Str("name") is { Length: > 0 } name ? name : id;
    private string Occupancy(JsonNode room)
    {
        long count = room.List("members").Count, pending = room.Num("waiting"), max = room.Num("capacity");
        return T($"{count} 人在房间 · {pending} 人候场 · 余 {Math.Max(0, max - count - pending)} 位",
            $"{count} in room · {pending} waiting · {Math.Max(0, max - count - pending)} free");
    }
    private void RefreshLobby(bool force = false)
    {
        if (roomList == null || roomCount == null || roomPanes is not { } panes || !Online) return;
        var rows = lobby.List("rooms");
        var window = lobby?["maintenance"];
        var signature = $"{rows.ToJsonString()}|{Entry}|{call.Bool("formal")}|{call.List("peers").Count}|{window.Bool("active")}|{window.Num("end")}|{window.Num("end") > UnixNow}|{joining?.Target}|{exchange != null}|{UnreadCount}";
        if (!force && signature == lobbySignature) return;
        lobbySignature = signature;
        roomUnread = UnreadCount;
        var results = RoomResult.From(rows);
        var current = call.Str("room");
        var chosen = RoomResult.Select(results, section == "stage" ? current : selectedRoom, current);
        if (selectedRoom != chosen)
        {
            CancelRoomCheck();
            selectedRoom = chosen;
        }
        renderingRooms = true;
        try
        {
            roomCount.Text = $"·  {results.Length}";
            AutomationProperties.SetName(panes.Title, $"{panes.Title.Text}  {roomCount.Text}");
            roomList.Visibility = Visible(results.Length != 0);
            roomRows.Apply(roomList, results, r => r.Id, PresentRoom);
            var selected = section switch
            {
                "stage" => roomRows.Get(current), "rooms" => roomRows.Get(selectedRoom), _ => null
            };
            if (!ReferenceEquals(roomList.SelectedItem, selected)) roomList.SelectedItem = selected;
        }
        finally { renderingRooms = false; }
        FitRoomPanes();
        if (section == "rooms") ShowRoomDetail();
    }
    private void PresentRoom(RoomResult result, ListRow row)
    {
        var room = result.Room;
        var active = result.Id == call.Str("room");
        var capacity = result.Capacity;
        var preview = result.Members.Length > 2 ? 2 : result.Members.Length;
        var names = string.Join(english ? ", " : "、", result.Members.Take(preview));
        if (result.Members.Length > preview) names += T($" 等{result.Members.Length}人", $" +{result.Members.Length - preview}");
        var waiting = capacity.Waiting == 0 ? "" : T($"{capacity.Waiting} 人候场", $"{capacity.Waiting} waiting");
        var details = active ? (UnreadCount > 0 ? T($"{UnreadCount} 条未读", $"{UnreadCount} unread") :
            call.Bool("formal") ? T($"成员 · {call.List("peers").Count}", $"People · {call.List("peers").Count}") : T("暂时无法收听", "No audio yet")) :
            capacity.Occupied == 0 ? T("暂无成员", "No members") :
            string.Join(" · ", new[] { waiting, names }.Where(s => s.Length > 0));
        var status = active ? (call.Bool("formal") ? T("通话中", "In call") : T("候场中", "Waiting")) :
            capacity.HoldsPlace ? T("已留位", "Held") :
            !capacity.CanRequest ? T("已满", "Full") : $"{capacity.Occupied}";
        var stamp = $"{room.Str("name").Length}:{room.Str("name")}|{details}|{status}|{room.Bool("password")}|{capacity}";
        if (row.Stamp == stamp) return;
        row.Stamp = stamp;
        var title = Text(room.Str("name"), 15, "ChirpHeading");
        var subtitle = Secondary(details);
        title.MaxLines = subtitle.MaxLines = 1;
        title.TextTrimming = subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
        var text = Stack(title, subtitle);
        text.Spacing = 2;
        var picture = new Grid { Children = { Thumbnail(SceneFor(result.Id), 40) }, VerticalAlignment = VerticalAlignment.Center };
        if (room.Bool("password")) picture.Children.Add(new Border { Style = Design("ChirpRoomLock"), Child = CoverIcon("\uE72E", 10) });
        Border? label = null;
        if (active || capacity.HoldsPlace) label = Pill(status, Tone.Mint);
        else if (!capacity.CanRequest) label = Pill(status, Tone.Amber);
        else if (capacity.Occupied > 0)
        {
            var people = Glyph("\uE716", 12);
            people.Style = Design("ChirpToolIcon");
            var amount = Line(Text(status, 12, "ChirpAccent"), people);
            amount.ColumnSpacing = 4;
            label = new Border { Style = Design("ChirpPill"), Child = amount };
        }
        if (label != null) label.Padding = new Thickness(7, 3, 7, 3);
        var card = Line(text, picture, label);
        card.ColumnSpacing = 9;
        card.Padding = new Thickness(10, 9, 10, 9);
        Identify(row.Host, "Room_" + result.Id);
        row.Host.Content = card;
        var access = room.Bool("password") ? T("需要密码", "Password required") : T("无需密码", "No password");
        Label(row.Host, $"{room.Str("name")} · {access}\n{details}\n{Occupancy(room)}");
    }
    private void InspectRoom(string id)
    {
        if (!Online || id.Length == 0) return;
        if (selectedRoom != id) CancelRoomCheck();
        selectedRoom = id;
        if (section != "rooms") Navigate("rooms");
        if (roomList != null && roomRows.Get(id) is { } selected && !ReferenceEquals(roomList.SelectedItem, selected))
            roomList.SelectedItem = selected;
        ShowRoomDetail();
    }

    private bool MayJoin(JsonNode room) =>
        !(lobby?["maintenance"]).Bool("active") && RoomCapacity.From(room).CanRequest
        && joining == null && exchange == null && (call == null || call.Bool("formal"));

    private string JoinRoomLabel => T("加入房间", "Join room");

    private MenuFlyout RoomMenu(FrameworkElement item, string id)
    {
        var menu = new MenuFlyout { MenuFlyoutPresenterStyle = Design("ChirpActionMenu") };
        var enter = Identify(new MenuFlyoutItem { MinHeight = 40 }, "EnterRoom_" + id);
        menu.Items.Add(enter);
        bool current = false;
        bool Available() => Online && roomRows.Get(id) == item &&
            current == (call.Str("room") == id) && lobby.Rows("rooms").FirstOrDefault(r => r.Str("room") == id) is { } room &&
            (current || MayJoin(room));
        menu.Opening += (_, _) =>
        {
            current = call.Str("room") == id;
            enter.Text = current ? T("返回通话", "Return to call") : JoinRoomLabel;
            enter.Icon = Glyph("\uE717");
            enter.IsEnabled = Available();
        };
        enter.Click += async (_, _) =>
        {
            // A right click need not select the row. Bind preflight to the
            // original target even if the lobby changed while the menu was open.
            if (roomList == null || !Available()) return;
            if (section != "rooms" && !current) InspectRoom(id);
            roomList.SelectedItem = item;
            await Run(() => OpenRoom(id));
        };
        return menu;
    }

    private void ShowRoomDetail()
    {
        if (roomDetail == null) return;
        PlaceEntryNotice();
        var room = lobby.Rows("rooms").FirstOrDefault(x => x.Str("room") == selectedRoom);
        if (room is null)
        {
            roomDetailStamp = roomDetailId = "";
            roomDetail.Content = null;
            return;
        }
        var id = room.Str("room");
        var current = call.Str("room") == id;
        var maintenance = (lobby?["maintenance"]).Bool("active");
        var timing = maintenance ? MaintenanceTiming() : "";
        var attempt = joining is { Reporting: true } active && active.Target == id ? active : null;
        var mutedReturn = rejoinMute?.Matches(state, id) == true;
        var stamp = $"{room.ToJsonString()}|{Entry}|{call.Bool("formal")}|{routeSuspended}|{mutedReturn}|{maintenance}|{timing}|{exchange != null}|{joining != null}|{attempt?.Id}|{attempt?.Reserving}|{attempt?.WantsMic}|{attempt?.Cancelled}";
        if (roomDetailStamp == stamp) return;
        bool same = roomDetailId == id;
        var focused = same ? FocusedItem(roomDetail) : "";
        var offset = same && roomDetail.Content is ScrollViewer previous ? previous.VerticalOffset : 0;
        roomDetailStamp = stamp;
        roomDetailId = id;
        var capacity = RoomCapacity.From(room);
        var members = room.Rows("members").ToArray();
        var protectedRoom = room.Bool("password");
        var cover = LobbyCover(room, capacity);
        var button = attempt != null ? CancelEntryButton(attempt) : ActionButton(current ? T("返回通话", "Return to call") :
            protectedRoom ? T("输入房间密码", "Enter password") :
            call != null ? T("切换到此房间", "Switch to this room") : JoinRoomLabel,
            async () =>
            {
                if (selectedRoom != id || roomDetailStamp != stamp) return;
                await OpenRoom(id);
            }, true, protectedRoom && !current ? "\uE72E" : call != null && !current ? "\uE8AB" : "\uE717");
        var canJoin = MayJoin(room);
        if (attempt == null)
        {
            Identify(button, "JoinRoom");
            button.IsEnabled = current || canJoin;
        }
        if (focused == "JoinRoom" && attempt != null) focused = "CancelEntry";
        else if (focused == "CancelEntry" && attempt == null) focused = "JoinRoom";
        button.MinHeight = 42;
        button.MinWidth = 148;
        button.HorizontalAlignment = HorizontalAlignment.Right;

        var amount = Text($"{capacity.Occupied} / {capacity.Total}", 14,
            capacity.CanRequest ? "ChirpHeading" : "ChirpAmberText");
        var capacityTitle = Line(Secondary(T("房间容量", "Room capacity"), 14), trailing: amount);
        var meter = SeatMeter(capacity);
        meter.Margin = new Thickness(0, 0, 0, 7);
        string hint = attempt != null ? EntryStatus(attempt) : current ? (call.Bool("formal") ? T("你正在此房间通话。", "You're in this call.") : T("你正在此房间候场。", "You're waiting to join this room.")) :
            canJoin && routeSuspended ? T("声音已暂停，加入后麦克风将保持静音。", "Audio is paused. Your mic will stay muted when you join.") :
            canJoin && call != null ? T("切换前会请你确认。接通新房间后默认开麦。", "You’ll confirm before switching. Your mic turns on when connected.") :
            canJoin && mutedReturn ? T("重新加入后保持静音，可在通话中开麦。", "You’ll rejoin muted. You can unmute in the call.") :
            canJoin ? T("语音接通后默认开麦，候场期间不会采集声音。", "Your mic turns on when audio connects. It stays off while you wait.") :
            maintenance ? T($"暂停加入房间和发送新附件。{timing}。", $"Room entry and new uploads are paused. {timing}.") :
            exchange != null ? T("请先结束正在进行的核验。", "Finish the current verification first.") :
            !capacity.CanRequest ? T("房间已满，有空位后再加入。", "This room is full. Join when a place opens up.") :
            joining is { ReturnNumber: > 0 } ? T("如要加入此房间，请先取消原房间的重连。", "Stop reconnecting to your previous room to join this one.") :
            joining != null ? EntryStatus(joining) :
            T("请先取消原房间的候场申请。", "Cancel the current room request first.");
        var micIcon = mutedReturn || routeSuspended ? "\uEC54" : "\uE720";
        var icon = Glyph(current ? "\uE717" : canJoin ? micIcon : "\uE946", 16);
        var caution = attempt == null && !current && (maintenance || !capacity.CanRequest);
        icon.Style = Design(caution ? "ChirpAmberIcon" : "ChirpQuietIcon");
        var note = Line(Text(hint, 14, caution ? "ChirpAmberText" : attempt == null ? "ChirpSecondary" : "ChirpHeading"),
            attempt == null ? icon : new ProgressRing { Width = 18, Height = 18, IsActive = true });
        if (attempt != null) AutomationProperties.SetLiveSetting(note, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        else if (canJoin && !current) AutomationProperties.SetHelpText(button, hint);
        note.ColumnSpacing = 8;
        note.VerticalAlignment = VerticalAlignment.Center;
        var actions = Stack(capacityTitle, meter, Line(note, trailing: button));
        actions.Spacing = 8;
        var card = Stack(cover, actions);
        card.Spacing = 0;
        var panel = new Border { Style = Design("ChirpPanel"), CornerRadius = new CornerRadius(19), Child = card };
        var directory = Stack(Heading(T("房间成员", "In the room"), 19),
            RoomMembers(members, canJoin && !current && capacity.Waiting == 0));
        directory.Spacing = 14;
        var detail = Stack(panel, directory);
        detail.MaxWidth = 880;
        var host = Scroll(new Grid { Children = { detail } });
        detail.Margin = new Thickness(28, 18, 28, 24);
        detail.Spacing = 26;
        actions.Padding = new Thickness(24, 17, 24, 19);
        detail.SizeChanged += (_, args) =>
        {
            var ratio = members.Length > 6 ? .25 : .295;
            cover.MinHeight = Math.Clamp(args.NewSize.Width * ratio, 172, 242);
        };
        if (offset > 0 || focused.Length != 0)
        {
            host.Loaded += Restore;
            void Restore(object sender, RoutedEventArgs args)
            {
                host.Loaded -= Restore;
                if (!ReferenceEquals(roomDetail?.Content, host) || roomDetailStamp != stamp) return;
                if (offset > 0) host.ChangeView(null, offset, null, true);
                if (section == "rooms") RestoreItem(host, focused);
            }
        }
        roomDetail.Content = host;
        if (!same && roomDetail.IsLoaded) Reveal(host, 6, 190);
    }

    private static FontIcon CoverIcon(string glyph, double size)
    {
        var icon = Glyph(glyph, size);
        icon.Style = Design("ChirpCoverIcon");
        return icon;
    }

    private Border LobbyCover(JsonNode room, RoomCapacity capacity)
    {
        static Grid LabelOnCover(string title, string symbol, double size = 14)
        {
            var row = Line(Text(title, size, "ChirpOnCover"), CoverIcon(symbol, size));
            row.ColumnSpacing = 7;
            return row;
        }

        var home = room.Bool("default");
        var badge = new Border
        {
            Style = Design("ChirpCoverTag"),
            Child = LabelOnCover(home ? T("默认房间", "Default room") : T("语音房间", "Voice room"),
                home ? "\uE80F" : "\uE767", 12)
        };
        var name = Text(room.Str("name"), 31, "ChirpOnCover");
        name.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
        name.IsTextSelectionEnabled = true;
        AutomationProperties.SetHeadingLevel(name, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2);
        var hero = Stack(badge, name);
        hero.Spacing = 10;
        hero.VerticalAlignment = VerticalAlignment.Center;
        if (room.Str("description") is { Length: > 0 } description)
        {
            var copy = Text(description, 15, "ChirpOnCover");
            copy.IsTextSelectionEnabled = true;
            hero.Children.Add(copy);
        }
        var people = capacity.Joined == 0 ? T("暂无成员", "No members") : T($"{capacity.Joined} 人在房间", $"{capacity.Joined} in room");
        if (capacity.Waiting > 0) people += T($" · {capacity.Waiting} 人候场", $" · {capacity.Waiting} waiting");
        var locked = room.Bool("password");
        var access = LabelOnCover(locked ? T("需要密码", "Password required") : T("无需密码", "No password"),
            locked ? "\uE72E" : "\uE785");
        var occupancy = LabelOnCover(people, "\uE716");
        occupancy.Margin = new Thickness(0, 0, 8, 0);
        var info = Row(occupancy, access);
        info.Margin = new Thickness(0, 5, 0, 0);
        hero.Children.Add(info);
        if (capacity.HoldsPlace) hero.Children.Add(Text(T("已有你的位置", "Your place is held"), 14, "ChirpOnCover"));

        // Give prose the whole line when the normal text column would make the
        // image disproportionately tall. Measure on width changes only.
        var art = RoomPanorama(SceneFor(room.Str("room")));
        var shade = new Grid { Style = Design("ChirpCover"), Children = { hero } };
        var cover = new Border { Child = new Grid { Children = { art, shade } } };
        cover.SizeChanged += (_, args) =>
        {
            var width = args.NewSize.Width;
            if (width <= 0 || width == args.PreviousSize.Width) return;
            const double pad = 26;
            var column = Math.Max(1, width * .61 - pad);
            name.FontSize = 31;
            name.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            if (name.DesiredSize.Width > column) name.FontSize = 25;
            hero.Measure(new Windows.Foundation.Size(column, double.PositiveInfinity));
            var wrap = hero.DesiredSize.Height > 256;
            shade.Style = Design(wrap ? "ChirpTextCover" : "ChirpCover");
            shade.Padding = new Thickness(pad, 20, wrap ? pad : width * .39, 20);
        };
        return cover;
    }

    private StackPanel RoomMembers(JsonNode[] members, bool canBeFirst)
    {
        if (members.Length == 0)
        {
            var art = Illustration(Gull.Friends, 108);
            var title = Heading(T("还没有人加入", "Nobody in the room yet"), 16);
            var hint = Secondary(call == null ?
                T("你可以先加入，等朋友进来。", "Join now and wait for friends.") :
                T("切换到这里后，可以等朋友加入。", "Switch to this room to wait for friends."), 14);
            title.TextAlignment = hint.TextAlignment = TextAlignment.Center;
            hint.Visibility = Visible(canBeFirst);
            var empty = Stack(art, title, hint);
            empty.Spacing = 8;
            return empty;
        }

        var grid = new Grid { RowSpacing = 12, ColumnSpacing = 12 };
        var dense = members.Length > 6;
        var columns = dense ? 4 : members.Length == 4 ? 2 : 3;
        for (int i = 0; i < columns; i++) grid.ColumnDefinitions.Add(new ColumnDefinition());
        for (int index = 0; index < members.Length; index++)
        {
            var p = members[index];
            var isMe = CurrentUser == p.Str("account");
            var name = NameHeading(MemberName(p), 15);
            var look = Glyph("\uE946", 15);
            look.Style = Design("ChirpQuietIcon");
            var row = Line(name, Portrait(p, dense ? 36 : 42), isMe ? Pill(T("我", "You"), Tone.Mint) : look);
            row.ColumnSpacing = dense ? 7 : 10;
            var pad = dense ? new Thickness(12) : new Thickness(15);
            FrameworkElement card;
            if (isMe) card = new Border { Style = Design("ChirpCard"), Child = row, CornerRadius = new CornerRadius(14), Padding = pad };
            else
            {
                var member = Identify(new Button
                {
                    Style = Design("ChirpSurfaceButton"), Content = row,
                    HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch, CornerRadius = new CornerRadius(14), Padding = pad
                }, "RoomMember_" + p.Str("entry"));
                Label(member, T($"查看{MemberName(p)}的账号", $"View account for {MemberName(p)}"));
                member.Click += async (_, _) => await Run(() => RoomMemberDetails(p));
                card = member;
            }
            if (index % columns == 0) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Grid.SetRow(card, index / columns);
            Grid.SetColumn(card, index % columns);
            grid.Children.Add(card);
        }
        var shield = Glyph("\uEA18", 15);
        shield.Style = Design("ChirpQuietIcon");
        shield.VerticalAlignment = VerticalAlignment.Top;
        shield.Margin = new Thickness(0, 2, 0, 0);
        var note = Line(Secondary(T("昵称和头像由服务器提供。加入后，点成员卡片核对安全码。", "The server provides names and photos. Select a member after joining to compare security codes.")), shield);
        note.ColumnSpacing = 7;
        note.Margin = new Thickness(2, 4, 0, 0);
        return Stack(grid, note);
    }

    private Task RoomMemberDetails(JsonNode person)
    {
        var info = Stack(Line(NameHeading(MemberName(person), 20), Portrait(person, 56)),
            CodeField(T("账号编号", "Account ID"), person.Str("account")),
            Secondary(T("账号编号可区分同名成员。入房后，点成员卡片核对安全码。", "The ID helps distinguish people with the same name. After joining, select the member to compare security codes.")));
        return Read(T("房间成员", "Room member"), info);
    }

    private static Border CoverLabel(string label) =>
        new() { Style = Design("ChirpCoverTag"), Child = Text(label, 12, "ChirpOnCover") };

    private static Grid SeatMeter(RoomCapacity capacity)
    {
        var meter = new Grid { ColumnSpacing = 4 };
        AutomationProperties.SetAccessibilityView(meter, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        for (int index = 0; index < Math.Min(10, capacity.Total); index++)
        {
            meter.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var segment = new Border { Style = Design(!capacity.CanRequest && capacity.Waiting == 0 ? "ChirpSeatWaiting" :
                index < capacity.Joined ? "ChirpSeatMember" :
                index < capacity.Occupied ? "ChirpSeatWaiting" : "ChirpSeatFree") };
            Grid.SetColumn(segment, index);
            meter.Children.Add(segment);
        }
        return meter;
    }

    private Task OpenRoom(string id)
    {
        if (id == call.Str("room")) Navigate("stage");
        else if (lobby.Rows("rooms").FirstOrDefault(r => r.Str("room") == id) is { } room) return Join(room);
        return Task.CompletedTask;
    }

    private string EntryStatus(EntryAttempt attempt) => attempt.Cancelled ? T("正在取消加入…", "Cancelling entry…") :
        attempt.ReturnNumber != 0 ? ReturnStatus(attempt) :
        !attempt.Reserving ? T($"正在检查能否加入「{RoomName(attempt.Target)}」", $"Checking access to {RoomName(attempt.Target)}") :
        attempt.WantsMic ? T("正在加入，语音接通后将开麦。", "Joining. Your mic will turn on when audio connects.") :
        T("正在加入，麦克风将保持静音。", "Joining. Your mic will stay muted.");

    private Button CancelEntryButton(EntryAttempt attempt)
    {
        var button = Identify(ActionButton(attempt.ReturnNumber != 0 ? T("取消重连", "Stop reconnecting") : T("取消加入", "Cancel joining"),
            () => joining == attempt ? CancelEntry() : Task.CompletedTask), "CancelEntry");
        button.IsEnabled = !attempt.Cancelled;
        return button;
    }

    // Keep cancellation in the same place as Join. On another page, use
    // the idle call slot so an automatic return never covers its controls.
    private void PlaceEntryNotice()
    {
        if (joining is not { Reporting: true } attempt) return;
        var inline = section == "rooms" && selectedRoom == attempt.Target && roomList?.Items.Count > 0;
        ShowReturnProgress(!inline && attempt.ReturnNumber > 0 ? attempt : null);
        if (inline || attempt.ReturnNumber > 0)
        {
            EntryNotice.IsOpen = false;
            EntryNotice.ActionButton = null;
            return;
        }
        var target = RoomName(attempt.Target);
        EntryNotice.Message = !attempt.Reserving || attempt.Cancelled ? EntryStatus(attempt) :
            attempt.WantsMic ? T($"正在加入「{target}」，接通后将开麦。", $"Joining {target}. Mic on when connected.") :
            T($"正在加入「{target}」，接通后保持静音。", $"Joining {target}. Mic will stay muted.");
        EntryNotice.ActionButton ??= CancelEntryButton(attempt);
        EntryNotice.ActionButton.IsEnabled = !attempt.Cancelled;
        EntryNotice.IsOpen = true;
    }

    private void RefreshEntryNotice()
    {
        if (joining is not { Reporting: true }) return;
        if (section == "rooms") ShowRoomDetail();
        else PlaceEntryNotice();
    }

    private void RevokeEntryMic()
    {
        roomReturn?.Mute();
        if (joining is not { } attempt) return;
        attempt.Revoke();
        if (attempt.Entry != "") StopMicrophone(attempt.Entry);
        RefreshEntryNotice();
    }

    private async Task Join(JsonNode room)
    {
        if (!Online || !MayJoin(room)) return;
        var owner = sessionNumber;
        var target = room.Str("room");
        var previous = Entry;
        var open = RejoinMute.OpenOnJoin(state, target, rejoinMute, routeSuspended);
        var attempt = joining = new EntryAttempt(owner, target, previous, open);
        var input = Identify(new PasswordBox
        {
            Header = T("房间密码", "Room password"), MaxLength = 256,
            PlaceholderText = T("输入房间密码", "Enter the room password"), PasswordRevealMode = PasswordRevealMode.Peek
        }, "RoomPassword");
        string plan = "";
        try
        {
            if (room.Bool("password"))
            {
                var action = previous == "" ? T("验证并加入", "Verify and join") : T("检查密码", "Check password");
                var hint = previous != "" ? T("密码正确后，还需要你确认是否换房。", "You’ll confirm the switch after the password is checked.") :
                    attempt.WantsMic ? T("验证后申请加入。候场不收音，语音接通时自动开麦。", "A valid password requests entry. Your mic stays off while waiting and turns on when the call connects.") :
                        T("密码正确后会申请加入，麦克风将保持静音。", "A valid password requests entry. Your mic will stay muted.");
                var box = Dialogs.Box(XamlRoot, room.Str("name"), Stack(input, Secondary(hint)),
                    T("取消", "Cancel"), action);
                ShoreTitle(box, NameHeading(room.Str("name"), 20), room.Str("name"), SceneFor(target));
                box.IsPrimaryButtonEnabled = false;
                input.PasswordChanged += (_, _) => box.IsPrimaryButtonEnabled = input.Password.Length > 0;
                box.Opened += (_, _) => input.Focus(FocusState.Programmatic);
                if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
            }
            RequireSession(owner);
            if (!Checking()) return;
            attempt.Reporting = true;
            RefreshLobby();
            RefreshEntryNotice();
            var result = await Rpc("preflight", new { room = target, name = room.Str("name"), password = input.Password, entry = previous, attempt = attempt.Id });
            input.Password = "";
            plan = result.Str("id");
            if (!Checking()) return;
            if (plan == "" || result.Str("room") != target || result.Str("entry") != previous ||
                result.Bool("switching") != (previous != "")) throw new IOException("ROOM_CHANGED");
            if (result.Bool("switching"))
            {
                attempt.Reporting = false;
                EntryNotice.IsOpen = false;
                ShowRoomDetail();
                var panel = Stack(Heading($"{RoomName(call.Str("room"))}  →  {room.Str("name")}", 18),
                    Text(T("确认后会再次检查空位，通过后才会离开原房间。", "We’ll check for space again. You’ll leave the current room only if the check succeeds.")),
                    Advisory(T("离开后，原房间的聊天和草稿将清空", "You’ll lose the chat and draft in this room"),
                        T("文件传输会停止，附件缓存将清空。请先另存所需文件。\n离开后若未能加入新房间，需要自行重新加入原房间。",
                            "Transfers stop and cached files are cleared. Save files you need first.\nIf joining fails after you leave, you’ll need to rejoin the original room yourself.")),
                    Line(Text(attempt.WantsMic ?
                        T("新房间语音接通时将自动开麦。", "Your mic will turn on when audio connects in the new room.") :
                        T("麦克风将保持静音。", "Your mic will stay muted."), 14, "ChirpHeading"),
                        Glyph(attempt.WantsMic ? "\uE720" : "\uEC54", 17)));
                if (!await Ask(T("切换房间？", "Switch rooms?"), panel, T("确认换房", "Switch rooms"), true)) return;
            }
            RequireSession(owner);
            if (!Checking()) return;
            if (AudioService.Now >= result.Num("deadline")) throw new IOException("CONFIRMATION_EXPIRED");
            attempt.Reserving = attempt.Reporting = true;
            RefreshEntryNotice();
            var admitted = await Rpc("enter", new { id = plan, attempt = attempt.Id });
            plan = "";
            var id = admitted.Str("entry");
            if (id == "" || id == previous || admitted.Str("room") != target) throw new IOException("ROOM_CHANGED");
            if (attempt.Cancelled || joining != attempt)
            {
                StopMicrophone(id);
                await Rpc("leave", new { entry = id });
                return;
            }
            attempt.Receipt = new(owner, target, id, attempt.Open);
            attempt.Open = false;
            if (!attempt.WantsMic) StopMicrophone(id);
            FinishEntry(attempt);
        }
        catch (IOException e) when (attempt.Cancelled && e.Message != "ROOM_RELEASE_UNCONFIRMED") { }
        finally
        {
            input.Password = "";
            if (plan != "" && owner == sessionNumber) protocol?.Notify("cancelPlan", new { id = plan });
            if (attempt.Receipt == null) ClearAttempt(attempt);
        }
        bool Checking() => !attempt.Cancelled && joining == attempt && owner == sessionNumber &&
            previous == Entry && section == "rooms" && selectedRoom == target;
    }

    // Allow cancellation until the receipt and snapshot match. Never apply
    // a target snapshot to the previous call.
    private void FinishEntry(EntryAttempt attempt)
    {
        if (joining != attempt || attempt.Cancelled || attempt.Login != sessionNumber || call != null ||
            attempt.Receipt is not { } receipt || attempt.Snapshot is not { } snapshot ||
            !receipt.Matches(sessionNumber, snapshot)) return;
        if (attempt.ReturnNumber != 0 && (!RoomSecurity.MediaOpen(snapshot, AudioService.Now) || !CheckReturnDevices())) return;
        rejoinMute = null;
        returnBlocked = false;
        callMic = receipt;
        ClearAttempt(attempt);
        UpdateCall(snapshot);
    }

    private void ClearAttempt(EntryAttempt attempt)
    {
        if (joining != attempt) return;
        if (attempt.Receipt == null || attempt.Receipt != callMic) attempt.Revoke();
        joining = null;
        ShowReturnProgress(null);
        EntryNotice.IsOpen = false;
        EntryNotice.ActionButton = null;
        RefreshLobby();
    }
    // Bind the read-only check to its original selection. Once the reservation
    // has been sent, cancellation and the exact release receipt belong to Join.
    private void CancelRoomCheck()
    {
        if (joining is { Reserving: false, Cancelled: false }) _ = Run(CancelEntry, false);
    }
    private async Task CancelEntry()
    {
        if (joining is not { } attempt || attempt.Cancelled) return;
        if (attempt.ReturnNumber != 0)
        {
            StopReturning();
            return;
        }
        attempt.Cancelled = true;
        RevokeEntryMic();
        var receipt = attempt.Receipt;
        try { await Rpc("cancelEnter", new { attempt = attempt.Id }); }
        finally
        {
            if (receipt != null && joining == attempt && attempt.Login == sessionNumber)
            {
                ClearAttempt(attempt);
                await Rpc("leave", new { entry = receipt.Entry });
            }
        }
    }
    private string LeaveWarning() => T("离开会停止传输，清空本次聊天、草稿和附件缓存。\n请先另存所需文件。", "Leaving clears this chat, draft and attachment cache, and stops transfers. Save any files you want to keep first.");
    private bool confirmingLeave;
    private async Task<bool> ConfirmLeave()
    {
        var title = T("离开房间？", "Leave room?");
        var body = Stack(Text(T("离开后会停止文件传输，清空本次聊天、草稿和附件缓存。", "Leaving stops transfers and clears this chat, your draft and cached attachments.")),
            Secondary(T("需要保留的文件，请先另存到电脑。", "Save any files you want to keep on this PC first.")));
        var box = Dialogs.Box(XamlRoot, title, body, T("留在房间", "Stay"), T("离开房间", "Leave room"), false, danger: true);
        var name = RoomName(call.Str("room"));
        ShoreTitle(box, Caption(title, name, 20), title, SceneFor(call.Str("room")));
        return await Dialogs.Show(box) == ContentDialogResult.Primary;
    }
    private async Task Leave()
    {
        var entry = Entry;
        if (entry == "" || confirmingLeave) return;
        if (roomReturn == null && call.Bool("formal"))
        {
            confirmingLeave = true;
            try { if (!await ConfirmLeave()) return; }
            finally { confirmingLeave = false; }
        }
        if (Entry != entry) return;
        returnBlocked = true;
        roomReturn = null;
        audio.EndEntry(entry);
        MuteLocally();
        await CancelEntry();
        if (Entry != entry) return;
        await Rpc("leave", new { entry });
    }
}
