using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private Button MemberInfoButton(string id, string name, JsonNode? message = null)
    {
        var host = new Border();
        var flyout = new Flyout
        {
            Content = host, FlyoutPresenterStyle = Design(message == null ? "ChirpMemberFlyout" : "ChirpMessageFlyout"),
            ShouldConstrainToRootBounds = false
        };
        var size = message == null ? 32 : 28;
        var info = new Button
        {
            Style = Design("ChirpTool"), Content = Glyph("\uE946", size / 2), ContextFlyout = flyout,
            Width = size, Height = size, MinHeight = size
        };
        info.Click += (_, _) => { if (info.IsLoaded) flyout.ShowAt(info); };
        Label(info, name + " · " + (message == null ? T("成员信息", "Member details") :
            T("发送时的设备与接收范围", "Devices and recipients at send time")));

        // Rebuild only on open. Chat cells can be recycled, and the roster can
        // change while a card stays visible or its details are open.
        DispatcherTimer? timer = null;
        flyout.Opening += (_, _) =>
        {
            var entry = Entry;
            var owner = sessionNumber;
            bool InRoom() => owner == sessionNumber && entry != "" && entry == Entry && Online &&
                section == "stage" && call.Bool("formal") && info.IsLoaded;
            JsonNode? Peer() => !InRoom() ? null : message != null ? ChatAccess.CurrentAuthor(call, message) :
                call.Rows("peers").FirstOrDefault(p => p.Str("id") == id && p.Bool("formal") && p.Bool("confirmed"));

            var live = Peer();
            var panel = Identify(Stack(), "MemberDetails");
            var scroll = Scroll(panel);
            scroll.Width = 358;
            scroll.MaxHeight = Math.Min(XamlRoot.Size.Height - 84, 608);
            scroll.Padding = new Thickness(3, 3, 6, 4);
            host.Child = scroll;
            var refresh = BuildMemberDetails(panel, scroll, live, message, Peer, flyout);
            refresh(live);
            timer?.Stop();
            timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
            timer.Tick += (_, _) =>
            {
                var current = Peer();
                if (!InRoom() || (message == null && live != null && current == null)) flyout.Hide();
                else refresh(current);
            };
            timer.Start();
        };
        flyout.Closed += (_, _) =>
        {
            timer?.Stop();
            timer = null;
            host.Child = null;
        };
        info.Unloaded += (_, _) => flyout.Hide();
        return info;
    }

    private static Expander DetailSection(string title, string icon, FrameworkElement content, string id)
    {
        var mark = Glyph(icon);
        mark.Style = Design("ChirpQuietIcon");
        var header = Line(Text(title), mark);
        header.ColumnSpacing = 10;
        return Identify(Disclosure(header, content, title), id);
    }

    private Grid MemberHeading(JsonNode person, TextBlock status, FrameworkElement? trailing = null, bool verification = false, bool member = false)
    {
        var name = NameHeading(MemberName(person), 18);
        var profile = Stack();
        if (verification || member)
        {
            // Keep the platform with the peer through invitation, comparison and confirmation.
            var identity = Line(name, trailing: Identify(PlatformBadge(person, compact: member), member ? "MemberPlatform" : "VerificationPlatform"));
            identity.HorizontalAlignment = HorizontalAlignment.Left;
            identity.ColumnSpacing = 8;
            profile.Children.Add(identity);
        }
        else profile.Children.Add(name);
        profile.Children.Add(status);
        profile.Spacing = 3;
        profile.VerticalAlignment = VerticalAlignment.Center;
        if (member) return Line(profile, Portrait(person, 46), trailing);
        return Line(trailing == null ? profile : WithActions(profile, trailing, verification ? 302 : 212), Portrait(person, 48));
    }

    private void ShowMemberTrust(TextBlock text, JsonNode member)
    {
        var trust = member.Str("trust");
        text.Style = Design(trust switch
        {
            "verified" => "ChirpMintText", "blocked" => "ChirpDanger",
            "newDevice" or "seen" => "ChirpAmberText", _ => "ChirpSecondary"
        });
        text.Text = trust switch
        {
            "self" => T("我的设备", "My device"),
            "verified" => T("你已核验这台设备", "Verified by you"),
            "seen" => T("你还未核验", "Not yet verified"),
            _ => Trust(trust)
        };
    }

    private Action<JsonNode?> BuildMemberDetails(StackPanel panel, ScrollViewer scroll, JsonNode? live, JsonNode? message,
        Func<JsonNode?> peer, Flyout flyout)
    {
        var current = Stack();
        if (message != null && live != null && !live.Bool("self"))
        {
            // Keep the original delivery context beside the live call controls.
            var snapshot = new StackPanel { Width = 338 };
            current.Width = 342;
            current.Margin = new Thickness(22, 0, 0, 0);
            var columns = new Grid();
            columns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            columns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            columns.Children.Add(snapshot);
            columns.Children.Add(current);
            Grid.SetColumn(current, 1);
            scroll.Width = double.NaN;
            panel.Children.Add(columns);
            panel = snapshot;
        }
        var person = message == null ? live : message["author"];
        var checkHost = new Grid { VerticalAlignment = VerticalAlignment.Center };
        var showInline = message == null && live != null && !live.Bool("self");
        var description = Secondary("");
        if (message != null)
        {
            panel.Spacing = 9;
            var time = DateTimeOffset.FromUnixTimeMilliseconds(message.Num("sentAt")).ToLocalTime().ToString("HH:mm", DisplayCulture);
            panel.Children.Add(Line(Secondary(T("发送时的设备", "Device at send time")), trailing: Secondary(time)));
        }
        if (person != null)
        {
            ShowMemberTrust(description, person);
            panel.Children.Add(showInline ? MemberHeading(person, description, checkHost, member: true) :
                MemberHeading(person, description, PlatformBadge(person)));
        }
        else panel.Children.Add(Secondary(T("暂无设备信息", "Device details unavailable")));

        Expander? identity = null;
        if (person != null)
        {
            var fields = DeviceFields(person, includeFingerprint: false);
            if (person.Str("fingerprint") != "")
                fields.Children.Insert(0, Identify(CodeField(T("设备指纹", "Device fingerprint"), person.Str("fingerprint")), "MemberFingerprint"));
            if (person.Str("name") is { Length: > 0 } nickname && MemberName(person) != nickname)
                fields.Children.Insert(0, Caption(T("站点昵称", "Site nickname"), nickname, 14));
            fields.Spacing = 6;
            foreach (var field in fields.Children.OfType<Border>())
                field.Padding = new Thickness(12, 4, 12, 7);
            identity = DetailSection(T("设备指纹与账号", "Device and account"), "\uE946", fields, "MemberIdentity");
        }
        // Message identity and audience always come from the original snapshot.
        // Only the separate call controls follow the current roster.
        if (message != null)
        {
            if (identity != null) panel.Children.Add(identity);
            var audience = message.Rows("audience").ToArray();
            var label = T($"接收范围 · {audience.Length} 人", $"Recipients · {audience.Length}");
            var people = string.Join(T("、", ", "), audience.Select(MemberName));
            var names = Secondary(people.Length > 0 ? people : T("只有我", "Only me"));
            names.MaxLines = 1;
            names.TextTrimming = TextTrimming.CharacterEllipsis;
            var title = Stack(Heading(label, 14), names);
            title.Spacing = 2;
            var mark = Glyph("\uE716");
            mark.Style = Design("ChirpQuietIcon");
            var header = Line(title, mark);
            header.ColumnSpacing = 10;
            var records = RecipientPanel(audience);
            if (audience.Length > 0)
                records.Children.Insert(0, Secondary(T("发送时的接收名单，之后加入的人看不到这条消息。", "Recipients at send time. Later arrivals can’t see this message.")));
            var details = Identify(Disclosure(header, records, label), "MessageDevices");
            details.Expanding += (_, _) => names.Visibility = Visibility.Collapsed;
            details.Collapsed += (_, _) => names.Visibility = Visibility.Visible;
            AutomationProperties.SetHelpText(details, names.Text);
            panel.Children.Add(details);
        }
        Action<JsonNode>? refreshAudio = null;
        if (live != null && !live.Bool("self"))
        {
            if (message != null)
            {
                current.Spacing = 8;
                var title = T("当前通话", "Current call") + " · " + MemberName(live);
                current.Children.Add(Line(NameHeading(title, 15), trailing: checkHost));
            }
            var audioPanel = MemberAudio(live.Str("id"), peer);
            refreshAudio = audioPanel.Refresh;
            current.Children.Add(audioPanel.View);
            if (message == null) panel.Children.Add(current);
        }
        if (message == null && identity != null) panel.Children.Add(identity);

        // Keep the exact invite bound to the button. A queued Review click
        // must never become a new outgoing verification after an update.
        (string Token, string Invitation, CheckAction Action) shown = default;
        void Refresh(JsonNode? member)
        {
            if (refreshAudio == null) return;
            current.Visibility = Visible(member != null);
            if (member == null) return;
            refreshAudio(member);
            if (message == null) ShowMemberTrust(description, member);
            var invite = IdentityDirectory.InvitationFor(IdentityDirectory.Invitations(call, lobby), member);
            var kind = CheckActionFor(member, invite);
            checkHost.Visibility = Visible(CanCheck(member));
            var key = (member.Str("verification"), invite.Str("id"), kind);
            if (shown == key) return;
            shown = key;
            checkHost.Children.Clear();
            var check = Identify(CheckButton(member, kind, () =>
            {
                flyout.Hide();
                return CheckMember(member, invite);
            }), "CheckDevice_" + member.Str("id"));
            check.MinHeight = 36;
            check.Padding = new Thickness(10, 5, 10, 5);
            checkHost.Children.Add(check);
        }
        return Refresh;
    }
}
