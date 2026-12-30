using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Chirp;

public sealed partial class MainPage
{
    private sealed class Exchange(int owner)
    {
        internal int Owner { get; } = owner;
        internal string Id = "";
        internal long Until;
        internal JsonNode? Early, Final;
        internal ActionDialog? Dialog;
        internal StackPanel? Body;
        internal TaskCompletionSource<bool>? Resume;
        internal bool Comparing, Confirming, Received;
        internal TextBlock? RoomStep;
        internal string RoomToken = "";
        internal JsonNode? Binding;
        internal TextBlock? Security;
        internal bool Invalid;
    }
    private Exchange? exchange;
    private ContentControl? verificationShortcut;
    private TextBlock? shortcutCaption;
    private JsonNode? shownInvitation;

    private readonly InvitationAlerts invitationAlerts = new();
    private Action? refreshReview;

    private void UpdateInvitations()
    {
        var inRoom = Online && section == "stage";
        var list = inRoom ? IdentityDirectory.Invitations(call, lobby) : [];
        if (playingCues && playingInvitation != "" && !list.Any(i => i.Str("id") == playingInvitation))
        {
            StopCurrentCue();
            if (cues.Count != 0) _ = PlayCues(cueGeneration);
        }
        refreshReview?.Invoke();
        verificationProgressChanged?.Invoke();
        if (verificationShortcut == null) return;
        if (inRoom && exchange is { Resume: not null } flow)
        {
            if (verificationShortcut.Content == null || shownInvitation != null)
            {
                shownInvitation = null;
                ShowShortcut(ResumeButton(flow), "\uE823");
                UpdateResumeShortcut(flow);
            }
            return;
        }
        if (exchange != null || list.Length == 0)
        {
            ClearVerificationShortcut();
            return;
        }

        // A pending invitation remains reachable after Later or a trip to another page.
        // Only a new invitation should pulse and sound, even across snapshot gaps.
        var fresh = list.FirstOrDefault(invitationAlerts.First);
        if (fresh == null && shownInvitation != null && list.Any(i => IdentityDirectory.SameBinding(i, shownInvitation))) return;
        var row = shownInvitation = fresh ?? list[0];
        var name = MemberName(row);
        var shortName = System.Globalization.StringInfo.ParseCombiningCharacters(name);
        var limit = english ? 8 : 3;
        var who = shortName.Length > limit ? name[..shortName[limit]] + "…" : name;
        var button = Identify(InvitationButton(T($"查看核验邀请 · {who}", $"View invite · {who}"), () => ReviewInvitation(row)), "ReviewInvitation");
        var description = T($"查看核验邀请 · {name} 邀请你核验", $"View invite · {name} invited you to verify");
        Label(button, description);
        AutomationProperties.SetLiveSetting(button, AutomationLiveSetting.Assertive);
        if (fresh != null) button.Loaded += InviteArrived;
        ShowShortcut(button, "\uE715");
        if (fresh != null) InvitationSound(row);
    }

    private static void InviteArrived(object sender, RoutedEventArgs args)
    {
        var button = (Button)sender;
        button.Loaded -= InviteArrived;
        FrameworkElementAutomationPeer.CreatePeerForElement(button)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        if (!systemUI.AnimationsEnabled || new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast) return;
        var pulse = CompositionTarget.GetCompositorForCurrentThread().CreateScalarKeyFrameAnimation();
        pulse.Target = nameof(UIElement.Opacity);
        pulse.Duration = TimeSpan.FromMilliseconds(1500);
        pulse.IterationCount = 3;
        pulse.InsertKeyFrame(0, 1);
        pulse.InsertKeyFrame(.5f, .72f);
        pulse.InsertKeyFrame(1, 1);
        button.StartAnimation(pulse);
    }

    private void ShowShortcut(Button button, string glyph)
    {
        shortcutCaption = (TextBlock)button.Content;
        shortcutCaption.TextWrapping = TextWrapping.NoWrap;
        shortcutCaption.TextTrimming = TextTrimming.CharacterEllipsis;
        button.Content = null;
        var face = Line(shortcutCaption, Glyph(glyph, 16));
        face.ColumnSpacing = english ? 5 : 7;
        button.Content = face;
        button.Margin = new Thickness(0, 0, 6, 0);
        button.MinHeight = 34;
        shortcutCaption.FontSize = 13;
        button.Padding = english ? new Thickness(6, 4, 6, 4) : new Thickness(8, 4, 8, 4);
        button.MaxWidth = english ? 180 : 168;
        verificationShortcut!.Content = button;
    }

    private void UpdateResumeShortcut(Exchange flow)
    {
        if (verificationShortcut?.Content is not Button button || shortcutCaption == null || shownInvitation != null) return;
        var left = PanelTime(flow.Until - AudioService.Now);
        var caption = T($"继续核验  剩余 {left}", $"Resume check {left} left");
        var peer = MemberName(flow.Binding);
        if (shortcutCaption.Text == caption) return;
        shortcutCaption.Text = caption;
        Label(button, T($"继续与{peer}核验 · {VerificationStep(flow)} · 剩余 {left}", $"Resume verification with {peer} · {VerificationStep(flow)} · {left} left"));
    }

