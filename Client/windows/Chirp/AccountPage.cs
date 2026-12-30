using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private ScrollViewer? accountPage;
    private ContentControl? summaryHost, devicesHost;
    private JsonNode? personalDevices;
    private string profileStamp = "";
    private int deviceRequest;
    private bool deviceLoadFailed;

    private ScrollViewer ProfileView()
    {
        if (accountPage != null)
        {
            RefreshProfile();
            _ = Run(LoadDevices, false);
            return accountPage;
        }
        summaryHost = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        devicesHost = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        accountPage = Article(Line(Heading(T("我的账号", "My account"), 28),
                trailing: Identify(SignOutButton(true), "SignOut")),
            summaryHost,
            Line(Caption(T("个人设备", "My devices"), T("展开核对完整指纹，或撤销其他设备的登录权限。", "Expand to check full fingerprints or revoke another device."), 19),
                trailing: Identify(Tool("\uE72C", T("刷新设备列表", "Refresh devices"), LoadDevices), "RefreshDevices")),
            devicesHost,
            new Border
            {
                Style = Design("ChirpCard"), Padding = new Thickness(16, 14, 20, 14), Margin = new Thickness(0, 10, 0, 0),
                Child = DeleteAccountRow("DeleteAccount")
            });
        RefreshProfile();
        _ = Run(LoadDevices, false);
        return accountPage;
    }
    private Grid ProfileCover(FrameworkElement avatar, TextBlock name, TextBlock hint, bool admin, bool preview)
    {
        var face = new Border { Child = avatar, Style = Design("ChirpPortraitFrame") };
        name.Style = hint.Style = Design("ChirpOnCover");
        name.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
        name.MaxLines = 2;
        name.TextTrimming = hint.TextTrimming = TextTrimming.CharacterEllipsis;
        hint.MaxLines = 2;
        if (!preview) ToolTipService.SetToolTip(hint, hint.Text);
        var identity = Stack(name, hint);
        if (admin) identity.Children.Insert(0, CoverLabel(T("管理员", "Admin")));
        identity.Spacing = 6;
        identity.VerticalAlignment = VerticalAlignment.Center;
        var headline = Line(identity, face);
        headline.ColumnSpacing = 19;
        var cover = Cover(Coast.Tide, headline, preview ? 134 : 168);
        if (!preview) cover.CornerRadius = new CornerRadius(16, 16, 0, 0);
        var root = new Grid { Children = { cover } };
        root.SizeChanged += (_, args) =>
        {
            var width = args.NewSize.Width;
            headline.Margin = new Thickness(0, 0, width * (preview ? .12 : .38), 0);
            cover.MinHeight = Math.Max(preview ? 134 : 168, width / 4.3);
        };
        return root;
    }

    private void RefreshProfile()
    {
        if (accountPage == null || summaryHost == null || !Online || me == null) return;
        var profile = lobby?["profile"] ?? me;
        var attempt = state?["pairAttempt"];
        var stamp = profile.ToJsonString() + me.List("reviews").ToJsonString() + attempt.Str("device");
        if (stamp == profileStamp) return;
        profileStamp = stamp;
        var actions = Row(
            Identify(ActionButton(T("编辑个人资料", "Edit profile"), EditProfile, true, "\uE70F"), "EditProfile"),
            Identify(NeedsTime(ActionButton(T("授权新设备", "Authorize new device"), ReceivePairingCode, glyph: "\uE8CC")), "AuthorizeDevice"));
        actions.Margin = new Thickness(18, 16, 18, 16);
        var identity = Stack(Heading(T("这台电脑", "This PC"), 17), DeviceFields(me));
        if (state?["site"] is { } site)
        {
            identity.Children.Add(Rule());
            identity.Children.Add(SiteIdentity(site));
        }
        var title = T("本机身份与服务器信息", "Identity and server details");
        var header = Line(Caption(title, T("查看和复制编号、指纹与服务器地址", "View and copy IDs, fingerprints and the server address")), Illustration(Gull.Identity, SettingArtSize));
        var credentials = Identify(RecordDetails(title, header, identity, false), "AccountDetails");
        var name = Heading(MemberName(profile), 28);
        ToolTipService.SetToolTip(name, name.Text);
        var info = Stack(ProfileCover(Portrait(profile, 78), name, Text((state?["site"]).Str("origin"), 14),
            me.Bool("admin"), false), actions);
        info.Spacing = 0;
        var summary = Stack(new Border { Style = Design("ChirpPanel"), Child = info }, credentials);
        // A different successful sign-in never confirms the last pairing attempt.
        if (attempt == null) summaryHost.Content = summary;
        else
        {
            var local = me.Str("device") == "" ? me.Str("id") : me.Str("device");
            var paired = attempt.Str("device");
            var ids = Stack(CodeField(T("最近配对的设备编号", "Last paired device ID"), paired));
            if (local.Length != 0) ids.Children.Add(CodeField(T("这台电脑的设备编号", "This PC’s device ID"), local));
            ids.Spacing = 7;
            var different = local.Length != 0 && paired.Length != 0 && local != paired;
            var note = Advisory(different
                    ? T("上次配对的设备与当前设备编号不同", "Your last pairing used a different device ID")
                    : T("上次配对仍待核对", "Review your previous pairing"),
                T("请退出登录，在账号选择页检查上次配对。", "Sign out and check your last pairing on the account screen."));
            summaryHost.Content = Stack(summary, Identify(Stack(note, ids), "ReviewLastPairing"));
        }
        RenderDevices();
    }
    private void ApplyProfile(JsonNode? profile)
    {
        if (profile is null || me == null || lobby == null || profile.Str("account") != CurrentUser ||
            profile.Num("revision") < (lobby["profile"]).Num("revision")) return;
        lobby["profile"] = profile.DeepClone();
        me["name"] = profile.Str("name");
        UpdateWorkspaceIdentity();
        RefreshProfile();
    }
    private void ShowPersonalDevices()
    {
        Navigate("profile");
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            if (section != "profile" || accountPage is not { } view || devicesHost is not { IsLoaded: true } host) return;
            var top = host.TransformToVisual(view).TransformPoint(default).Y + view.VerticalOffset;
            view.ChangeView(null, Math.Max(0, top - 86), null, true);
        });
    }

    private async Task LoadDevices()
    {
        if (!Online) return;
        int request = ++deviceRequest;
        JsonNode? result;
        try { result = await Rpc("devices"); }
        catch (IOException) when (Online && request == deviceRequest)
        {
            deviceLoadFailed = true;
            RenderDevices();
            throw;
        }
        if (!Online || request != deviceRequest) return;
        deviceLoadFailed = false;
        personalDevices = result;
        me = result?["me"] ?? me;
        RefreshProfile();
        RenderDevices();
    }
    private string DeviceStatus(JsonNode row) =>
        row.Bool("banned") ? T("账号已封禁", "Account banned") :
        row.Bool("revoked") ? T("设备授权已撤销", "Revoked") :
        row.Bool("self") ? T("本机", "This PC") : T("已登记", "Registered");

    private static Expander RecordDetails(string name, Grid header, FrameworkElement content, bool expanded)
    {
        header.Margin = new Thickness(0, 12, 0, 12);
        var item = Disclosure(header, content, name);
        item.IsExpanded = expanded;
        return item;
    }

    private Button DismissDeviceReview(string fingerprint) =>
        ActionButton(T("仅移除本机提醒", "Dismiss reminder"), async () =>
        {
            if (!await Ask(T("移除这条配对提醒？", "Dismiss this pairing reminder?"),
                Stack(Text(T("只移除这台电脑上的提醒。新设备仍有登录权限。请先在新设备上核对指纹。",
                    "This only dismisses the reminder on this PC. The new device keeps its access. Compare the fingerprint on that device first.")),
                    CodeField(T("设备指纹", "Device fingerprint"), fingerprint)),
                T("仅移除本机提醒", "Dismiss on this PC"), true)) return;
            me = await Rpc("review", new { fingerprint });
            RefreshProfile();
        });

    private void RenderDevices()
    {
        if (devicesHost == null || !Online) return;
        UpdateAccountBadges();
        var list = Stack();
        var reviews = me.Rows("reviews").Select(item => item.ToString()).Where(fp => fp != "").ToHashSet(StringComparer.Ordinal);
        JsonNode[] devices = deviceLoadFailed ? [] : personalDevices.Rows("items").ToArray();
        if (reviews.Count > 0)
        {
            list.Children.Add(Advisory(T($"{reviews.Count} 台新设备待核对", $"New devices to review ({reviews.Count})"),
                T("先在新设备上核对编号并尝试登录。配对超时不代表失败。\n确认无法继续时，再核对完整指纹，决定是否撤销授权。",
                    "Check the ID on the new device and try signing in. A timeout alone doesn’t mean pairing failed.\nIf you can’t continue, compare the full fingerprint before revoking access.")));
            var known = devices.Select(row => row.Str("fingerprint")).ToHashSet(StringComparer.Ordinal);
            foreach (var fingerprint in reviews.Except(known))
                list.Children.Add(Card(Secondary(T("登记结果待核对，请刷新列表查找此指纹。", "Refresh the list to check whether this fingerprint was registered.")),
                    CodeField(T("设备指纹", "Device fingerprint"), fingerprint), DismissDeviceReview(fingerprint)));
        }
        if (deviceLoadFailed)
            list.Children.Add(Card(Secondary(T("刷新失败，请再次获取设备列表后再操作。", "Could not refresh devices. Reload the list before making changes.")),
                ActionButton(T("重新获取", "Retry"), LoadDevices, glyph: "\uE72C")));
        else if (personalDevices == null) list.Children.Add(Secondary(T("正在获取设备列表…", "Getting devices…")));
        else foreach (var row in devices.OrderBy(r => IdentityDirectory.ReviewPriority(r, reviews)))
        {
            var fingerprint = row.Str("fingerprint");
            var review = reviews.Contains(fingerprint);
            var own = row.Bool("self");
            var unavailable = row.Bool("revoked") || row.Bool("banned");
            var canRevoke = !own && !unavailable;
            var details = Stack();
            if (canRevoke)
                details.Children.Add(Secondary(T("请核对另一台设备上的编号和完整指纹。", "Match the ID and full fingerprint on the other device.")));
            else if (unavailable)
                details.Children.Add(Secondary(T("这台设备已无法登录此账号。", "This device can no longer sign in to this account.")));
            details.Children.Add(CodeField(T("设备编号", "Device ID"), row.Str("id")));
            details.Children.Add(CodeField(T("设备指纹", "Device fingerprint"), fingerprint));
            if (review) details.Children.Add(Line(Secondary(T("只清除本机提示，登录权限不变。", "Only the local reminder is removed. Access won’t change.")),
                trailing: DismissDeviceReview(fingerprint)));
            if (canRevoke)
            {
                var revoke = Identify(DestructiveButton(T("撤销登录权限", "Revoke access"), () => Revoke(row), "\uE711"), "Revoke_" + row.Str("id"));
                details.Children.Add(Line(Secondary(T("永久撤销后，所选设备将无法再登录。", "The selected device will permanently lose access.")), trailing: revoke));
            }
            var id = row.Str("id");
            var code = id.Length > 14 ? $"{id[..6]}…{id[^6..]}" : id;
            var summary = T($"设备编号 {code}", $"Device ID {code}");
            var title = own ? T("这台电脑", "This PC") : T($"设备 · {code}", $"Device · {code}");
            var tone = unavailable ? Tone.Rose : review ? Tone.Amber : own ? Tone.Mint : Tone.Blue;
            var status = review && !unavailable ? T("待核对", "Review") : own && !unavailable ? T("正在使用", "In use") : DeviceStatus(row);
            FrameworkElement icon = own && !unavailable ? Illustration(Gull.Laptop, SettingArtSize) : Tile("\uE8CC", tone);
            var header = Line(Caption(title, own ? summary : ""), icon, Pill(status, tone));
            list.Children.Add(Identify(RecordDetails($"{summary} · {status}", header, details, review), "PersonalDevice_" + id));
        }
        devicesHost.Content = list;
    }
    private async Task Revoke(JsonNode row)
    {
        int owner = sessionNumber;
        int request = deviceRequest;
        if (!await Ask(T("撤销所选设备的登录权限？", "Revoke access for the selected device?"),
            Stack(Line(Caption(MemberName(row), (state?["site"]).Str("origin"), 17), Portrait(row, 46)),
                Advisory(T("所选设备将永久失去登录权限", "The selected device will permanently lose access"),
                    T("请核对设备编号和完整指纹，并检查它曾授权的其他设备。", "Check the device ID and full fingerprint. Review any devices it previously authorized."), true),
                CodeField(T("要撤销的设备编号", "Device to revoke"), row.Str("id")),
                CodeField(T("设备指纹", "Device fingerprint"), row.Str("fingerprint")),
                DetailSection(T("核对所属账号", "Check the account"), "\uE77B",
                    CodeField(T("账号编号", "Account ID"), row.Str("account")), "RevokeAccountDetails")),
            T("永久撤销", "Revoke permanently"), danger: true)) return;
        await LocalPresence();
        RequireSession(owner);
        if (deviceLoadFailed || request != deviceRequest || row.Str("account") != CurrentUser || row.Bool("self"))
            throw new IOException("IDENTITY_CHANGED");
        await Rpc("revoke", new { device = row.Str("id"), fingerprint = row.Str("fingerprint") });
        Notice(T("设备已撤销", "Device revoked"), InfoBarSeverity.Success);
        await LoadDevices();
    }
}
