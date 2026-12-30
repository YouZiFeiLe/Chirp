using System.Text;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private JsonNode? administration;
    private Grid? adminPage;
    private TextBox? adminQuery;
    private ListView? adminList;
    private SelectorBar? adminCategory;
    private readonly Dictionary<string, (JsonNode Room, ContentControl Host)> adminRosters = new();
    private readonly HashSet<string> expandedAdminRows = new();
    private long shownMaintenanceRevision = -1;
    private int adminRefresh;
    private bool adminWriting, adminLoading, adminLoadFailed;
    private long maintenanceDeadline;

    private Grid AdministrationView()
    {
        if (adminPage != null)
        {
            if (!adminWriting && !adminLoading) _ = Run(ReloadAdministration);
            return adminPage;
        }
        var selector = adminCategory = DirectoryTabs("AdminCategory", T("管理类别", "Category"),
            T("注册与审批", "Applications"), T("房间管理", "Rooms"), T("成员与设备", "People & devices"), T("维护窗口", "Maintenance"));
        var query = adminQuery = Identify(SearchBox(T("查找申请人、申请编号或指纹", "Applicant, request ID or fingerprint"), T("搜索管理列表", "Filter records")), "AdminSearch");
        var title = Heading(T("空间管理", "Administration"), 28);
        var site = (state?["site"]).Str("origin");
        var origin = Secondary(site);
        origin.MaxLines = 1;
        origin.TextTrimming = TextTrimming.CharacterEllipsis;
        ToolTipService.SetToolTip(origin, site);
        var refresh = Identify(Tool("\uE72C", T("刷新管理数据", "Refresh administration"), ReloadAdministration), "RefreshAdministration");
        var identity = Stack(Row(title, refresh), origin);
        identity.Spacing = 4;
        var header = ShoreHeading(identity, Coast.Beacon, 96);
        var list = adminList = Identify(ListBoxView(T("服务器管理", "Server administration")), "AdminRecords");
        long expires = me.Num("expiry");
        if (DesktopText.CertificateDue(me.Bool("admin"), expires, UnixNow))
            list.Header = new InfoBar
            {
                IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Margin = new Thickness(4, 0, 4, 10),
                Message = T($"服务器在线证书将于 {CertificateTime(expires)} 到期。请提前安排停机轮换。",
                    $"The online certificate expires at {CertificateTime(expires)}. Schedule downtime for rotation in advance.")
            };
        selector.SelectionChanged += (_, _) =>
        {
            query.PlaceholderText = SelectedTab(selector) switch
            {
                0 => T("查找申请人、申请编号或指纹", "Applicant, request ID or fingerprint"),
                1 => T("查找房间名称、说明或编号", "Room name, description or ID"),
                _ => T("查找成员、编号或指纹", "Member, ID or fingerprint")
            };
            if (query.Text.Length != 0) query.Text = "";
            else RenderAdmin();
            if (adminList is { IsLoaded: true }) Reveal(adminList, 5, 165);
        };
        query.TextChanged += (_, _) => RenderAdmin();
        RenderAdmin();
        adminPage = DirectoryPage(header, selector, list, query);
        _ = Run(ReloadAdministration);
        return adminPage;
    }
    private async Task ReloadAdministration()
    {
        if (!me.Bool("admin") || !Online) return;
        var request = ++adminRefresh;
        adminLoading = true;
        try
        {
            var next = await Rpc("admin");
            if (request != adminRefresh || !Online) return;
            adminLoadFailed = false;
            administration = next;
            RenderAdmin();
        }
        catch (IOException) when (Online && request == adminRefresh)
        {
            // Outdated applications and identifiers cannot be acted on
            // after an unsuccessful refresh or an ambiguous write.
            adminLoadFailed = true;
            administration = null;
            RenderAdmin();
            if (adminWriting || section != "admin") throw;
        }
        finally
        {
            if (request == adminRefresh) adminLoading = false;
        }
    }
    private void RenderAdmin()
    {
        if (!Online || !me.Bool("admin") || adminCategory == null || adminQuery == null || adminList == null) return;
        var list = adminList;
        var data = administration;
        adminRosters.Clear();
        list.Items.Clear();
        var kind = SelectedTab(adminCategory);
        adminQuery.Visibility = Visible(data != null && kind != 3);
        maintenanceDeadline = 0;
        if (data == null)
        {
            if (adminLoadFailed)
                list.Items.Add(Card(EmptyState(Gull.Laptop, T("无法获取最新的管理数据", "Couldn’t load current records"),
                    T("请刷新并核对上次操作的结果，再继续管理。", "Refresh and check the result of your last action before making changes."),
                    Identify(ActionButton(T("刷新数据", "Try again"), ReloadAdministration, true, "\uE72C"), "RetryAdministration"))));
            else list.Items.Add(Secondary(T("等待最新管理数据…", "Waiting for administration data…")));
            return;
        }
        var term = adminQuery.Text.Trim();
        bool Matches(JsonNode item) => IdentityDirectory.Matches(item, term);
        bool searching = term.Length > 0;
        Grid Count(string label, FrameworkElement? action = null)
        {
            var actions = Row();
            if (searching)
                actions.Children.Add(Identify(QuietButton(T("清除搜索", "Clear search"), () =>
                {
                    adminQuery.Text = "";
                    adminQuery.Focus(FocusState.Programmatic);
                    return Task.CompletedTask;
                }, "\uE711"), "ClearAdminSearch"));
            if (action != null) actions.Children.Add(action);
            return Line(Heading(label, 18), trailing: actions.Children.Count == 0 ? null : actions);
        }
        JsonNode[] rows;
        switch (kind)
        {
            case 0:
                var open = data.Bool("registration");
                var registration = new AdminChange("registration", Open: !open);
                var change = Identify(ActionButton(AdminTitle(registration), () => ChangeAdmin(registration, open ?
                    Stack(Advisory(T("暂停接收新用户的注册申请", "Pause new registration requests"),
                        T("已经提交的申请仍可审批。账号恢复和设备配对不受影响。", "Pending applications can still be reviewed. Recovery and pairing are unaffected."))) :
                    Line(Text(T("新用户可以提交注册申请，仍需管理员批准后才能登录。", "New users can apply. An administrator must still approve each request before sign-in.")),
                        Illustration(Gull.Identity, 56))), !open), "ChangeRegistration");
                var stateLabel = Caption(open ? T("已开放新注册", "Registration is open") : T("已关闭新注册", "Registration is closed"),
                    open ? T("新用户提交申请后，需要管理员批准。", "An administrator must approve each new application.") :
                        T("仍可审批已有申请，账号恢复和配对不受影响。", "Pending requests, recovery and pairing are unaffected."));
                list.Items.Add(Card(Line(stateLabel, Illustration(Gull.Identity, SettingArtSize), change)));
                var pending = data.Rows("requests").Where(r => r.Str("state") == "pending").ToArray();
                rows = pending.Where(Matches).ToArray();
                adminQuery.Visibility = Visible(pending.Length > 0 || searching);
                if (pending.Length != 0 || searching)
                    list.Items.Add(Count(searching ? T($"待审批 {pending.Length} 条 · 匹配 {rows.Length} 条", $"{pending.Length} pending · {rows.Length} matches") :
                        T($"待审批 · {pending.Length}", $"Pending · {pending.Length}")));
                if (rows.Length > 0)
                {
                    var shield = Glyph("\uEA18", 16);
                    shield.Style = Design("ChirpAmberIcon");
                    list.Items.Add(new Border
                    {
                        Style = Design("ChirpWaiting"), Padding = new Thickness(14, 10, 14, 10),
                        Child = Line(Text(T("批准前，请通过其他可信渠道与申请人核对申请编号和完整设备指纹。", "Before approval, check the request ID and full device fingerprint with the applicant through another trusted channel."),
                            14, "ChirpAmberText"), shield)
                    });
                }
                PageItems(list, rows, ApplicationCard);
                break;
            case 1:
                rows = data.Rows("rooms").Where(r => Matches(r) || r.Str("room").Contains(term, StringComparison.OrdinalIgnoreCase) ||
                    r.Str("description").Contains(term, StringComparison.CurrentCultureIgnoreCase)).ToArray();
                list.Items.Add(Count(searching ? T($"匹配 {rows.Length} 个房间", $"{rows.Length} matching rooms") :
                    T($"房间 · {rows.Length}", $"Rooms · {rows.Length}"),
                    Identify(ActionButton(T("创建房间", "Create room"), () => NameRoom(null), true, "\uE710"), "CreateRoom")));
                PageItems(list, rows, AdminRoom);
                break;
            case 2:
                rows = data.Rows("members").Where(Matches).ToArray();
                list.Items.Add(Count(searching ? T($"匹配 {rows.Length} 台设备", $"{rows.Length} matching devices") :
                    T($"成员设备 · {rows.Length}", $"Devices · {rows.Length}")));
                PageItems(list, rows, AdminDevice);
                break;
            default:
                var maintenance = AdminMaintenance();
                shownMaintenanceRevision = maintenance.Num("revision");
                list.Items.Add(MaintenancePanel(maintenance));
                var expiry = data.Num("expiry");
                var due = DesktopText.CertificateDue(true, expiry, UnixNow);
                var status = due ? (expiry - UnixNow <= 86400 ? T("不足 1 天到期", "Expires within a day") : T("即将到期", "Expires soon")) :
                    expiry <= UnixNow ? T("已过期", "Expired") : T("有效", "Valid");
                var tone = expiry <= UnixNow ? Tone.Rose : due ? Tone.Amber : Tone.Mint;
                list.Items.Add(Card(Line(Caption(T("服务器在线证书", "Online certificate"),
                    T($"有效至 {CertificateTime(expiry)}", $"Valid until {CertificateTime(expiry)}"), 17),
                    Tile("\uE72E", tone), Pill(status, tone)),
                    Secondary(due || expiry <= UnixNow ? T("请尽快与服务器维护者安排续期。", "Arrange renewal with the server operator soon.") :
                        T("证书由服务器维护者续期。", "The server operator manages renewal."))));
                return;
        }
        if (rows.Length == 0)
        {
            var empty = term != "" ? EmptyState(Gull.Search, T("没有匹配项", "No matches"),
                    T("试试其他名称或编号。", "Try a different name or ID.")) :
                kind == 0 ? EmptyState(Gull.Mail, T("没有待审批的申请", "No pending applications"),
                    T("新注册和恢复账号的申请会显示在这里。", "Registration and recovery requests will appear here.")) :
                kind == 1 ? EmptyState(Gull.Friends, T("还没有房间", "No rooms yet"),
                    T("创建第一个房间，邀请大家来聊天。", "Create a room to start talking.")) :
                    EmptyState(Gull.Search, T("没有已登记的设备", "No registered devices"), "");
            list.Items.Add(Card(empty));
        }
    }
    private JsonNode? AdminMaintenance()
    {
        var live = lobby?["maintenance"];
        var previous = administration?["maintenance"];
        return live.Num("revision") > previous.Num("revision") ? live : previous;
    }
    private void AdminLobbyUpdated()
    {
        if (adminPage == null || administration == null || !Online || !me.Bool("admin")) return;
        // Room membership is live. Update only that section of an expanded
        // card so that editing and search survive unrelated lobby events.
        if (SelectedTab(adminCategory) == 1)
            foreach (var (room, host) in adminRosters.Values) UpdateAdminMembers(room, host);
        if (SelectedTab(adminCategory) == 3 && shownMaintenanceRevision != AdminMaintenance().Num("revision"))
            RenderAdmin();
    }
    private static Grid AdminRow(FrameworkElement title, FrameworkElement icon, Border badge, TextBlock action)
    {
        var tools = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 16, VerticalAlignment = VerticalAlignment.Center,
            Children = { badge, action }
        };
        return Line(title, icon, tools);
    }
    private Expander AdminDetails(string key, string name, Grid header, FrameworkElement content, TextBlock? action = null)
    {
        var item = Identify(RecordDetails(name, header, content, expandedAdminRows.Contains(key)), "Admin_" + key);
        var original = action?.Text;
        void ShowAction(bool open)
        {
            if (action != null) action.Text = open ? T("收起", "Collapse") : original;
        }
        ShowAction(item.IsExpanded);
        item.Expanding += (_, _) => { expandedAdminRows.Add(key); ShowAction(true); };
        item.Collapsed += (_, _) => { expandedAdminRows.Remove(key); ShowAction(false); };
        return item;
    }
    private FrameworkElement ApplicationCard(JsonNode row)
    {
        var recovery = row.Str("kind") == "recover";
        var kind = recovery ? T("账号恢复", "Recovery") : T("新注册", "Registration");
        var tone = recovery ? Tone.Amber : Tone.Blue;
        var id = row.Str("request");
        var fingerprint = row.Str("fingerprint");
        var who = MemberName(row);
        var requestTitle = T("申请编号", "Request ID");
        var fingerprintTitle = T("完整设备指纹", "Full device fingerprint");
        Task Decide(string action)
        {
            var approve = action == "approve";
            var details = Stack(Line(NameHeading(who, 18), Portrait(row, 44), Pill(kind, tone)));
            if (!approve)
                details.Children.Add(Advisory(T("这次申请将被拒绝", "This request will be rejected"),
                    T("申请人需要重新提交申请。", "The applicant will need to submit a new request.")));
            else if (recovery)
                details.Children.Add(Advisory(T("会新增一台可登录的设备", "This adds a sign-in device"),
                    T("原设备仍能登录。请通过其他可信渠道与申请人核对以下两项。", "Existing devices keep their access. Check both items with the applicant through another trusted channel.")));
            else details.Children.Add(Text(T("请通过其他可信渠道与申请人核对以下两项。",
                "Check both items with the applicant through another trusted channel.")));
            details.Children.Add(CodeField(requestTitle, id));
            if (approve) details.Children.Add(CodeField(fingerprintTitle, fingerprint));
            var more = Stack(CodeField(T("账号编号", "Account ID"), row.Str("account")));
            if (!approve) more.Children.Add(CodeField(fingerprintTitle, fingerprint));
            details.Children.Add(DetailSection(approve ? T("查看账号编号", "View account ID") : T("账号与设备指纹", "Account and fingerprint"),
                "\uE77B", more, "ApplicationDetails"));
            var label = recovery ? T("批准账号恢复", "Approve recovery") : T("批准注册", "Approve registration");
            return ChangeAdmin(new AdminChange(action, Request: id, Fingerprint: fingerprint), details, approve ? label : null);
        }
        var detail = $"{requestTitle}  {Short(id, 16)}";
        var panel = Stack(CodeField(requestTitle, id), CodeField(fingerprintTitle, fingerprint),
            Row(ConfirmButton(T("批准申请", "Approve"), () => Decide("approve"), "\uE73E"),
                DestructiveButton(T("拒绝申请", "Reject"), () => Decide("reject"), "\uE711")));
        var review = Text(T("核对", "Review"), 14, "ChirpAccent");
        return AdminDetails("request-" + id, $"{who} · {kind} · {detail}",
            AdminRow(Caption(who, detail), Portrait(row, 44), Pill(kind, tone), review), panel, review);
    }

    private FrameworkElement AdminDevice(JsonNode row)
    {
        var account = row.Str("account");
        var isMine = account == CurrentUser;
        var self = row.Bool("self");
        var banned = row.Bool("banned");
        var revoked = row.Bool("revoked");
        var who = MemberName(row);
        var id = row.Str("id");
        var fingerprint = row.Str("fingerprint");
        var label = DeviceStatus(row) + (isMine && !self ? T(" · 我的账号", " · My account") : "");
        var tone = revoked || banned ? Tone.Rose : isMine ? Tone.Iris : Tone.Mint;
        Grid Person(bool wholeAccount = false) => Line(NameHeading(who, 18), Portrait(row, 46),
            wholeAccount && isMine ? Pill(T("我的账号", "My account"), Tone.Iris) :
            wholeAccount ? Pill(T("整个账号", "All devices"), Tone.Rose) : Pill(label, tone));
        Border Account() => CodeField(T("账号编号", "Account ID"), account);
        Task BanDevice()
        {
            var effect = self ? Advisory(T("你将退出登录，本机将无法再登录", "You’ll be signed out and this PC will lose access"),
                T("封禁不可撤销。服务器必须保留至少一台可用的管理员设备。",
                    "This cannot be undone. The server must retain at least one working administrator device."), true) :
                Advisory(T("仅这台设备将永久无法登录", "Only this device will permanently lose access"),
                    T("同一账号的其他设备不受影响。请核对设备指纹和编号。", "Other devices on this account are unaffected. Check the fingerprint and ID."), true);
            var details = Stack(Person(), effect, CodeField(T("设备指纹", "Device fingerprint"), fingerprint),
                CodeField(T("设备编号", "Device ID"), id), DetailSection(T("核对所属账号", "Check the account"), "\uE77B", Account(), "BanAccountID"));
            return ChangeAdmin(new AdminChange("ban-device", Account: account, Device: id), details,
                self ? T("永久封禁本机", "Permanently ban this PC") : null);
        }
        Task BanAccount()
        {
            var outcome = isMine ? T("你将退出登录，账号无法恢复", "You’ll be signed out and can’t recover your account") :
                T("这个账号将无法恢复", "This account cannot be recovered");
            var note = T("账号下所有设备都将永久失去登录权限。", "Every device on this account will permanently lose access.");
            if (isMine) note += T("\n服务器必须保留可用的管理员账号。", "\nThe server needs a working administrator account.");
            return ChangeAdmin(new AdminChange("ban-account", Account: account), Stack(Person(wholeAccount: true), Advisory(outcome, note, true), Account()),
                isMine ? T("永久封禁我的账号", "Permanently ban my account") : null);
        }
        var reset = ActionButton(T("重置昵称", "Reset name"), () =>
            ChangeAdmin(new AdminChange("reset-name", Account: account), Stack(Person(),
                Text(T("系统将随机生成 8 位字母或数字作为昵称，成员可自行修改。", "The server will assign a random eight-character alphanumeric name. The member can change it later.")),
                Account())), glyph: "\uE777");
        var actions = Stack(DetailSection(T("核对设备指纹与编号", "Check fingerprint and IDs"), "\uE946",
            Stack(CodeField(T("设备指纹", "Device fingerprint"), fingerprint), CodeField(T("设备编号", "Device ID"), id), Account()),
            "AdminDeviceDetails_" + id));
        if (banned || revoked)
            actions.Children.Insert(0, Secondary(banned ? T("此账号已无法登录。", "This account can no longer sign in.") :
                T("此设备已无法登录。", "This device can no longer sign in.")));
        actions.Children.Add(Line(Secondary(T("随机生成新昵称，成员之后可以自行修改。", "Assign a random name. The member can change it later.")), trailing: reset));
        if (!banned)
        {
            actions.Children.Add(Rule());
            if (!revoked)
                actions.Children.Add(Line(Text(self ? T("仅永久停用本机，并退出登录", "Permanently block only this PC and sign out") :
                    T("仅永久停用这台设备", "Permanently block only this device")),
                    trailing: DestructiveButton(T("封禁设备", "Ban device"), BanDevice, "\uE8CC")));
            actions.Children.Add(Line(Text(T("永久停用该账号的所有设备，账号无法恢复", "Permanently block all devices. The account can’t be recovered.")),
                trailing: DestructiveButton(T("封禁账号", "Ban account"), BanAccount, "\uE77B")));
        }
        var detail = T("设备指纹 ", "Fingerprint ") + Short(fingerprint);
        return AdminDetails("device-" + id, $"{who}  {detail}  {label}",
            Line(Caption(who, detail), Portrait(row, 44), Pill(label, tone)), actions);
    }

    private StackPanel RoomTarget(JsonNode room, params UIElement[] changes)
    {
        var info = Stack(Line(Heading(room.Str("name"), 17), Thumbnail(SceneFor(room.Str("room")))));
        foreach (var change in changes) info.Children.Add(change);
        info.Children.Add(CodeField(T("房间编号", "Room ID"), room.Str("room")));
        return info;
    }
    private FrameworkElement AdminRoom(JsonNode room)
    {
        var id = room.Str("room");
        var hasPassword = room.Bool("password");
        var description = room.Str("description");
        var panel = Stack(description.Length > 0 ? Text(description) : Secondary(T("使用默认房间说明", "Default description")));
        var edit = Row(ActionButton(T("改名", "Rename"), () => NameRoom(room), glyph: "\uE70F"), ActionButton(T("编辑说明", "Description"), async () =>
        {
            var input = Identify(new TextBox
            {
                Text = room.Str("description"),
                AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MaxLength = 560, MinHeight = 124
            }, "RoomDescription");
            var label = T("房间说明", "Room description");
            Label(input, label);
            var count = Secondary("");
            var box = Dialogs.Box(XamlRoot, room.Str("name"),
                Stack(Line(Heading(label, 15), trailing: count), input, Secondary(T("留空将恢复默认房间说明。", "Leave blank to restore the default description."))),
                T("取消", "Cancel"), T("继续", "Continue"), false);
            ShoreTitle(box, NameHeading(room.Str("name"), 20), room.Str("name"), SceneFor(id));
            void Validate()
            {
                var text = DesktopText.WireText(input.Text).Trim();
                var length = text.EnumerateRunes().Count();
                var valid = length <= 280 && !text.EnumerateRunes().Any(r => r.Value != '\n' && Rune.IsControl(r));
                count.Style = Design(valid ? "ChirpSecondary" : "ChirpDanger");
                count.Text = valid ? $"{length} / 280" : Error("INVALID_ROOM_DESCRIPTION");
                box.IsPrimaryButtonEnabled = valid && text != room.Str("description");
            }
            input.TextChanged += (_, _) => Validate();
            Validate();
            if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
            var next = DesktopText.WireText(input.Text).Trim();
            if (next == room.Str("description")) return;
            if (next.EnumerateRunes().Count() > 280 || next.EnumerateRunes().Any(r => r.Value != '\n' && Rune.IsControl(r)))
                throw new IOException("INVALID_ROOM_DESCRIPTION");
            await ChangeAdmin(new AdminChange("room/description", Room: id, Description: next),
                RoomTarget(room, next == "" ? Secondary(T("将恢复默认房间说明。", "Restore the default room description.")) :
                    Inset(Secondary(T("新说明", "New description")), Text(next, 15))));
        }, glyph: "\uE8A5"), ActionButton(PasswordAction(room), () => SetRoomPassword(room), glyph: "\uE72E"));
        if (hasPassword)
            edit.Children.Add(ActionButton(T("清除密码", "Clear password"), () => ChangeAdmin(new AdminChange("room/clear-password", Room: id),
                RoomTarget(room, Advisory(T("之后申请入房将不再需要密码", "New requests won’t require a password"),
                    T("等候的人需重新申请，房内成员不受影响。", "Waiting requests are cancelled. Current members can stay."))))));
        panel.Children.Add(!room.Bool("default") ? Line(edit, trailing:
            DestructiveButton(T("删除房间", "Delete room"), () => ChangeAdmin(new AdminChange("room/delete", Room: id),
                RoomTarget(room, Advisory(T("房间将被永久删除", "This permanently deletes the room"),
                    T("所有成员将离开，候场将取消。重建同名房间也无法恢复。", "All members will leave and waiting requests will be cancelled. Using the same room name won’t bring this room back."), true))), "\uE74D")) : edit);
        panel.Children.Add(Rule());
        var members = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        panel.Children.Add(members);
        adminRosters[id] = (room, members);
        UpdateAdminMembers(room, members);
        panel.Children.Add(CodeField(T("房间编号", "Room ID"), id));
        var detail = room.Bool("default") ? T("默认房间", "Default room") : description.ReplaceLineEndings(" ");
        if (detail == "") detail = T("使用默认说明", "Default description");
        var caption = Secondary(detail);
        caption.MaxLines = 1;
        caption.TextTrimming = TextTrimming.CharacterEllipsis;
        var title = Stack(NameHeading(room.Str("name"), 16), caption);
        title.Spacing = 4;
        var access = hasPassword ? T("有密码", "Protected") : T("无密码", "Open");
        var manage = Text(T("管理", "Manage"), 14, "ChirpAccent");
        var details = AdminDetails("room-" + id, $"{room.Str("name")}  {detail}  {access}",
            AdminRow(title, Thumbnail(SceneFor(id)), Pill(access, hasPassword ? Tone.Iris : Tone.Mint), manage), panel, manage);
        if (!room.Bool("default"))
        {
            caption.Visibility = Visible(!details.IsExpanded);
            details.Expanding += (_, _) => caption.Visibility = Visibility.Collapsed;
            details.Collapsed += (_, _) => caption.Visibility = Visibility.Visible;
        }
        return details;
    }
    private void UpdateAdminMembers(JsonNode room, ContentControl host)
    {
        var id = room.Str("room");
        var live = lobby.Rows("rooms").FirstOrDefault(r => r.Str("room") == id);
        var stamp = live == null ? "-" : live.List("members").ToJsonString();
        if (host.Tag as string == stamp) return;
        host.Tag = stamp;
        var count = live.List("members").Count;
        var panel = Stack(Heading(live != null ? T($"房间成员 · {count}", $"Members · {count}") : T("房间成员", "Members"), 16));
        foreach (var person in live.Rows("members"))
        {
            var entry = person.Str("entry");
            var name = MemberName(person);
            var label = T($"入房编号 {Short(entry)}", $"Admission ID {Short(entry)}");
            panel.Children.Add(Line(Caption(name, label, 14), Portrait(person, 36),
                DestructiveButton(T("移出", "Remove"), () => ChangeAdmin(new AdminChange("room/kick", Room: id, Entry: entry),
                    RoomTarget(room, Line(Heading(name, 16), Portrait(person, 40), Pill(T("将移出", "Removing"), Tone.Rose)),
                        Text(T("只结束这次入房。对方可以重新申请加入。", "Only this admission ends. The member can request to join again.")),
                        CodeField(T("本次入房编号", "Admission ID"), entry))))));
        }
        if (live == null) panel.Children.Add(Secondary(T("房间已变更，请刷新。", "The room has changed. Refresh the list.")));
        else if (live.List("members").Count == 0) panel.Children.Add(Secondary(T("暂无成员", "No members")));
        host.Content = panel;
    }
    private async Task NameRoom(JsonNode? room)
    {
        var create = room == null;
        var nameLabel = create ? T("房间名称", "Room name") : T("新名称", "New name");
        var input = Identify(new TextBox { Text = room.Str("name"), MaxLength = 160 }, "AdminRoomName");
        Label(input, nameLabel);
        var limit = Secondary("");
        var title = create ? T("创建房间", "Create room") : T("重命名房间", "Rename room");
        var editor = Stack(Line(Heading(nameLabel, 15), trailing: limit), input);
        editor.Spacing = 6;
        if (create) editor.Children.Add(Secondary(T("新房间创建后立即可见，最初没有密码。", "The new room will be visible immediately, with no password.")));
        else editor.Children.Insert(0, Line(Text(room.Str("name"), 16), Secondary(T("原名称", "Current name"))));
        var box = Dialogs.Box(XamlRoot, title, editor, T("取消", "Cancel"), T("继续", "Continue"));
        ShoreTitle(box, Heading(title, 20), title, create ? Coast.Beacon : SceneFor(room.Str("room")));
        void CheckName()
        {
            var name = input.Text.Trim();
            var valid = DesktopText.ValidRoomName(name);
            var invalid = !valid && input.Text.Length != 0;
            limit.Text = invalid ? Error("INVALID_NAME") : $"{name.EnumerateRunes().Count()} / 80";
            limit.Style = Design(invalid ? "ChirpDanger" : "ChirpSecondary");
            box.IsPrimaryButtonEnabled = valid && name != room.Str("name");
        }
        input.TextChanged += (_, _) => CheckName();
        CheckName();
        if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
        var value = input.Text.Trim();
        if (value == room.Str("name")) return;
        if (!DesktopText.ValidRoomName(value)) throw new IOException("INVALID_NAME");
        var preview = Inset(Secondary(nameLabel), Heading(value, 19));
        var details = create ? Stack(preview, Text(T("新房间没有密码，创建后立即可见。", "The room will be visible immediately and won’t require a password."))) :
            RoomTarget(room!, preview);
        await ChangeAdmin(new AdminChange(create ? "room/create" : "room/rename", Room: room.Str("room"), Name: value), details);
    }
    private string PasswordAction(JsonNode room) =>
        room.Bool("password") ? T("修改密码", "Change password") : T("设置密码", "Set password");
    private async Task SetRoomPassword(JsonNode room)
    {
        var title = PasswordAction(room);
        var first = Identify(new PasswordBox { MaxLength = 256, PasswordRevealMode = PasswordRevealMode.Peek }, "AdminRoomPassword");
        var repeat = Identify(new PasswordBox { MaxLength = 256, PasswordRevealMode = PasswordRevealMode.Peek }, "AdminRepeatPassword");
        var label = room.Bool("password") ? T("新密码", "New password") : T("房间密码", "Room password");
        var confirm = T("确认密码", "Repeat password");
        Label(first, label);
        Label(repeat, confirm);
        try
        {
            var icon = Glyph("\uE7BA", 15);
            icon.Style = Design("ChirpRoseIcon");
            var hint = Secondary(T("8 至 128 个字符，空格也算", "8–128 characters, including spaces"));
            var warning = Line(Text(T("密码不一致，请重新输入确认密码。", "Passwords don’t match. Re-enter the confirmation."), 13, "ChirpDanger"), icon);
            warning.ColumnSpacing = 6;
            var firstRim = new Border { IsHitTestVisible = false, Style = Design("ChirpInputError") };
            var repeatRim = new Border { IsHitTestVisible = false, Style = Design("ChirpInputError") };
            var password = Stack(Line(Heading(label, 15), trailing: hint), new Grid { Children = { first, firstRim } });
            var match = Stack(Heading(confirm, 15), new Grid { Children = { repeat, repeatRim } }, warning);
            password.Spacing = match.Spacing = 6;
            var content = RoomTarget(room, password, match,
                Text(T("下一步会将密码发送到服务器进行确认。请勿复用账号恢复密码。",
                    "The next step sends this password to the server for confirmation. Don’t reuse your recovery password.")));
            var box = Dialogs.Box(XamlRoot, title, content, T("取消", "Cancel"), T("继续", "Continue"), false, minWidth: 462, compactPadding: true);
            ShoreTitle(box, Heading(title, 20), title, SceneFor(room.Str("room")));
            bool ValidLength() => first.Password.EnumerateRunes().Count() is >= 8 and <= 128 &&
                !first.Password.EnumerateRunes().Any(Rune.IsControl);
            void Validate()
            {
                bool valid = ValidLength();
                bool mismatch = first.Password != repeat.Password;
                bool error = !valid && (repeat.Password.Length != 0 || first.Password.EnumerateRunes().Count() > 128);
                hint.Style = Design(error ? "ChirpDanger" : "ChirpSecondary");
                firstRim.Visibility = Visible(error);
                // Avoid showing an error for each keystroke while confirmation is incomplete.
                bool showMismatch = mismatch && repeat.Password.Length != 0 &&
                    (repeat.FocusState == FocusState.Unfocused || repeat.Password.Length >= first.Password.Length);
                warning.Visibility = repeatRim.Visibility = Visible(showMismatch);
                box.IsPrimaryButtonEnabled = valid && !mismatch;
            }
            first.PasswordChanged += (_, _) => Validate();
            repeat.PasswordChanged += (_, _) => Validate();
            repeat.LostFocus += (_, _) => Validate();
            Validate();
            if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
            if (!ValidLength() || first.Password != repeat.Password) throw new IOException("INVALID_ROOM_PASSWORD");
            var value = first.Password;
            first.Password = repeat.Password = "";
            await ChangeAdmin(new AdminChange("room/password", Room: room.Str("room"), Password: value),
                RoomTarget(room, Advisory(room.Bool("password") ? T("之后需要使用新密码申请入房", "Future requests will require the new password") :
                    T("之后申请入房需要密码", "New requests will require a password"),
                    T("等候的人需重新申请，房内成员不受影响。", "Waiting requests are cancelled. Current members can stay."))), title);
        }
        finally { first.Password = repeat.Password = ""; }
    }
    private FrameworkElement MaintenancePanel(JsonNode? window)
    {
        var active = window.Bool("active");
        var revision = window.Num("revision");
        var duration = new NumberBox
        {
            Header = T("预计时长（1 至 1440 分钟）", "Duration (1–1440 minutes)"), Minimum = 1, Maximum = 1440, Value = 30,
            MaxWidth = 228, HorizontalAlignment = HorizontalAlignment.Left,
            SmallChange = 5, LargeChange = 30, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact
        };
        Identify(duration, "MaintenanceDuration");
        var end = window.Num("end");
        var overdue = active && end <= UnixNow;
        if (active && !overdue) maintenanceDeadline = end;
        var impact = T("候场会取消，成员暂时不能加入房间或发送新附件。现有通话可以继续。",
            "Waiting requests are cancelled. New room entries and uploads pause. Existing calls can continue.");
        var resume = T("成员可以加入房间并发送新附件。\n原先候场的成员需要重新申请。",
            "People can request entry and send new attachments again. Anyone who was waiting needs to reapply.");
        var manual = T("到达预计时间后，仍需手动结束维护。", "You must end maintenance manually, even after the estimated time.");
        var title = overdue ? T("已超过预计结束时间", "Past the estimated end time") :
            active ? T("维护中", "Maintenance in progress") : T("未开启维护", "Maintenance is off");
        var note = active ? T("仍在暂停入房和发送新附件。现有通话可以继续。", "Room entry and new uploads are paused. Current calls can continue.") : impact;
        var header = Line(Caption(title, note, 19), active ? Tile("\uE90F", Tone.Amber) : Illustration(Gull.Laptop, 60),
            active ? Pill(T("需手动结束", "Manual end"), Tone.Amber) : null);
        var action = Identify(ActionButton(active ? T("结束维护", "End maintenance") : T("开始维护", "Start maintenance"), () =>
        {
            var minutes = active ? 0 : duration.Value;
            if (!double.IsFinite(minutes) || Math.Truncate(minutes) != minutes || !active && minutes is < 1 or > 1440)
                throw new IOException("INVALID_MAINTENANCE");
            var details = active ? Stack(Line(Caption(T("恢复入房和发送附件", "Resume room entry and uploads"), resume, 17), Tile("\uE73E", Tone.Mint))) :
                Stack(Line(Heading(T($"预计维护 {minutes} 分钟", $"Estimated duration · {minutes} minutes"), 18), Tile("\uE823", Tone.Amber)),
                    Advisory(T("开始时会取消所有候场", "Starting cancels all waiting requests"),
                        T("成员暂时不能加入房间或发送新附件。现有通话可以继续。", "Room entry and new uploads pause. Existing calls can continue.")), Secondary(manual));
            return ChangeAdmin(new AdminChange("maintenance", Revision: revision, Minutes: (int)minutes), details);
        }, active, active ? "\uE73E" : "\uE823"), "ToggleMaintenance");
        if (active)
        {
            var times = Line(Caption(overdue ? T("原预计结束", "Original estimate") : T("预计结束", "Estimated end"), LocalTime(end)),
                Caption(T("开始时间", "Started"), LocalTime(window.Num("start"))));
            times.ColumnSpacing = 42;
            return Card(header, Inset(times),
                Line(Text(overdue ? T("维护仍然生效。准备就绪后请结束维护。", "Maintenance is still active. End it when ready.") :
                    T("结束后，成员可重新申请入房和发送附件。", "Ending maintenance restores room entry and file uploads."), 14, "ChirpAmberText"), trailing: action));
        }
        action.VerticalAlignment = VerticalAlignment.Bottom;
        var controls = Line(duration, trailing: action);
        controls.HorizontalAlignment = HorizontalAlignment.Left;
        controls.ColumnDefinitions[0].Width = GridLength.Auto;
        return Card(header, Rule(), controls, Secondary(manual));
    }
    private string AdminTitle(AdminChange form) => form.Action switch
    {
        "approve" => T("批准申请", "Approve application"), "reject" => T("拒绝申请", "Reject application"),
        "registration" => form.Open ? T("开放新注册", "Open registration") : T("关闭新注册", "Close registration"),
        "reset-name" => T("重置昵称", "Reset name"), "ban-device" => T("永久封禁设备", "Ban device permanently"),
        "ban-account" => T("永久封禁账号", "Ban account permanently"), "room/kick" => T("移出房间", "Remove from room"),
        "room/create" => T("创建房间", "Create room"), "room/rename" => T("保存名称", "Save room name"),
        "room/description" => T("保存说明", "Save description"), "room/password" => T("设置密码", "Set password"),
        "room/clear-password" => T("清除密码", "Clear password"), "room/delete" => T("删除房间", "Delete room"),
        "maintenance" => form.Minutes == 0 ? T("结束维护", "End maintenance") : T("开始维护", "Start maintenance"),
        _ => throw new IOException("INVALID")
    };

    private async Task ChangeAdmin(AdminChange form, FrameworkElement details, string? actionTitle = null)
    {
        if (adminWriting || !Online || !me.Bool("admin")) return;
        if (adminLoading || administration == null) throw new IOException("ADMIN_REFRESH_REQUIRED");
        adminWriting = true;
        int owner = sessionNumber;
        string id = "";
        var clock = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        try
        {
            string action = actionTitle ?? AdminTitle(form);
            var prepared = await Rpc("challenge", new { form });
            id = prepared.Str("id");
            if (id == "" || prepared.Str("action") != form.Action) throw new IOException("CONFIRMATION_EXPIRED");
            long expiry = prepared.Num("deadline");
            var remaining = Secondary("");
            var panel = Stack(Secondary((state?["site"]).Str("origin")), details);
            var danger = form.Action is "ban-device" or "ban-account" or "room/delete" or "room/kick" or "reject" or "room/clear-password" ||
                form.Action == "registration" && !form.Open || form.Action == "maintenance" && form.Minutes > 0;
            var box = Dialogs.Box(XamlRoot, action, panel, T("取消", "Cancel"), action, false,
                minWidth: 462, danger: danger, compactPadding: true);
            CheckBox? reviewed = null;
            if (form.Action == "approve")
            {
                var label = T("我已与申请人核对申请编号和完整设备指纹", "I checked the request ID and full device fingerprint with the applicant");
                reviewed = Acknowledgement("ReviewedApplication", label);
                box.FocusCloseOnOpen();
                var row = new Border { Style = Design("ChirpAcknowledgement"), Child = reviewed };
                reviewed.Checked += (_, _) => { row.Style = Design("ChirpReviewed"); Update(); };
                reviewed.Unchecked += (_, _) => { row.Style = Design("ChirpAcknowledgement"); Update(); };
                panel.Children.Add(row);
                panel.Spacing = 8;
            }
            TimedTitle(box, action, remaining, Coast.Beacon);
            void Update()
            {
                var left = Math.Max(0, (expiry - AudioService.Now + 999) / 1000);
                var time = PanelTime(left * 1000);
                remaining.Text = left > 0 ? T($"请在 {time} 内确认", $"Confirm within {time}") : Error("CONFIRMATION_EXPIRED");
                remaining.Style = Design(left <= 10 ? "ChirpDanger" : "ChirpSecondary");
                box.IsPrimaryButtonEnabled = left > 0 && (reviewed == null || reviewed.IsChecked == true);
            }
            Update();
            clock.Tick += (_, _) => Update();
            clock.Start();
            if (await Dialogs.Show(box) != ContentDialogResult.Primary || reviewed is { IsChecked: not true }) return;
            clock.Stop();
            RequireSession(owner);
            if (form.Action is "ban-device" or "ban-account" or "approve" or "room/delete") await LocalPresence();
            RequireSession(owner);
            if (expiry <= AudioService.Now) throw new IOException("CONFIRMATION_EXPIRED");
            if (form.Action == "maintenance" && form.Revision != AdminMaintenance().Num("revision") ||
                form.Action == "room/kick" && !lobby.Rows("rooms").Any(r => r.Str("room") == form.Room &&
                    r.Rows("members").Any(m => m.Str("entry") == form.Entry)))
                throw new IOException("ADMIN_REFRESH_REQUIRED");
            var ticket = id;
            id = "";
            try { await Rpc("commit", new { id = ticket }); }
            catch (IOException e) when (e.Message == "ADMIN_RESULT_UNCERTAIN" || e is not ProtocolException { Transient: false })
            {
                RequireSession(owner);
                adminRefresh++;
                adminLoading = false;
                adminLoadFailed = true;
                administration = null;
                RenderAdmin();
                throw new IOException("ADMIN_RESULT_UNCERTAIN", e);
            }
            Notice(T("管理操作已完成", "Change applied"), InfoBarSeverity.Success);
            try { await ReloadAdministration(); }
            catch (IOException) { Notice(T("更改已生效，请刷新列表。", "Change applied. Refresh the list."), InfoBarSeverity.Warning); }
        }
        finally
        {
            clock.Stop();
            if (id != "" && owner == sessionNumber) protocol?.Notify("cancelChallenge", new { id });
            if (owner == sessionNumber) adminWriting = false;
        }
    }
}