    private string VerificationStamp(JsonNode[] incoming) =>
        $"{Entry}|{RoomSecurity.Active(call)}|{securityView.Level}|{securityView.Total}|{exchange != null}|{exchange?.Resume != null}|" +
        string.Join('|', incoming.Select(i => i.Str("id"))) + "|" +
        string.Join('|', call.Rows("peers").Select(p => $"{p.Str("id")}:{p.Str("verification")}:{p.Str("trust")}:{p.Str("name")}:{IdentityDirectory.PrivateLabel(p)}")) +
        "|" + string.Join('|', securityView.Mine.Concat(securityView.Others).Select(p =>
            $"{p.First.Str("id")}/{p.Second.Str("id")}/{p.Status}"));

    private bool Resumable(JsonNode peer) => exchange is { Resume: not null, Binding: { } row } flow &&
        !flow.Invalid && flow.Until > AudioService.Now && row.Str("peerEntry") == peer.Str("id") &&
        row.Str("verification") == peer.Str("verification") && IdentityDirectory.SameDevice(row, peer);
    private bool CanCheck(JsonNode peer) => (exchange == null || Resumable(peer)) && IdentityDirectory.Target(call, peer) != null;

    private enum CheckAction { Accept, Resume, Start, Repeat }

    private CheckAction CheckActionFor(JsonNode peer, JsonNode? invite)
    {
        if (Resumable(peer)) return CheckAction.Resume;
        if (invite != null) return CheckAction.Accept;
        return securityView.With(peer.Str("id"))?.Status switch
        {
            PairStatus.CheckDevice => CheckAction.Start,
            PairStatus.WaitingForPeer or PairStatus.Complete or PairStatus.Pending => CheckAction.Repeat,
            _ => peer.Str("trust") == "verified" ? CheckAction.Repeat : CheckAction.Start
        };
    }

