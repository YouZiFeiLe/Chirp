using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private readonly RoomHistory roomHistory = new();
    private RoomSecurity securityView = RoomSecurity.Pending;
    private SecurityStrip? announcement;
    private Border? stageAdvisory;
    private Action? verificationProgressChanged;
    private sealed record SecurityStrip(Border Bar, FontIcon Icon, TextBlock Title);

    private string DeviceDescription(JsonNode person)
    {
        var trust = Trust(person.Str("trust"));
        var siteName = person.Str("name");
        if (siteName == "") return trust;
        return IdentityDirectory.PrivateLabel(person) != ""
            ? T($"私人备注 · {trust} · 站点昵称 {siteName}", $"Private label · {trust} · Site name {siteName}")
            : T($"站点昵称 · {trust}", $"Site name · {trust}");
    }

    private string PairText(PairStatus status) => status switch
    {
        PairStatus.Complete => T("已双向核验", "Mutually verified"),
        PairStatus.CheckDevice => T("待你核验", "Needs your verification"),
        PairStatus.WaitingForPeer => T("你已核验，等待对方核验", "Verified here, waiting for them"),
        PairStatus.Incomplete => T("尚未完成", "Incomplete"),
        _ => T("等待确认", "Awaiting confirmation")
    };

    private string SecurityTitle => securityView.Level switch
    {
        "unsafe" => T("安全异常", "Security issue"),
        "solo" => T("仅你一人", "Only you"),
        "limited" => T("安全等级受限", "Limited security"),
        "verified" => T("安全等级已就绪", "Security ready"),
        _ when roomHistory.Changed => T("名单已变，正在确认", "Members changed"),
        _ when securityView.AllMine => T("等待其他成员的核验结果", "Waiting for other members"),
        _ => T("正在确认核验状态", "Checking verification")
    };

    private string SecurityCount => securityView.Total == 0 ? "" :
        T($"已核验 {securityView.Done}/{securityView.Total} 对", $"{securityView.Done}/{securityView.Total} pairs verified");

    private string SecurityAdvice() => securityView.Level switch
    {
        "unsafe" => T("无法确认成员身份、授权或核验报告。请停止交流，离开后检查设备和授权。",
            "A device, authorization or verification report couldn’t be validated. Stop sharing, leave and check devices and access."),
        "solo" => T("其他人加入后，你们可以在这里核对安全码，确认彼此的身份。",
            "Once someone joins, you can compare security codes here to confirm each other’s identity."),
        "limited" when securityView.AllMine => T("请其他成员互相核对安全码。全部完成前，请避免交流敏感内容。",
            "The other members still need to verify each other. Avoid sensitive topics until they finish."),
        "limited" => (HasPermit ? T("通话已端到端加密。", "The call is end-to-end encrypted. ") : "") +
            T("部分成员尚未互验。请先核对安全码，再谈敏感内容。",
              "Avoid sensitive topics until everyone has compared security codes."),
        "verified" => T("所有成员都已互相核验当前设备，无需再次核验。", "Everyone has verified each other’s current devices. No further checks are needed."),
        _ when roomHistory.Changed => T("成员名单已变。确认核验结果前，请避免交流敏感内容。",
            "Room membership has changed. Avoid sensitive topics until verification is confirmed."),
        _ => T("正在等待核验结果。确认前请避免交流敏感内容。", "Waiting for verification results. Avoid sensitive topics for now.")
    };

    private string SecurityGlyph => securityView.Level switch
    {
        "unsafe" => "\uE783", "verified" => "\uEA18", "limited" => "\uE7BA",
        "solo" => "\uE77B", _ => roomHistory.Changed ? "\uE7BA" : "\uE823"
    };

    private static void Announce(TextBlock element, string message)
    {
        if (element.Text == message) return;
        element.Text = message;
        if (element.IsLoaded)
            FrameworkElementAutomationPeer.FromElement(element)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    // Keep the control and the live text in place as the verification result
    // changes. An already focused details button should never lose focus.
    private SecurityStrip BuildSecurityStrip(ContentControl shortcut)
    {
        var title = Identify(Heading("", 13), "RoomSecurity");
        AutomationProperties.SetLiveSetting(title, AutomationLiveSetting.Polite);
        var icon = Glyph("", 15);
        var arrow = Glyph("\uE76C", 11);
        arrow.Style = Design("ChirpQuietIcon");
        var line = Line(title, icon, arrow);
        // The English label is longer. Keep both the status and the adjacent
        // invitation legible without reducing either button's height.
        var gap = english ? 4 : 6;
        line.ColumnSpacing = gap;
        line.Padding = english ? new Thickness(7, 5, 6, 5) : new Thickness(11, 5, 10, 5);
        // Keep the full status text, live region and click target. The banner
        // already shows a warning symbol when the group needs attention.
        shortcut.RegisterPropertyChangedCallback(ContentControl.ContentProperty, (sender, _) =>
        {
            var showIcons = ((ContentControl)sender).Content == null;
            icon.Visibility = arrow.Visibility = Visible(showIcons);
            line.ColumnSpacing = showIcons ? gap : 0;
        });

        var action = T("查看安全状态", "View security status");
        var progress = Identify(new Button
        {
            Content = line, Style = Design("ChirpQuietButton"), CornerRadius = new CornerRadius(16),
            HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            Padding = new Thickness(0), MinHeight = 32, MinWidth = 0
        }, "VerificationProgress");
        Label(progress, action);
        progress.Click += async (_, _) => await Run(ShowSecurity);
        var bar = new Border
        {
            Child = progress,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(16), Padding = new Thickness(0)
        };
        return new(bar, icon, title);
    }

    private string StageSecurity => securityView.Level switch
    {
        "limited" or "verified" or "unsafe" or "solo" => SecurityTitle,
        _ => roomHistory.Changed ? T("名单已变", "Roster changed") : T("正在确认", "Checking")
    };

    private void UpdateStageAdvisory()
    {
        if (stageAdvisory == null) return;
        var risk = securityView.Level == "unsafe";
        var caution = securityView.Level switch
        {
            "unsafe" => T("无法确认房间安全。请停止交流，离开后检查设备。", "Stop sharing. Leave the room and check your devices."),
            "limited" => T("还有成员未互相核验。请先核对安全码，再谈敏感内容。", "Compare security codes before sharing anything sensitive."),
            "pending" when roomHistory.Changed => T("正在确认新成员，暂时不要分享敏感内容。", "Membership changed. Wait before sharing sensitive information."),
            _ => ""
        };
        stageAdvisory.Visibility = Visible(call.Bool("formal") && caution != "");
        if (caution == "" || Equals(stageAdvisory.Tag, caution)) return;
        stageAdvisory.Tag = caution;
        stageAdvisory.Style = Design(risk ? "ChirpRoseTile" : "ChirpAmberTile");
        var icon = Glyph(risk ? "\uE783" : "\uE7BA", 16);
        icon.Style = Design(risk ? "ChirpRoseIcon" : "ChirpAmberIcon");
        var label = Text(caution, 14, risk ? "ChirpDanger" : "ChirpAmberText");
        var details = QuietButton(T("查看核验详情", "Verification details"), ShowSecurity, "\uE76C");
        details.MinHeight = 32;
        details.Style = Design("ChirpSecurityAction");
        stageAdvisory.Child = Line(label, icon, details);
    }

    private JsonNode? displayedSecurity;
    private long nextEvidence;
    private void RefreshSecurity()
    {
        var view = displayedSecurity = CurrentCall;
        var now = AudioService.Now;
        securityView = RoomSecurity.Read(view, now);
        roomHistory.Observe(sessionNumber, view, securityView);
        nextEvidence = long.MaxValue;
        void Check(long until)
        {
            if (until > now) nextEvidence = Math.Min(nextEvidence, until);
        }
        Check(view.Num("deadline"));
        Check(view.Num("roundDeadline"));
        Check(view.Num("authorizationDeadline"));
        Check((view?["security"]).Num("deadline"));
        foreach (var p in view.Rows("peers"))
        {
            Check(p.Num("verificationDeadline"));
            Check(p.Num("audioDeadline"));
        }
        var limited = view.Bool("formal") && securityView.Level == "limited";
        // The return shortcut scopes the standard button palette to yellow.
        var style = Design(limited ? "DefaultButtonStyle" : "AccentButtonStyle");
        if (ReturnCall.Style != style) ReturnCall.Style = style;
        verificationProgressChanged?.Invoke();
    }

    private void RenderSecurity()
    {
        if (announcement is not { } ui) return;
        UpdateStageAdvisory();
        ui.Bar.Visibility = Visible(call.Bool("formal"));
        if (!call.Bool("formal")) return;
        StyleSecurity(ui);
        if (ui.Bar.IsLoaded && Dialogs.NoticeFor(XamlRoot) == null) Announce(ui.Title, StageSecurity);
        else ui.Title.Text = StageSecurity;
    }

    private void StyleSecurity(SecurityStrip ui)
    {
        var tone = securityView.Level switch
        {
            "limited" => "Amber", "unsafe" => "Rose", "verified" => "Mint",
            "pending" when roomHistory.Changed => "Amber", _ => ""
        };
        if (ui.Icon.Glyph == SecurityGlyph && ui.Title.Tag as string == tone) return;
        ui.Title.Tag = tone;
        ui.Bar.Style = Design(tone == "" ? "ChirpInset" : $"Chirp{tone}Tile");
        ui.Title.Style = Design(tone == "" ? "ChirpHeading" : $"Chirp{tone}Text");
        ui.Icon.Style = Design(tone == "" ? "ChirpQuietIcon" : $"Chirp{tone}Icon");
        ui.Icon.Glyph = SecurityGlyph;
    }

    private FrameworkElement VerificationRow(JsonNode peer, string name, PairStatus state, CheckAction kind, Func<Task> select)
    {
        var id = peer.Str("id");
        var status = kind switch
        {
            CheckAction.Accept => T("邀请你核对安全码", "Invited you to compare codes"),
            CheckAction.Resume => T("核验进行中", "Verification in progress"),
            _ when state == PairStatus.Pending => T("正在等双方的结果。若核验中断，可重新发起。", "Waiting for both results. Restart only if interrupted."),
            _ => PairText(state)
        };
        var detail = Identify(Secondary(status), "PairState_" + id);
        var platform = PlatformBadge(peer);
        platform.Padding = new Thickness(6, 2, 6, 2);
        var identity = Line(NameHeading(name, 15), trailing: platform);
        identity.HorizontalAlignment = HorizontalAlignment.Left;
        identity.ColumnSpacing = 8;
        var text = Stack(identity, detail);
        text.Spacing = 2;
        var profile = Line(text, Portrait(peer, 40));
        profile.ColumnSpacing = 10;
        var device = DeviceDescription(peer) + " · " + Short(peer.Str("fingerprint"));
        ToolTipService.SetToolTip(profile, device);
        var action = Identify(CheckButton(peer, kind, select), "ProgressCheck_" + id);
        action.Visibility = Visible(CanCheck(peer));
        action.MinWidth = 112;
        action.Padding = new Thickness(12, 6, 12, 6);
        AutomationProperties.SetHelpText(action, $"{status} · {device}");
        return WithActions(profile, action, english ? 320 : 265);
    }

    private static void AddVerificationRow(StackPanel list, FrameworkElement row)
    {
        if (list.Children.Count != 0) list.Children.Add(Rule());
        list.Children.Add(row);
    }

    private async Task ShowSecurity()
    {
        if (!call.Bool("formal") || roomDialog != null) return;
        var owner = sessionNumber;
        var entry = Entry;
        var title = Identify(Heading("", 17), "ProgressLevel");
        var count = Identify(Secondary(""), "VerificationCount");
        AutomationProperties.SetLiveSetting(title, AutomationLiveSetting.Polite);
        AutomationProperties.SetLiveSetting(count, AutomationLiveSetting.Polite);
        var icon = Glyph("", 18);
        var advice = Identify(Secondary(""), "VerificationAdvice");
        var summary = Stack(WithActions(Line(title, icon), count, english ? 300 : 240), advice);
        summary.Spacing = 6;
        var card = new Border
        {
            Child = summary, HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(12)
        };
        var overview = new SecurityStrip(card, icon, title);
        var mine = Identify(Stack(), "MyVerification");
        var verified = Stack();
        var verifiedTitle = Text("", 14, "ChirpHeading");
        var verifiedGroup = Identify(Disclosure(verifiedTitle, verified, ""), "VerifiedMembers");
        var others = Identify(Stack(), "OtherPairs");
        var othersTitle = Text("", 14, "ChirpHeading");
        var othersGroup = Identify(Disclosure(othersTitle, others, ""), "OtherPairsSummary");
        var panel = Stack(card, mine, verifiedGroup, othersGroup);
        var caption = T("房间安全状态", "Room security status");
        var box = Dialogs.Box(XamlRoot, caption, panel, T("关闭", "Close"),
            minWidth: 448, compactPadding: true);
        ShoreTitle(box, Line(Heading(caption, 20), Illustration(Gull.Privacy, 60)), caption, Coast.Beacon);
        if (securityView.Level == "pending" && exchange == null && IdentityDirectory.Invitations(call, lobby).Length == 0)
            box.FocusCloseOnOpen();
        roomDialog = box;
        Func<Task>? selected = null;
        Task Select(Func<Task> command)
        {
            selected = command;
            box.Hide();
            return Task.CompletedTask;
        }
        string stamp = "";
        var seenInvites = new HashSet<string>();
        bool ready = false;
        void Update()
        {
            if (Entry != entry || sessionNumber != owner || !call.Bool("formal"))
            {
                if (box.IsLoaded) box.Hide();
                return;
            }
            StyleSecurity(overview);
            count.Style = advice.Style = title.Style;
            advice.FontWeight = Microsoft.UI.Text.FontWeights.Normal;
            Announce(title, SecurityTitle);
            Announce(count, SecurityCount);
            count.Visibility = Visible(securityView.Total > 0);
            advice.Text = SecurityAdvice();
            var incoming = IdentityDirectory.Invitations(call, lobby);
            var view = securityView;
            var next = VerificationStamp(incoming);
            if (stamp == next) return;
            stamp = next;
            var focused = FocusedItem(panel);
            mine.Children.Clear();
            verified.Children.Clear();
            others.Children.Clear();
            if (!ready && view.Level == "verified") verifiedGroup.IsExpanded = othersGroup.IsExpanded = false;
            ready = view.Level == "verified";
            verifiedGroup.Visibility = Visibility.Collapsed;
            othersGroup.Visibility = Visible(view.Others.Length > 0);
            mine.Visibility = Visibility.Visible;
            if (view.Level == "unsafe")
            {
                box.CloseButtonText = T("仅关闭提示", "Dismiss alert");
                var leave = DestructiveButton(T("离开房间", "Leave room"), () => Select(Leave), "\uE778");
                mine.Children.Add(Secondary(T("离开后，这个房间的聊天记录将清空。", "Leaving clears your chat history for this room.")));
                mine.Children.Add(Identify(WideAccessButton(leave), "SecurityLeave"));
                return;
            }

            box.CloseButtonText = T("关闭", "Close");
            // Distinguish duplicate display names without putting device IDs on every row.
            var duplicates = call.Rows("peers").GroupBy(MemberName).Where(g => g.Count() > 1)
                .Select(g => g.Key).ToHashSet();
            string Person(JsonNode p) => duplicates.Contains(MemberName(p))
                ? MemberName(p) + " · " + Short(p.Str("fingerprint"), 8) : MemberName(p);

            var tasks = Stack();
            tasks.Spacing = 10;
            int completed = 0;
            var members = view.Mine.Select(pair => pair.Second);
            // A valid invitation can precede the first set of pair reports.
            if (view.Mine.Length == 0)
                members = IdentityDirectory.RoomTargets(call).Where(p =>
                    Resumable(p) || IdentityDirectory.InvitationFor(incoming, p) != null);
            var rows = members.Select(peer =>
            {
                var invite = IdentityDirectory.InvitationFor(incoming, peer);
                return (peer, invite, kind: CheckActionFor(peer, invite));
            });
            foreach (var (peer, invite, kind) in rows.OrderBy(row => row.kind))
            {
                // Invitations and resumable checks must never disappear inside a closed group.
                var status = view.With(peer.Str("id"))?.Status ?? PairStatus.Pending;
                bool fold = status == PairStatus.Complete && kind == CheckAction.Repeat;
                if (fold) completed++;
                var row = VerificationRow(peer, Person(peer), status, kind, () => Select(() => CheckMember(peer, invite)));
                if (kind == CheckAction.Accept && seenInvites.Add(invite.Str("id")))
                    row.Loaded += (_, _) => row.StartBringIntoView();
                AddVerificationRow(fold ? verified : tasks, row);
            }
            if (tasks.Children.Count > 0) mine.Children.Add(tasks);
            else if (view.AllMine && !ready)
                mine.Children.Add(Identify(Text(T("你已与所有成员完成核验", "You’ve verified with everyone.")), "MyVerificationComplete"));
            else mine.Visibility = Visibility.Collapsed;
            verifiedTitle.Text = T($"与你互相核验的成员（{completed}）", $"Verified with you ({completed})");
            AutomationProperties.SetName(verifiedGroup, verifiedTitle.Text);
            verifiedGroup.Visibility = Visible(completed > 0);
            if (focused.Length > 0) RestoreItem(panel, focused);
            if (view.Others.Length == 0) return;
            var incomplete = view.Others.Count(p => p.Status == PairStatus.Incomplete);
            var pending = view.Others.Count(p => p.Status == PairStatus.Pending);
            var heading = T("其他成员之间", "Other members");
            if (incomplete > 0) heading += T($" · {incomplete} 对未完成", $" · {incomplete} incomplete");
            if (pending > 0) heading += T($" · {pending} 对待确认", $" · {pending} pending");
            if (incomplete + pending == 0) heading += T(" · 已全部核验", " · All verified");
            othersTitle.Text = heading;
            AutomationProperties.SetName(othersGroup, heading);
            foreach (var pair in view.Others.OrderBy(p => p.Status == PairStatus.Complete))
                AddVerificationRow(others, WithActions(Text($"{Person(pair.First)}  /  {Person(pair.Second)}"),
                    Secondary(PairText(pair.Status)), 260));
        }
        try
        {
            Update();
            verificationProgressChanged = Update;
            await Dialogs.Show(box);
            RequireEntry(entry, owner);
        }
        finally { verificationProgressChanged = null; if (roomDialog == box) roomDialog = null; }
        if (selected != null) await selected();
    }
}
