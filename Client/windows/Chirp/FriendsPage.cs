using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private Grid? peoplePage;
    private SelectorBar? contactCategory;
    private ListView? contacts;
    private TextBlock? contactCount;
    private string contactsKey = "";
    private long validDirectoryUntil;

    private Grid FriendsView()
    {
        if (peoplePage != null) { RefreshContacts(); return peoplePage; }
        contactCategory = DirectoryTabs("FriendsCategory", T("好友分类", "Friends category"),
            T("已核验设备", "Verified devices"), T("黑名单", "Blacklist"));
        contactCount = Secondary("");
        contacts = Identify(ListBoxView(T("已核验设备和黑名单", "Verified devices and blacklist")), "ContactDirectory");
        var refresh = Identify(Tool("\uE72C", T("刷新好友", "Refresh friends"), Refresh), "RefreshFriends");
        var manage = Identify(ActionButton(T("管理未核验设备", "Manage unverified devices"), ManageTrust,
            glyph: "\uE8B7"), "ManageTrust");
        var title = Stack(Row(Heading(T("好友", "Friends"), 28), refresh), contactCount);
        title.Spacing = 4;
        var header = ShoreHeading(title, Coast.Sail, 96);
        contactCategory.SelectionChanged += (_, _) =>
        {
            manage.Visibility = Visible(SelectedTab(contactCategory) == 0);
            RefreshContacts(true);
            if (contacts.IsLoaded) Reveal(contacts, 5, 165);
        };
        peoplePage = DirectoryPage(header, contactCategory, contacts, manage);
        RefreshContacts(true);
        return peoplePage;
    }
    private void FriendsUpdated()
    {
        validDirectoryUntil = directory.Num("deadline");
        RefreshContacts();
    }
    private void RefreshContacts(bool force = false)
    {
        if (contacts is null || contactCategory == null || contactCount == null || !Online) return;
        var blacklist = SelectedTab(contactCategory) == 1;
        var rows = directory.List(blacklist ? "blacklist" : "friends");
        var digest = $"{directory.Num("used")}|{directory.Num("limit")}|{blacklist}|{call == null}|{validDirectoryUntil > AudioService.Now}|{rows.ToJsonString()}";
        if (!force && contactsKey == digest) return;
        contactsKey = digest;
        if (blacklist)
        {
            contacts.Items.Clear();
            var devices = rows.OfType<JsonNode>().OrderBy(MemberName, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(p => p.Str("id"), StringComparer.Ordinal).ToArray();
            contactCount.Text = T($"{devices.Length} 台设备 · 由服务器管理，仅供查看", $"{devices.Length} devices · This list is read-only and managed by the server.");
            if (devices.Length == 0)
                contacts.Items.Add(Card(EmptyState(Gull.Privacy, T("黑名单为空", "The blacklist is empty"),
                    T("目前没有被封禁的账号或被撤销授权的设备。", "The server lists no banned or revoked devices."))));
            else PageItems(contacts, devices, BlockedDeviceCard);
            return;
        }
        var friends = IdentityDirectory.Friends(rows.OfType<JsonNode>());
        var deviceCount = friends.Sum(f => f.Devices.Length);
        var expanded = contacts.Items.OfType<Expander>().Where(e => e.IsExpanded).Select(e => e.Tag).ToHashSet();
        contacts.Items.Clear();
        contactCount.Text = T($"{friends.Length} 位好友 · {deviceCount} 台设备 · 备注仅自己可见",
            $"{friends.Length} friends · {deviceCount} devices · Labels are private");
        var used = directory.Num("used");
        var limit = directory.Num("limit");
        if (limit > 0 && used >= limit)
        {
            var manage = ActionButton(T("查看可清理设备", "Review devices"), ManageTrust, glyph: "\uE8FD");
            contacts.Items.Add(Card(Line(TrustUsage(used, limit), Tile("\uE7BA", Tone.Amber), manage)));
        }
        if (friends.Length == 0)
        {
            var rooms = call == null ? Identify(ActionButton(T("查看房间", "Browse rooms"), () =>
            {
                Navigate("rooms");
                return Task.CompletedTask;
            }, true, "\uE80F"), "FriendsRooms") : null;
            var empty = EmptyState(Gull.Friends, T("还没有核验过的好友", "No verified friends yet"),
                T("和好友进入同一房间，点对方卡片上的 ⓘ。\n在成员详情里选择「发起核验」。", "Join the same room as your friend. Select ⓘ on their card, then Verify."), rooms);
            contacts.Items.Add(new Border { Style = Design("ChirpPanel"), Child = empty });
            return;
        }
        var duplicates = friends.GroupBy(f => f.Profile.Str("label"), StringComparer.CurrentCultureIgnoreCase)
            .Where(g => g.Count() > 1).Select(g => g.Key).ToHashSet(StringComparer.CurrentCultureIgnoreCase);
        PageItems(contacts, friends, f => FriendCard(f, expanded.Contains(f.Profile.Str("account")), duplicates.Contains(f.Profile.Str("label"))));
    }
    private void PageItems<TItem>(ListView list, TItem[] rows, Func<TItem, FrameworkElement> make)
    {
        int position = 0;
        // Bound avatar work and XAML creation for large site directories.
        void Append()
        {
            int end = Math.Min(rows.Length, position + 40);
            while (position < end) list.Items.Add(make(rows[position++]));
            if (position < rows.Length)
            {
                var more = new Button { Content = T("显示更多", "Show more"), Style = Design("ChirpButton"), HorizontalAlignment = HorizontalAlignment.Center };
                more.Click += (_, _) => { list.Items.Remove(more); Append(); };
                list.Items.Add(more);
            }
        }
        Append();
    }
    // Let the ListView reveal just the missing part of a newly opened card.
    // Restoring expanded rows during a refresh must not move the reader.
    private Expander RevealContact(Expander card)
    {
        bool requested = false;
        card.Expanding += (_, _) => requested = card.IsLoaded && card.ActualHeight > 0;
        card.SizeChanged += (_, e) =>
        {
            if (!requested || e.NewSize.Height <= e.PreviousSize.Height) return;
            requested = false;
            card.DispatcherQueue.TryEnqueue(() =>
            {
                if (!card.IsLoaded || !card.IsExpanded || contacts is not { ActualHeight: > 0 }) return;
                var height = Math.Min(card.ActualHeight, contacts.ActualHeight);
                card.StartBringIntoView(new BringIntoViewOptions
                {
                    AnimationDesired = systemUI.AnimationsEnabled,
                    TargetRect = new Windows.Foundation.Rect(0, 0, card.ActualWidth, height)
                });
            });
        };
        return card;
    }
    private Expander BlockedDeviceCard(JsonNode row)
    {
        var who = MemberName(row);
        var reason = DeviceStatus(row);
        var summary = Caption(who, T("设备指纹 ", "Fingerprint ") + Short(row.Str("fingerprint")));
        var blockedHeader = Line(summary, Portrait(row, 42), Pill(reason, Tone.Rose));
        blockedHeader.Padding = new Thickness(2, 12, 6, 12);
        return RevealContact(Identify(Disclosure(blockedHeader, DeviceReferences(row),
            T($"查看 {who} 的设备和指纹，{reason}", $"Device and fingerprint for {who}, {reason}")), "BlockedDevice_" + row.Str("id")));
    }

    private Expander FriendCard(FriendAccount friend, bool expanded, bool duplicate)
    {
        var row = friend.Profile;
        var account = row.Str("account");
        var who = row.Str("label");
        var name = row.Str("name");
        var count = friend.Devices.Length;
        var devices = T($"{count} 台设备", count == 1 ? "1 device" : $"{count} devices");
        var subtitle = name == "" || name == who ? "" : T($"昵称 · {name}", $"Nickname · {name}");
        if (duplicate) subtitle = T("账号 ", "Account ") + Short(account);
        var title = Caption(who, subtitle);
        var display = (TextBlock)title.Children[0];
        display.MaxLines = 2;
        display.TextTrimming = TextTrimming.CharacterEllipsis;
        ToolTipService.SetToolTip(display, who);
        var portrait = Portrait(row, 46);
        SetPortraitName(portrait, who);
        var unavailable = friend.Devices.Count(d => !IsAuthorized(d));
        var badge = unavailable > 0 ? Pill(T($"{unavailable} 台授权不可用", $"{unavailable} unavailable"), Tone.Amber) : Pill(devices);
        var header = Line(title, portrait, badge);
        header.Padding = new Thickness(2, 12, 6, 12);
        var details = Stack();
        var card = Identify(Disclosure(header, details, $"{who} · {devices}"), "FriendAccount_" + account);
        card.Tag = account;
        card.Expanding += (_, _) =>
        {
            if (details.Children.Count != 0) return;
            var edit = ActionButton(T("编辑备注", "Edit label"), () => EditFriend(row, false), glyph: "\uE70F");
            details.Children.Add(Line(Secondary(T("账号 ", "Account ") + Short(account, 16)), trailing: edit));
            foreach (var device in friend.Devices)
            {
                details.Children.Add(Rule());
                details.Children.Add(FriendDevice(device));
            }
        };
        card.IsExpanded = expanded;
        return RevealContact(card);
    }

    private FrameworkElement FriendDevice(JsonNode row)
    {
        var verified = IsAuthorized(row);
        var status = verified ? T("授权有效", "Authorized") : T("授权不可用", "Unavailable");
        var identity = Stack(Row(PlatformBadge(row), Pill(status, verified ? Tone.Mint : Tone.Amber)),
            Secondary(T("设备指纹 ", "Fingerprint ") + Short(row.Str("fingerprint"))));
        identity.Spacing = 5;
        var info = ActionButton(T("查看设备和指纹", "Device and fingerprint"),
            () => FriendDetails(row), glyph: "\uE946");
        var remove = QuietButton(T("移除信任", "Remove trust"), () => EditFriend(row, true));
        remove.Style = Design("ChirpQuietDanger");
        return Identify(Line(identity, trailing: Row(info, remove)), "FriendDevice_" + row.Str("id"));
    }

    private bool IsAuthorized(JsonNode row) => row.Bool("authorized") && validDirectoryUntil > AudioService.Now;

    private Grid FriendHeading(JsonNode row)
    {
        var name = row.Str("name");
        var label = row.Str("label");
        var title = Caption(label, name == "" || name == label ? "" : T($"昵称 · {name}", $"Nickname · {name}"), 18);
        var portrait = Portrait(row, 52);
        SetPortraitName(portrait, label);
        return Line(title, portrait, PlatformBadge(row));
    }

    private StackPanel DeviceReferences(JsonNode row) =>
        Stack(CodeField(T("设备指纹", "Device fingerprint"), row.Str("fingerprint")),
            DetailSection(T("账号与设备编号", "Account and device IDs"), "\uE8D7", DeviceFields(row, false),
                "DeviceReferences_" + row.Str("fingerprint")));

    private StackPanel TrustIdentifiers(JsonNode row)
    {
        var details = DeviceFields(row, false);
        details.Children.Insert(0, CodeField(T("设备指纹", "Device fingerprint"), row.Str("fingerprint")));
        details.Spacing = 8;
        return details;
    }

    private Task FriendDetails(JsonNode row)
    {
        var authorized = IsAuthorized(row);
        var status = authorized ? Pill(T("授权有效", "Authorized"), Tone.Mint) : Pill(T("授权不可用", "Unavailable"), Tone.Amber);
        return Read(T("好友设备", "Friend’s device"), Stack(FriendHeading(row),
            Line(Secondary(T("平台信息由设备提供。", "Platform reported by this device.")), status), DeviceReferences(row)));
    }

    private FrameworkElement LabelGuide(TextBox input, JsonNode peer, bool inRoom = false)
    {
        var count = Secondary("");
        var nickname = peer.Str("name");
        Button? fill = null;
        if (!inRoom && DesktopText.ValidLabel(nickname))
        {
            fill = Identify(new Button { Content = T("填入对方昵称", "Use their nickname"), Style = Design("ChirpButton") }, "UseFriendNickname");
            fill.Click += (_, _) =>
            {
                if (!input.IsEnabled) return;
                input.Text = nickname;
            };
        }
        void Update()
        {
            var value = input.Text.Trim();
            int length = value.EnumerateRunes().Count();
            if (inRoom)
            {
                count.Text = length > 80 ? T("备注最多 80 个字符。", "Use up to 80 characters.") :
                    T("请换一个备注名。", "Choose a different name.");
                count.Visibility = Visible(value.Length > 0 && !DesktopText.ValidLabel(value));
            }
            else count.Text = (value.Length == 0 || DesktopText.ValidLabel(value) ? "" : T("请输入有效备注。", "Enter a valid label. ")) +
                    T($"{length} / 80 个字符", $"{length} / 80 characters");
            if (fill != null) fill.IsEnabled = input.IsEnabled && input.Text != nickname;
        }
        input.TextChanged += (_, _) => Update();
        input.IsEnabledChanged += (_, _) => Update();
        Update();
        if (inRoom) return Stack(input, count);
        return Line(count, trailing: fill);
    }

    private async Task EditFriend(JsonNode row, bool remove)
    {
        var previous = row.Str("label");
        string label = "";
        if (remove)
        {
            var panel = Stack(FriendHeading(row),
                Advisory(T("只影响这台电脑", "Only on this PC"),
                    T("将移除对该设备的信任并隐藏备注。其他设备和服务器不受影响。", "This PC will stop trusting the device and hide the label. Your other devices and the server won’t change.")),
                Text(T("通话会继续，核验进度会更新。你可以在房间里重新核验。", "Your call continues and the room’s verification status updates. You can verify again in the room.")),
                DetailSection(T("设备指纹与编号", "Fingerprint and IDs"), "\uE8D7", TrustIdentifiers(row), "RemoveDeviceDetails"));
            var box = Dialogs.Box(XamlRoot, T("移除对此设备的信任？", "Remove trust in this device?"), panel,
                T("保留信任", "Keep trust"), T("移除信任", "Remove trust"), false, danger: true, compactPadding: true);
            if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
        }
        else
        {
            var input = Identify(new TextBox { Header = T("好友备注", "Friend label"), Text = previous, MaxLength = 160 }, "EditPrivateLabel");
            var box = Dialogs.Box(XamlRoot, T("编辑备注", "Edit label"),
                Stack(Line(Caption(row.Str("name").Length > 0 ? row.Str("name") : previous, T("账号 ", "Account ") + Short(row.Str("account"), 18)), Portrait(row, 42)), input, LabelGuide(input, row),
                    Secondary(T("备注仅自己可见，在你的设备间加密同步。\n同一好友的已核验设备共用这条备注。",
                        "Only you can see this label. It applies to all verified devices for this friend and syncs privately across your devices."))),
                T("取消", "Cancel"), T("保存", "Save"));
            box.IsPrimaryButtonEnabled = false;
            input.TextChanged += (_, _) =>
            {
                var value = input.Text.Trim();
                box.IsPrimaryButtonEnabled = value != previous && DesktopText.ValidLabel(value);
            };
            if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
            label = input.Text.Trim();
            if (label == previous || !DesktopText.ValidLabel(label)) return;
        }
        var updated = await Rpc("friend", new
        {
            action = remove ? "remove" : "rename", account = row.Str("account"), device = row.Str("id"),
            fingerprint = row.Str("fingerprint"), previous, label
        });
        directory = SessionOrder.Latest(directory, updated);
        FriendsUpdated();
    }
}