    private Button InvitationButton(string caption, Func<Task> action)
    {
        var button = ActionButton(caption, action);
        button.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("ms-appx:///AttentionButton.xaml") });
        button.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        return button;
    }

    private Button CheckButton(JsonNode peer, CheckAction kind, Func<Task> action)
    {
        var caption = kind switch
        {
            CheckAction.Accept => T("查看邀请", "View invite"),
            CheckAction.Resume => T("继续核验", "Resume"),
            CheckAction.Repeat => T("重新发起核验", "Verify again"),
            _ => T("发起核验", "Verify")
        };
        var button = kind switch
        {
            CheckAction.Accept => InvitationButton(caption, action),
            CheckAction.Repeat => ActionButton(caption, action),
            _ => ConfirmButton(caption, action, kind == CheckAction.Resume ? "\uE823" : "\uE8D7")
        };
        if (kind == CheckAction.Repeat) button.Style = Design("ChirpRecheckButton");
        AutomationProperties.SetName(button, $"{MemberName(peer)} · {caption}");
        return button;
    }

    private async Task CheckMember(JsonNode peer, JsonNode? invitation)
    {
        if (section != "stage" || !CanCheck(peer)) throw new IOException("VERIFICATION_ENDED");
        if (Resumable(peer)) { exchange!.Resume!.TrySetResult(true); return; }
        if (invitation != null)
        {
            await ReviewInvitation(invitation);
            return;
        }
        var token = peer.Str("verification");
        if (IdentityDirectory.Invitations(call, lobby).Any(i => i.Str("verification") == token))
            throw new IOException("BUSY");
        await StartVerification(new { action = "friend", account = peer.Str("account"), device = peer.Str("device"),
            fingerprint = peer.Str("fingerprint"), verification = token }, peer);
    }

    private static object InviteAction(JsonNode row, string action) => new
    {
        action, id = row.Str("id"), account = row.Str("account"), device = row.Str("device"), fingerprint = row.Str("fingerprint"),
        verification = row.Str("verification")
    };
    private async Task ReviewInvitation(JsonNode row, bool crossed = false)
    {
        if (exchange != null) throw new IOException("BUSY");
        bool Current() => section == "stage" && IdentityDirectory.ValidInvitation(call, row) &&
            (crossed || IdentityDirectory.Invitations(call, lobby).Any(i => IdentityDirectory.SameBinding(i, row)));
        if (!Current()) throw new IOException("VERIFICATION_ENDED");
        invitationAlerts.First(row);
        var details = DeviceFields(row);
        details.Children.Add(CodeField(T("邀请编号", "Invitation ID"), row.Str("id")));
        var panel = Stack(MemberHeading(row, Secondary(T("邀请你核对设备", "Wants to verify a device")), verification: true),
            Text(T("只接受你认识的人的邀请。接受后，请和对方核对三组数字。",
                "Only accept if you know this person. You’ll compare three groups of numbers.")),
            VerificationDetails(details));
        var title = T("接受核验邀请？", "Accept invitation?");
        var box = Dialogs.Box(XamlRoot, title, panel, T("稍后", "Later"), T("接受邀请", "Accept"), false,
            minWidth: 448, compactPadding: true);
        ShoreTitle(box, Line(Heading(title, 20), Illustration(Gull.Mail, 64)), title);
        box.SecondaryButtonText = T("拒绝", "Decline");
        box.SecondaryButtonStyle = Design("ChirpDialogDestructive");
        Identify(box, "InvitationReview");
        void Recheck()
        {
            if (box.IsLoaded && !Current()) box.Hide();
        }
        box.Opened += (_, _) => Recheck();
        ContentDialogResult choice;
        refreshReview = Recheck;
        try { choice = await Dialogs.Show(box); }
        finally { refreshReview = null; }
        if (choice != ContentDialogResult.None && !Current()) throw new IOException("VERIFICATION_ENDED");
        switch (choice)
        {
            case ContentDialogResult.Primary:
                await StartVerification(InviteAction(row, "accept"), row);
                break;
            case ContentDialogResult.Secondary:
                await Rpc("startSAS", InviteAction(row, "decline"));
                break;
        }
    }
    private async Task ReceivePairingCode()
    {
        var input = new TextBox
        {
            Header = T("粘贴配对链接", "Paste the pairing link"), MaxLength = 4096, IsSpellCheckEnabled = false, IsTextPredictionEnabled = false,
            PlaceholderText = "chirp://pair?…"
        };
        Identify(input, "PairCode");
        var scan = false;
        var import = false;
        var instruction = Caption(T("在新设备的登录页选择「配对」", "Choose pairing on your new device"),
            T("只使用自己设备上的配对码。授权后，新设备可以登录你的账号。",
                "Only use a code from your own device. Once authorized, it can sign in to your account."), 16);
        var panel = Stack(Line(instruction, Illustration(Gull.Laptop, 68)), input);
        var box = Dialogs.Box(XamlRoot, T("授权新设备", "Authorize new device"),
            panel, T("取消", "Cancel"), T("查看设备信息", "Review device"));
        input.TextChanged += (_, _) => box.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(input.Text);
        box.IsPrimaryButtonEnabled = false;
        panel.Children.Add(Divider(T("或使用二维码", "Or use a QR code")));
        panel.Children.Add(AccessPair(
            Identify(ActionButton(T("用摄像头扫描", "Scan with camera"), () =>
            {
                scan = true;
                box.Hide();
                return Task.CompletedTask;
            }, glyph: "\uE722"), "ScanPeerCode"),
            Identify(ActionButton(T("导入图片", "Open image"), () =>
            {
                import = true;
                box.Hide();
                return Task.CompletedTask;
            }, glyph: "\uEB9F"), "OpenPeerImage")));
        var choice = await Dialogs.Show(box);
        var value = scan ? await CameraCode() : import ? await ImageCode() :
            choice == ContentDialogResult.Primary ? input.Text.Trim() : null;
        if (value != null) await InspectPairingCode(value);
    }
    private async Task InspectPairingCode(string link)
    {
        if (!link.StartsWith("chirp://pair?", StringComparison.Ordinal)) throw new IOException("WRONG_CODE_KIND");
        var peer = await Rpc("inspectPeer", new { link }) ?? throw new IOException("WRONG_CODE_KIND");
        if (peer.Str("purpose") != "issuer") throw new IOException("WRONG_CODE_KIND");
        var person = lobby?["profile"] ?? me;
        var details = Stack(CodeField(T("本人的账号", "Your account"), CurrentUser),
            CodeField(T("新设备候选摘要", "New device candidate digest"), peer.Str("fingerprint")),
            Secondary(T("可在新电脑的配对码下方展开「与原设备核对摘要」进行比对。", "On a new PC, choose Compare with original device below the pairing code to check the digest.")));
        var panel = Stack(Line(Caption(MemberName(person), (state?["site"]).Str("origin"), 18), Portrait(person, 50)),
            Inset(Line(Caption(T("确认新设备在你手边", "Have the new device ready"),
                T("下一步请亲自核对两台设备上的三组数字，全部一致再授权。",
                    "Compare the three groups of digits on both devices yourself. Only allow sign-in if they all match.")), Illustration(Gull.Laptop, 60))),
            DetailSection(T("账号与新设备信息", "Account and new device"), "\uE946", details, "VerificationDetails"));
        if (await Ask(T("核对新设备", "Check new device"), panel, T("开始核验", "Verify"), true))
            await StartVerification(new { action = "issuer", link });
    }
    private async Task SavePairingCode(string code, Exchange source)
    {
        var owner = sessionNumber;
        var path = await Dialogs.Save(Owner, "Chirp-pair.png", ".png");
        RequireSession(owner);
        if (source != exchange || source.Comparing || source.Final != null || source.Until <= AudioService.Now) return;
        if (path == null) return;
        if (!Path.GetExtension(path).Equals(".png", StringComparison.OrdinalIgnoreCase)) throw new IOException("FILE_WRITE_FAILED");
        await SaveNew(path, Dialogs.QrBytes(code));
        Notice(T("二维码已保存", "QR code saved"), InfoBarSeverity.Success);
    }

    private Expander VerificationDetails(FrameworkElement details) =>
        DetailSection(T("设备信息与指纹", "Device and fingerprint"), "\uE946", details, "VerificationDetails");
    private string VerificationStep(Exchange flow) => flow.Confirming ? T("已确认，等待对方", "Waiting for them to confirm") :
        flow.Comparing ? T("请核对三组数字", "Compare all three groups") :
        flow.Received ? T("正在准备数字…", "Getting numbers ready…") : T("等待对方接受邀请", "Waiting for them to accept");

    private void UpdateRoomStep(Exchange flow)
    {
        if (flow.RoomStep == null || flow.Dialog == null) return;
        Announce(flow.RoomStep, VerificationStep(flow));
        AutomationProperties.SetName(flow.Dialog, flow.RoomStep.Text);
    }

    private void RoomVerificationHeader(Exchange flow, TextBlock time, Action<bool> dismiss)
    {
        var dialog = flow.Dialog!;
        var heading = flow.RoomStep = Identify(Heading(VerificationStep(flow), 20), "VerificationStep");
        var security = flow.Security = Identify(Secondary(""), "VerificationSecurity");
        AutomationProperties.SetLiveSetting(heading, AutomationLiveSetting.Polite);
        AutomationProperties.SetLiveSetting(security, AutomationLiveSetting.Polite);
        var minimize = Identify(QuietButton(T("收起", "Hide"), () =>
        {
            dismiss(true);
            return Task.CompletedTask;
        }, "\uE921"), "MinimizeVerification");
        Label(minimize, T("收起核验，稍后继续", "Hide and resume later"));
        var cancel = Identify(QuietButton(T("取消核验", "Cancel check"), () =>
        {
            dismiss(false);
            return Task.CompletedTask;
        }), "CancelVerification");
        cancel.Style = Design("ChirpDestructiveButton");
        cancel.MinHeight = minimize.MinHeight = 36;
        cancel.Padding = new Thickness(10, 6, 10, 6);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { minimize, cancel } };
        var person = MemberHeading(flow.Binding!, security, actions, verification: true);
        var clock = Line(time, Glyph("\uE823", 14));
        clock.ColumnSpacing = 6;
        clock.VerticalAlignment = VerticalAlignment.Center;
        var caption = Stack(heading, clock);
        caption.Spacing = 4;
        var step = ShoreHeading(caption, Coast.Sail);
        var header = Stack(step, person);
        header.Margin = new Thickness(3, 0, 5, 0);
        header.Spacing = 12;
        step.MinHeight = 80;
        dialog.Title = header;
        AutomationProperties.SetName(dialog, heading.Text);
        RefreshVerificationControls();
    }

    // Keep the full outline visible even at the shortest part of the animation.
    private static Grid VerificationWait() => new()
    {
        Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false,
        Children =
        {
            new Border { Style = Design("ChirpWaitTrack") },
            new ProgressRing { Width = 18, Height = 18, IsActive = true }
        }
    };

    private Button ResumeButton(Exchange flow) =>
        Identify(ActionButton(T("继续核验", "Resume verification"), () =>
        {
            if (flow == exchange && !flow.Invalid && flow.Until > AudioService.Now && flow.Final == null && CanShowDialog && Dialogs.NoticeFor(XamlRoot) == null)
                flow.Resume?.TrySetResult(true);
            return Task.CompletedTask;
        }), "ResumeVerification");

    private async Task StartVerification(object args, JsonNode? roomTarget = null)
    {
        if (exchange != null) throw new IOException("BUSY");
        var flow = exchange = new Exchange(sessionNumber);
        UpdateInvitations();
        RefreshLobby(true);
        RefreshStage();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        try
        {
            var started = await Rpc("startSAS", args) ?? throw new IOException("VERIFICATION_ENDED");
            while (started.Bool("busy"))
            {
                var busy = Dialogs.Box(XamlRoot, T("核验邀请", "Verification invitation"),
                    roomTarget == null ? Text(T("对方正忙，请稍后再邀请。", "They’re busy. Try again later.")) :
                        Line(Caption(MemberName(roomTarget), T("对方正忙，请稍后再邀请。", "They’re busy. Try again later.")), Portrait(roomTarget, 48)),
                    T("稍后再说", "Later"), T("重新邀请", "Invite again"), false);
                if (await Dialogs.Show(busy) != ContentDialogResult.Primary) return;
                RequireSession(flow.Owner);
                if (flow != exchange) return;
                if (roomTarget != null && IdentityDirectory.Target(call, roomTarget) == null)
                    throw new IOException("VERIFICATION_ENDED");
                started = await Rpc("startSAS", args) ?? throw new IOException("VERIFICATION_ENDED");
            }
            if (started["incoming"] is { } invitation)
            {
                if (roomTarget == null || invitation.Str("source") != "room" ||
                    invitation.Str("verification") != roomTarget.Str("verification") || !IdentityDirectory.SameDevice(roomTarget, invitation))
                    throw new IOException("VERIFICATION_ENDED");
                exchange = null;
                RefreshLobby(true);
                RefreshStage();
                try { await ReviewInvitation(invitation, crossed: true); }
                finally { UpdateInvitations(); }
                return;
            }
            flow.Id = started.Str("id");
            flow.Until = started.Num("deadline");
            var purpose = started.Str("purpose");
            flow.RoomToken = started.Str("verification");
            if (roomTarget != null)
            {
                if (purpose != "friend" || started.Str("source") != "room" || started.Str("verification") != roomTarget.Str("verification") ||
                    !IdentityDirectory.SameDevice(roomTarget, started) || !IdentityDirectory.ValidInvitation(call, started) ||
                    roomTarget.Str("source") == "room" && !IdentityDirectory.SameBinding(roomTarget, started))
                    throw new IOException("VERIFICATION_ENDED");
                flow.Binding = started;
            }
            else if (purpose is not ("candidate" or "issuer") || started.Str("source") != purpose ||
                started.Str("entry") != "" || started.Str("verification") != "")
                throw new IOException("VERIFICATION_ENDED");
            var boundEntry = started.Str("entry");
            flow.Received = started.Bool("accepted");
            var title = boundEntry != "" ? VerificationStep(flow) : purpose == "candidate" ?
                T("配对这台电脑", "Pair this PC") : T("授权新设备", "Authorize new device");
            var ttl = Secondary("");
            var body = flow.Body = Stack();
            var pairingThisPC = purpose == "candidate";
            if (pairingThisPC)
            {
                var code = started.Str("qr");
                var image = await Dialogs.Qr(code);
                RequireSession(flow.Owner);
                Label(image, T("本机配对码", "Pairing code for this device"));
                var instructions = Text(T("在已登录的设备上打开「授权新设备」，扫描下方二维码。", "Open Authorize new device on your signed-in device and scan this code."));
                instructions.TextAlignment = TextAlignment.Center;
                body.Children.Add(QrSurface(image, instructions));
                var waiting = Line(Heading(T("等待扫码", "Waiting for scan"), 15), VerificationWait());
                waiting.HorizontalAlignment = HorizontalAlignment.Center;
                body.Children.Add(waiting);
                var saveButton = ActionButton(T("保存配对码", "Save code"), () => SavePairingCode(code, flow), glyph: "\uE74E");
                body.Children.Add(Line(Secondary(T("仅供本人配对，请勿转发图片。", "For your devices only. Never share this image.")), trailing: saveButton));
                body.Children.Add(DetailSection(T("与原设备核对摘要", "Compare with original device"), "\uE946",
                    CodeField(T("本机配对摘要", "Pairing digest for this PC"), started.Str("fingerprint")), "PairingDigest"));
            }
            else if (boundEntry != "")
            {
                var details = DeviceFields(started);
                details.Children.Add(CodeField(T("邀请编号", "Invitation ID"), flow.Id));
                var guide = Secondary(flow.Received ?
                    T("已接受邀请，三组数字准备好后会自动显示。", "Invite accepted. Three groups of digits will appear when ready.") :
                    T("对方接受邀请后，这里会显示三组数字。", "Three groups of digits will appear when they accept."));
                body.Children.Add(Line(guide, VerificationWait(), Illustration(flow.Received ? Gull.Friends : Gull.Mail, 60)));
                body.Children.Add(VerificationDetails(details));
            }
            else
            {
                var titleLine = Line(Heading(T("正在等待新设备连接", "Waiting for your new device"), 17), VerificationWait());
                body.Children.Add(Line(Stack(titleLine, Secondary(
                    T("请保持两台设备在线。连接后，两边都会显示三组数字。", "Keep both devices online. Both screens will show three groups of digits once connected."))),
                    Illustration(Gull.Mail, 68)));
            }
            var minimizeRequested = false;
            var dialog = flow.Dialog = Dialogs.Box(XamlRoot, title, body, boundEntry == "" ? T("取消核验", "Cancel verification") : "",
                minWidth: 448, compactPadding: true);
            dialog.Resources["ContentDialogMaxWidth"] = ComparisonMaxWidth;
            body.MaxWidth = FormWidth;
            if (boundEntry != "")
            {
                Identify(dialog, "RoomVerification");
                RoomVerificationHeader(flow, ttl, minimize =>
                {
                    if (exchange != flow || !dialog.IsLoaded || flow.Invalid || flow.Final != null) return;
                    minimizeRequested = minimize;
                    dialog.Hide();
                });
            }
            else TimedTitle(dialog, title, ttl, Coast.Sail);
            dialog.Opened += (_, _) =>
            {
                if (exchange != flow || flow.Final != null || AudioService.Now >= flow.Until) dialog.Hide();
            };
            void Countdown()
            {
                var now = AudioService.Now;
                var left = Math.Max(0, flow.Until - now);
                var clock = PanelTime(left);
                ttl.Style = Design(left <= 30000 ? "ChirpDanger" : "ChirpSecondary");
                ttl.Text = boundEntry != "" ? T($"剩余 {clock}", $"{clock} left") :
                    T($"核验剩余 {clock}", $"Verification · {clock} left");
                if (flow.Resume != null) UpdateResumeShortcut(flow);
                if (left == 0 || !flow.Confirming && (flow.Invalid || boundEntry != "" && boundEntry != Entry))
                {
                    flow.Resume?.TrySetResult(false);
                    if (dialog.IsLoaded) dialog.Hide();
                }
            }
            timer.Tick += (_, _) => Countdown();
            timer.Start();
            if (flow.Early != null) VerificationEvent(flow.Early);
            while (flow.Final == null && flow == exchange && !flow.Invalid && AudioService.Now < flow.Until)
            {
                if (boundEntry != "") RequireEntry(boundEntry, flow.Owner);
                Countdown();
                minimizeRequested = false;
                await Dialogs.Show(dialog, reusable: boundEntry != "");
                if (flow.Final != null || !minimizeRequested || boundEntry == "") break;
                RequireEntry(boundEntry, flow.Owner);
                var resume = flow.Resume = new(TaskCreationOptions.RunContinuationsAsynchronously);
                UpdateProgress();
                Countdown();
                UpdateInvitations();
                RefreshStage();
                var reopen = await resume.Task;
                if (exchange != flow) return;
                ClearVerificationShortcut();
                flow.Resume = null;
                RefreshStage();
                UpdateProgress();
                if (!reopen) break;
            }
            timer.Stop();
            RequireSession(flow.Owner);
            var last = flow.Final;
            if (last == null && AudioService.Now >= flow.Until) throw new IOException("VERIFICATION_EXPIRED");
            if (last == null && flow.Invalid) throw new IOException("VERIFICATION_ENDED");
            if (last?.Bool("saved") == true && last.Str("stage") != "complete")
            {
                Notice(T("本机已保存核验结果。", "Verification saved on this PC.") + " " + Error(last.Str("error")), InfoBarSeverity.Warning);
                return;
            }
            if (last is null) return;
            if (last.Str("stage") == "failed" && last.Str("error") == "SAS_MISMATCH" && flow.Binding is { } other &&
                Entry == other.Str("entry") && call.Bool("formal"))
            {
                var name = MemberName(other);
                Notice(T($"与「{name}」核对的数字不一致，通话仍在继续。请先检查设备安全，通过其他可信渠道确认对方身份后再试。",
                    $"The numbers didn’t match with {name}. The call continues. Check device security and verify their identity through another trusted channel before retrying."), InfoBarSeverity.Error);
                return;
            }
            if (last.Str("stage") == "failed") throw new IOException(last.Str("error"));
            if (last.Str("stage") != "complete") return;
            if (purpose == "issuer")
            {
                var note = Caption(T("请在新设备上确认已保存授权", "Confirm the new device saved the pairing"),
                    T("收到授权后，请在新设备上尝试登录，并与这里的设备指纹核对。", "Try signing in on the new device and compare its fingerprint with the one below."), 17);
                var receipt = Dialogs.Box(XamlRoot, T("已授权新设备登录", "New device authorized"),
                    Stack(Line(note, Illustration(Gull.Laptop, 64)),
                        CodeField(T("新设备编号", "New device ID"), (last["result"]).Str("id")),
                        CodeField(T("设备指纹", "Device fingerprint"), (last["result"]).Str("fingerprint"))),
                    T("关闭", "Close"), T("查看个人设备", "View my devices"));
                if (await Dialogs.Show(receipt) == ContentDialogResult.Primary)
                {
                    RequireSession(flow.Owner);
                    ShowPersonalDevices();
                }
            }
            else if (boundEntry != "" && last.Bool("saved"))
                Notice(T("本机已保存核验结果。双方的结果都送达后，房间进度会更新。", "Saved on this PC. Room progress updates when both results arrive."), InfoBarSeverity.Informational);
            else if (boundEntry == "")
                Notice(T("配对完成，请在本机登录。", "Paired. Sign in on this PC."), InfoBarSeverity.Success);
        }
        finally
        {
            timer.Stop();
            if (exchange == flow)
            {
                exchange = null;
                ClearVerificationShortcut();
                UpdateInvitations();
                RefreshLobby(true);
                RefreshStage();
                UpdateProgress();
                if (flow.Id != "" && flow.Final is null && flow.Owner == sessionNumber)
                {
                    try { await Rpc("cancelSAS", new { id = flow.Id, verification = flow.RoomToken }); }
                    catch (ProtocolException e) when (e.Message == "VERIFICATION_ENDED") { }
                    // Confirmation might already have released the issuer to sign.
                    if (!Online) await ReloadAccess();
                    else if (flow.Confirming) await Refresh();
                }
                if (flow.Confirming && flow.Owner == sessionNumber && Online && section == "profile")
                    _ = Run(LoadDevices, false);
            }
        }
    }
    private void RefreshVerificationControls()
    {
        if (exchange is not { Binding: { } row, Security: { } text } flow) return;
        var valid = IdentityDirectory.ValidInvitation(call, row);
        // A rebuild can briefly have no active group. The engine will
        // recheck both positions before confirming or saving.
        var ended = Entry != row.Str("entry") || call.Str("room") != row.Str("room") ||
            (call?["security"]).Str("session") != row.Str("session") || !valid && RoomSecurity.Active(call);
        if (ended && !flow.Confirming)
        {
            flow.Invalid = true;
            flow.Resume?.TrySetResult(false);
            if (flow.Dialog?.IsLoaded == true) flow.Dialog.Hide();
            return;
        }
        if (ended)
        {
            // Hide the digits while waiting for the submitted save's final result.
            flow.Invalid = true;
            flow.Body?.Children.Clear();
            Announce(text, T("核验对象已离开，正在确认本机结果。", "The original check ended. Checking the local result."));
            return;
        }
        var warning = MicLive && !audio.Listen ? T(" · 开麦未收听", " · Mic on, not listening") :
            CanMute && !MicLive ? MicPendingText : "";
        text.Style = Design(securityView.Level switch
        {
            "unsafe" => "ChirpDanger", "limited" => "ChirpAmberText", "verified" => "ChirpMintText",
            "pending" when roomHistory.Changed => "ChirpAmberText", _ => "ChirpSecondary"
        });
        var roomStatus = securityView.Level == "limited" ? T("房间尚未全员核验", "Room not fully verified") : SecurityTitle;
        Announce(text, roomStatus + warning);
    }

    private void ClearVerificationShortcut()
    {
        if (verificationShortcut?.Content != null) verificationShortcut.Content = null;
        shortcutCaption = null;
        shownInvitation = null;
    }
    private void CancelVerificationUI()
    {
        var flow = exchange;
        exchange = null;
        flow?.Resume?.TrySetResult(false);
        if (flow?.Dialog is { IsLoaded: true } box) box.Hide();
        ClearVerificationShortcut();
    }

    private FrameworkElement VerificationDigits(string code)
    {
        var groups = code.Split('-');
        if (groups.Length != 3 || groups.Any(g => g.Length != 4 || !g.All(char.IsAsciiDigit))) return Mono(code);
        var panel = Identify(new Grid { ColumnSpacing = 10 }, "VerificationDigits");
        for (int i = 0; i < groups.Length; i++)
        {
            panel.ColumnDefinitions.Add(new ColumnDefinition());
            var text = Identify(Mono(groups[i]), $"VerificationGroup_{i + 1}");
            text.FontSize = 28;
            text.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
            text.CharacterSpacing = 65;
            text.TextWrapping = TextWrapping.NoWrap;
            text.HorizontalAlignment = HorizontalAlignment.Center;
            var spoken = string.Join(" ", groups[i].ToCharArray());
            AutomationProperties.SetName(text, T($"第 {i + 1} 组，{spoken}", $"Group {i + 1}, {spoken}"));
            var caption = Secondary(T($"第 {i + 1} 组", $"Group {i + 1}"));
            caption.TextAlignment = TextAlignment.Center;
            // The accessible value already includes the group number and each digit.
            AutomationProperties.SetAccessibilityView(caption, AccessibilityView.Raw);
            var tile = Inset(caption, text);
            tile.Padding = new Thickness(8, 8, 8, 10);
            ((StackPanel)tile.Child).Spacing = 2;
            Grid.SetColumn(tile, i);
            panel.Children.Add(tile);
        }
        return panel;
    }

    private void VerificationEvent(JsonNode? update)
    {
        if (update is null || exchange is not { } flow || flow.Owner != sessionNumber) return;
        if (flow.Id != "" && update.Str("id") != flow.Id) return;
        if (flow.Dialog == null || flow.Body == null) { flow.Early = update; return; }
        if (flow.Binding != null && !IdentityDirectory.SameBinding(flow.Binding, update)) return;
        if (flow.Binding == null && update.Str("source") is not ("candidate" or "issuer")) return;
        if (update.Str("stage") != "compare")
        {
            flow.Final = update;
            flow.Resume?.TrySetResult(false);
            if (flow.Dialog.IsLoaded) flow.Dialog.Hide();
            return;
        }
        if (flow.Comparing || flow.Invalid || AudioService.Now >= flow.Until) return;
        flow.Comparing = true;
        var id = flow.Id;
        var code = update.Str("code");
        var replace = update.Str("replace");
        var replacePending = update.Str("replacePending");
        var issuing = update.Str("purpose") == "issuer";
        var inRoom = flow.Binding != null;
        var host = flow.Body;
        var body = Stack();
        // A long, expanded fingerprint can leave the old body scrolled to the bottom.
        // A new comparison must open at the first group, before the decisions.
        if (flow.Dialog.Content is DependencyObject content) FindScroll(content)?.ChangeView(null, 0, null, true);
        body.Spacing = inRoom ? 12 : 9;
        host.Children.Clear();
        if (inRoom)
        {
            UpdateRoomStep(flow);
            var guide = Text(T("一人读，另一人逐组核对。开头的 0 也要读。",
                "One person reads, the other checks each group. Read any leading zeros."));
            var privacy = Secondary(T("房内其他人也能听到。建议当面或通过其他可信渠道核对。",
                "Others in the room can hear you. Compare in person or over a separate trusted channel if possible."));
            body.Children.Add(privacy);
            body.Children.Add(guide);
            body.Children.Add(VerificationDigits(code));
        }
        else
        {
            body.Children.Add(Heading(T("核对两台设备上的数字", "Compare both devices"), 18));
            body.Children.Add(Secondary(issuing ? T("请亲自逐组核对，别漏掉开头的 0。", "Compare each group yourself, including leading zeros.") :
                T("别漏掉开头的 0。看不到原设备上的数字，或任何一位不同，请取消。", "Include leading zeros. Cancel if you can’t see the numbers on the original device or if any digit differs.")));
            body.Children.Add(VerificationDigits(code));
        }
        var details = inRoom ? DeviceFields(update) : issuing ? Stack(CodeField(T("将授权的账号", "Account to authorize"), CurrentUser),
            CodeField(T("新设备候选摘要", "New device candidate digest"), update.Str("fingerprint"))) : DeviceIdentity(update);
        if (inRoom)
        {
            details.Children.Insert(0, Text(T("数字不同就选「数字不一致」，通话会继续。暂时无法核对时可以先收起。",
                "If any digit differs, choose “Numbers differ”. The call continues. You can hide this check and come back later.")));
        }
        else if (issuing)
        {
            var effect = Stack(Text(T("授权后，新设备可以登录你的账号。", "The new device will be able to sign in."), 14, "ChirpHeading"),
                Text(T("数字不同或无法核对时，请取消核验。", "Cancel if the numbers differ or you can’t compare them.")));
            effect.Spacing = 3;
            body.Children.Add(Line(effect, Tile("\uE72E", Tone.Mint)));
        }
        if (replace != "") body.Children.Add(Field(T("配对后成功登录将替换此本机身份", "A successful sign-in will replace this identity"), replace));
        if (replacePending != "")
        {
            body.Children.Insert(0, PendingImpact());
            details.Children.Insert(0, CodeField(T("暂存设备完整指纹", "Staged device fingerprint"), replacePending));
        }
        var label = new TextBox { Header = T("好友备注（仅自己可见）", "Private friend label"), MaxLength = 160,
            CornerRadius = new CornerRadius(9), MinHeight = 40 };
        if (inRoom)
        {
            label.Text = IdentityDirectory.VerificationLabel(directory, update);
            body.Children.Add(LabelGuide(label, update, inRoom: true));
        }
        Identify(label, "PrivateLabel");
        var positive = inRoom ? T("三组数字一致，确认", "All three groups match") :
            issuing ? T("数字一致，授权登录", "Numbers match, allow sign-in") : T("数字一致，继续配对", "Numbers match, continue pairing");
        var confirm = ConfirmButton(replacePending == "" ? positive :
            T("数字一致，替换暂存身份", "Numbers match, replace staged identity"), async () =>
        {
            if (flow != exchange || flow.Final != null || flow.Confirming || AudioService.Now >= flow.Until) return;
            string note = label.Text.Trim();
            if (inRoom && !DesktopText.ValidLabel(note)) throw new IOException("INVALID_LABEL");
            label.IsEnabled = false;
            try
            {
                await LocalPresence();
                if (exchange != flow || flow.Resume != null || flow.Final != null || flow.Invalid || AudioService.Now >= flow.Until || !flow.Dialog.IsLoaded) return;
                if (inRoom && !IdentityDirectory.ValidInvitation(call, update)) throw new IOException("VERIFICATION_ENDED");
                flow.Confirming = true;
                try { await Rpc("confirmSAS", new { id, verification = flow.RoomToken, code, label = note, replace, replacePending }); }
                catch { flow.Confirming = false; throw; }
            }
            finally { if (!flow.Confirming) label.IsEnabled = true; }
            if (flow != exchange || flow.Final != null || flow.Invalid) return;
            // Keep the digits visible for the other party until both tags arrive.
            host.Children.Clear();
            host.Width = double.NaN;
            host.MaxWidth = FormWidth;
            var mark = Glyph("\uE73E", 19);
            mark.Style = Design("ChirpMintIcon");
            host.Children.Add(Line(Caption(inRoom ? T("已确认，等待对方核对", "Confirmed. Waiting for the other person") :
                T("本机已确认，等待另一台设备", "Confirmed. Waiting for the other device"),
                inRoom ? T("双方确认后即可完成核验。", "Both of you need to confirm.") :
                    T("请保持两台设备在线，直到核验完成。", "Keep both devices online until verification finishes.")), mark,
                VerificationWait()));
            host.Children.Add(VerificationDigits(code));
            if (inRoom) UpdateRoomStep(flow);
        }, "\uE73E");
        if (replacePending != "") confirm.Style = Design("ChirpDestructiveButton");
        if (inRoom)
        {
            void ValidateLabel() => confirm.IsEnabled = label.IsEnabled && DesktopText.ValidLabel(label.Text.Trim());
            label.TextChanged += (_, _) => ValidateLabel();
            label.IsEnabledChanged += (_, _) => ValidateLabel();
            ValidateLabel();
            var mismatch = Identify(DestructiveButton(T("数字不一致", "Numbers differ"), async () =>
            {
                if (exchange != flow || flow.Final != null || flow.Confirming || flow.Invalid || AudioService.Now >= flow.Until || !flow.Dialog.IsLoaded) return;
                flow.Confirming = true;
                try { await Rpc("mismatchSAS", new { id, verification = flow.RoomToken }); }
                catch { flow.Confirming = false; throw; }
            }, "\uE711"), "MismatchVerification");
            var actions = AccessPair(mismatch, Identify(confirm, "ConfirmVerification"));
            actions.ColumnDefinitions[1].Width = new GridLength(1.45, GridUnitType.Star);
            mismatch.MinHeight = confirm.MinHeight = 46;
            mismatch.Padding = confirm.Padding = new Thickness(8, 9, 8, 9);
            body.Children.Add(actions);
        }
        else
        {
            body.Children.Add(PairingClock());
            confirm.HorizontalAlignment = HorizontalAlignment.Center;
            body.Children.Add(Identify(NeedsTime(confirm), "ConfirmVerification"));
        }
        var heading = inRoom ? T("设备信息与指纹", "Device and fingerprint") :
            issuing ? T("授权账号与设备详情", "Account and device details") : T("核对账号和设备详情", "Account and device details");
        host.Children.Add(ComparisonView(host, body, details, heading, inRoom ? "VerificationDetails" : "PairingAccountDetails"));
        if (host.IsLoaded) Reveal(host, 6, 180);
    }
}
