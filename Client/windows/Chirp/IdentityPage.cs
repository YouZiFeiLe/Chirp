using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace Chirp;

public sealed partial class MainPage
{
    private bool accessBusy;
    private bool choosingSite;
    private readonly ApplicationReceipts applicationReceipts = new();
    private async Task AtAccess(Func<Task> action)
    {
        if (accessBusy || Online || locking || stopped) return;
        if (!state.Bool("locked")) DisarmLaunch();
        accessBusy = true;
        Access.IsEnabled = WelcomeSettings.IsEnabled = false;
        try { await action(); }
        finally
        {
            accessBusy = false;
            Access.IsEnabled = WelcomeSettings.IsEnabled = true;
            ResumeCallback();
        }
    }
    private Button AccessButton(string label, Func<Task> action, bool primary = false, string? glyph = null) =>
        ActionButton(label, () => AtAccess(action), primary, glyph);

    private static Button CenteredAction(Button button)
    {
        button.HorizontalAlignment = HorizontalAlignment.Center;
        button.MinWidth = 160;
        button.MinHeight = 42;
        return button;
    }

    private static Button WideAccessButton(Button button, double height = 46)
    {
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        button.MinHeight = height;
        return button;
    }
    private static Grid AccessPair(Button first, Button second)
    {
        var actions = new Grid { ColumnSpacing = 12 };
        actions.ColumnDefinitions.Add(new ColumnDefinition());
        actions.ColumnDefinitions.Add(new ColumnDefinition());
        first.VerticalAlignment = second.VerticalAlignment = VerticalAlignment.Stretch;
        Grid.SetColumn(second, 1);
        actions.Children.Add(WideAccessButton(first));
        actions.Children.Add(WideAccessButton(second));
        return actions;
    }

    // Activation is untrusted input. Never connect, change accounts or start
    // authorization merely because a browser or another process sent a URI.
    internal void HandleCallback(string link)
    {
        DisarmLaunch();
        if (closed || stopped || locking || lockedByOS || prompting) return;
        // Keep the action bound to the exact code the user was notified about.
        if (pendingCallback != "") return;
        pendingCallback = link;
        ResumeCallback();
    }
    private void ResumeCallback()
    {
        if (!loaded || closed || stopped || locking || lockedByOS || accessBusy || state == null ||
            state.Bool("locked") || state.Bool("corrupt") || state.Bool("reconnecting") || state.Bool("expired") ||
            pendingCallback == "" || LinkNotice.IsOpen) return;
        var link = pendingCallback;
        var connect = link.StartsWith("chirp://connect?", StringComparison.Ordinal);
        LinkNotice.Message = connect ?
            (Online ? T("收到连接码。切换服务器前请先退出登录。", "Server connection code received. Sign out first to switch servers.") : T("收到服务器连接码", "Server connection code received")) :
            (Online ? T("收到设备配对链接", "Device pairing link received") : T("收到配对链接。请先登录对应的服务器。", "Pairing link received. Sign in to the corresponding server first."));
        var action = connect ? T("填入连接码", "Fill in code") : T("查看", "Review");
        if (connect && !Online && state["site"] != null)
            LinkNotice.Message = T("收到新的服务器连接码。填入后将返回连接页。", "New server connection code received. Filling it in takes you back to the connection page.");
        if (connect && !Online && DesktopText.ConnectionHint(link) is { Length: > 0 } target)
            LinkNotice.Message = state["site"] != null ?
                T($"收到 {target} 的连接码。\n填入后将返回连接页。", $"Code for {target}.\nFilling it in takes you back to the connection page.") :
                T($"收到 {target} 的连接码。\n填入后还需点「连接」。", $"Code for {target}.\nSelect Connect after filling it in.");
        LinkNotice.ActionButton = connect != Online ? ActionButton(action, async () =>
        {
            if (link != pendingCallback || accessBusy) return;
            pendingCallback = "";
            LinkNotice.IsOpen = false;
            LinkNotice.ActionButton = null;
            if (link == "") return;
            if (connect) await AtAccess(() => ImportSiteCode(link));
            else await InspectPairingCode(link);
        }) : null;
        if (LinkNotice.ActionButton is Button button)
        {
            Identify(button, "ReviewLink");
            if (connect && !Online) button.Style = Design("ChirpPrimary");
            button.Margin = new Thickness(0, 2, 0, 10);
        }
        LinkNotice.IsOpen = true;
    }
    private static StackPanel AccessState(Gull pose, string title, string hint, params UIElement[] actions)
    {
        var name = Heading(title, 29);
        var detail = Secondary(hint, 15);
        name.TextAlignment = detail.TextAlignment = TextAlignment.Center;
        var result = Stack(Illustration(pose, 112), name, detail);
        result.Spacing = 16;
        foreach (var action in actions) result.Children.Add(action);
        return result;
    }

    private void RenderAccess(string siteDraft = "", bool skippedRoom = false)
    {
        if (Online || closed || stopped || state == null) return;
        FrameworkElement content;
        var showSettings = true;
        if (state.Bool("corrupt"))
        {
            var caution = Secondary(T("仍然打不开？清空会移除这台电脑上保存的所有服务器的登录信息。",
                "Still locked out? Clearing removes all saved identities on this PC."));
            caution.TextAlignment = TextAlignment.Center;
            content = AccessState(Gull.Folder, T("无法读取本机身份", "Can't read local identities"),
                T("请确认你用的是原来的 Windows 账号，并检查磁盘是否可用。", "Check that you’re using your usual Windows account and that your storage is available."),
                CenteredAction(AccessButton(T("重新读取", "Try again"), () => EndSession("lock"), true, "\uE72C")),
                Rule(), caution,
                CenteredAction(DestructiveButton(T("清空本机所有账号", "Clear all local accounts"), () => AtAccess(EraseAll), "\uE74D")));
        }
        else if (state.Bool("locked"))
            content = AccessState(Gull.Key, T("欢迎回来", "Welcome back"),
                T("用 Windows Hello 解锁这台电脑上保存的账号。", "Unlock your saved identities with Windows Hello."),
                CenteredAction(Identify(AccessButton(T("解锁", "Unlock"), () => WithHello("unlock"), true, "\uE785"), "Unlock")));
        else if (state.Bool("reconnecting") || state.Bool("expired"))
        {
            var expired = state.Bool("expired");
            var panel = AccessState(expired ? Gull.Identity : Gull.Laptop,
                expired ? T("需要再次验证", "Verification needed") : T("正在恢复登录", "Signing you back in"),
                expired ? T("上次登录已过期。\n若账号还在其他设备上登录，请先在那里退出。", "Your sign-in expired. If you're still signed in elsewhere, sign out there first.") :
                    roomReturn != null ? T("登录后将尝试重连原房间。\n", "We’ll try to rejoin your room after sign-in.\n") + ReturnMic(roomReturn.Open) :
                    skippedRoom ? T("已取消房间重连。登录后将进入大厅。", "Room reconnection cancelled. You’ll go to the lobby after sign-in.") :
                    T("正在确认上次连接。\n通话已结束，登录后可重新加入。", "Checking your previous connection. Rejoin the room after signing in."));
            if (expired) panel.Children.Add(CenteredAction(NeedsTime(AccessButton(T("用 Windows Hello 恢复登录", "Resume with Windows Hello"), () => WithHello("resumeIdle"), true, "\uE72E"))));
            else panel.Children.Add(new ProgressRing { Width = 28, Height = 28, IsActive = true });
            var back = CenteredAction(AccessButton(T("返回账号选择", "Back to accounts"),
                async () => { StopReturning(); AcceptState(await Rpc("stopReconnect")); }, glyph: "\uE72B"));
            if (roomReturn is { } pending)
            {
                var skip = CenteredAction(Identify(AccessButton(T("仅取消房间重连", "Skip rejoining the room"), () =>
                {
                    if (roomReturn == pending) { StopReturning(); RenderAccess(skippedRoom: true); }
                    return Task.CompletedTask;
                }), "CancelRoomReturn"));
                if (english) skip.MinWidth = back.MinWidth = 192;
                panel.Children.Add(skip);
            }
            panel.Children.Add(back);
            content = panel;
        }
        else if (state["site"] is { } site)
        {
            content = ChooseIdentity(site);
            showSettings = false;
        }
        else if (!choosingSite && state["lastLogin"] is { } last)
        {
            content = SavedLogin(last);
            showSettings = false;
        }
        else content = ChooseSite(siteDraft);
        Access.Content = content;
        WelcomeSettings.Visibility = Visible(showSettings);
        Reveal(Access, 10, 280);
        WelcomeScroller.ChangeView(null, 0, null, true);
    }

    private Task ShowSiteChooser(bool show) => AtAccess(() =>
    {
        choosingSite = show;
        Banner.IsOpen = false;
        RenderAccess();
        return Task.CompletedTask;
    });

    private string OtherDeviceSignOut => T("登录后，这个账号会从其他设备退出。",
        "Signing in will sign this account out on other devices.");

    private StackPanel SavedLogin(JsonNode last)
    {
        var portrait = new Border
        {
            Style = Design("ChirpPortraitFrame"), HorizontalAlignment = HorizontalAlignment.Center,
            Child = Portrait(last, 88)
        };
        var name = Heading(MemberName(last), 26);
        var origin = Secondary(last.Str("origin"), 14);
        name.TextAlignment = origin.TextAlignment = TextAlignment.Center;
        var identity = Stack(name, origin);
        identity.Spacing = 4;

        var resume = NeedsTime(AccessButton(T("继续登录", "Continue"),
            () => ContinueSaved(last, false), true, "\uE72A"));
        Identify(resume, "ContinueSaved");
        var hint = Secondary(OtherDeviceSignOut);
        hint.TextAlignment = TextAlignment.Center;
        AutomationProperties.SetHelpText(resume, hint.Text);
        var change = QuietButton(T("切换服务器或账号", "Switch server or account"), () => ShowSiteChooser(true), "\uE8AB");
        Identify(change, "SwitchSiteOrAccount");
        change.HorizontalAlignment = HorizontalAlignment.Center;
        var actions = Stack(hint, WideAccessButton(resume), change);

        var panel = Stack(portrait, identity, actions);
        panel.Tag = actions;
        actions.Visibility = Visible(!resumingSaved);
        panel.Spacing = 16;
        panel.MaxWidth = 320;
        return panel;
    }

    // The draft belongs to this particular form. Rebuilding its localized
    // controls can carry it over, but leaving the page or locking cannot.
    private TextBox? SiteCodeEditor => (Access.Content as StackPanel)?.Tag as TextBox;

    private Task PasteSiteCode()
    {
        if (SiteCodeEditor is { } editor && !accessBusy)
        {
            editor.Focus(FocusState.Programmatic);
            editor.SelectAll();
            editor.PasteFromClipboard();
        }
        return Task.CompletedTask;
    }

    private void InvalidSiteCode()
    {
        var replace = Identify(QuietButton(T("重新粘贴", "Paste again"), PasteSiteCode, "\uE77F"), "ReplaceSiteCode");
        replace.Tag = nameof(InvalidSiteCode);
        replace.Style = Design("ChirpSurfaceButton");
        replace.Margin = new Thickness(0, 2, 0, 10);
        Notice(Error("INVALID_SERVER_ADDRESS"), InfoBarSeverity.Error, replace);
    }

    private FrameworkElement ChooseSite(string draft)
    {
        var input = new TextBox
        {
            PlaceholderText = T("粘贴或输入完整连接码", "Paste or enter the full code"),
            CornerRadius = new CornerRadius(10),
            MinHeight = 46, Padding = new Thickness(14, 12, 8, 12),
            MaxLength = 4096, Text = draft, SelectionStart = draft.Length,
            IsSpellCheckEnabled = false, IsTextPredictionEnabled = false, FlowDirection = FlowDirection.LeftToRight
        };
        Identify(input, "SiteCode");
        var codeLabel = T("服务器连接码", "Server connection code");
        AutomationProperties.SetName(input, codeLabel);
        var sites = state.Rows("sites").ToArray();
        FrameworkElement title = Heading(T("连接服务器", "Connect to a server"), 32);
        if (state?["lastLogin"] != null)
        {
            var back = Tool("\uE72B", T("返回上次登录", "Back to saved sign-in"), () => ShowSiteChooser(false));
            title = Line(title, Identify(back, "BackToSavedLogin"));
        }
        var intro = Stack(title, Secondary(sites.Length == 0
            ? T("使用管理员发来的连接码或二维码。", "Use the connection code or QR code from your administrator.")
            : T("选择最近的服务器，或使用新的连接码。", "Choose a recent server or enter a new connection code."), 15));
        intro.Spacing = 8;
        var body = Stack(intro);
        body.Tag = input;
        body.Spacing = 24;
        if (sites.Length > 0)
        {
            var recent = Stack(Heading(T("最近连接", "Recent server"), 15), Card(SiteChoice(sites[0], primary: true)));
            recent.Spacing = 8;
            if (sites.Length > 1)
            {
                var more = Stack();
                more.Spacing = 8;
                foreach (var site in sites.Skip(1))
                {
                    if (more.Children.Count > 0) more.Children.Add(Rule());
                    more.Children.Add(SiteChoice(site));
                }
                recent.Children.Add(Identify(new Expander
                {
                    Header = T($"其他服务器 · {sites.Length - 1}", $"Other servers · {sites.Length - 1}"),
                    Content = more, HorizontalAlignment = HorizontalAlignment.Stretch
                }, "OtherSites"));
            }
            body.Children.Add(recent);
        }

        var check = SiteCodeButton(input);
        var paste = ActionButton(T("粘贴", "Paste"), PasteSiteCode, sites.Length == 0, "\uE77F");
        if (sites.Length == 0)
        {
            // An incoming link has its own primary action until dismissed.
            long token = 0;
            void UpdatePaste() => paste.Style = Design(LinkNotice.IsOpen && LinkNotice.ActionButton != null ?
                "ChirpSurfaceButton" : "ChirpPrimary");
            paste.Loaded += (_, _) =>
            {
                UpdatePaste();
                token = LinkNotice.RegisterPropertyChangedCallback(InfoBar.IsOpenProperty, (_, _) => UpdatePaste());
            };
            paste.Unloaded += (_, _) => LinkNotice.UnregisterPropertyChangedCallback(InfoBar.IsOpenProperty, token);
        }
        Identify(paste, "PasteSite");
        paste.MinHeight = check.MinHeight = 48;
        paste.MinWidth = check.MinWidth = 106;
        paste.HorizontalAlignment = check.HorizontalAlignment = HorizontalAlignment.Stretch;
        var command = new Grid { Children = { paste, check } };
        var row = Line(input, trailing: command);
        row.ColumnSpacing = 10;
        var target = Identify(Secondary(""), "ConnectionTarget");
        target.FlowDirection = FlowDirection.LeftToRight;
        var entry = Stack(Heading(codeLabel, 15), row, target);
        entry.Spacing = 9;
        body.Children.Add(entry);
        void ShowCommand()
        {
            var empty = string.IsNullOrWhiteSpace(input.Text);
            paste.Visibility = Visible(empty);
            check.Visibility = Visible(!empty);
            var host = empty ? "" : DesktopText.ConnectionHint(input.Text.Trim());
            target.Visibility = Visible(host != "");
            target.Text = host == "" ? "" : T($"连接码中的地址为 {host}", $"Address in code · {host}");
        }
        ShowCommand();
        input.TextChanged += (_, _) =>
        {
            if (input == SiteCodeEditor && Banner.ActionButton?.Tag is nameof(InvalidSiteCode))
            {
                Banner.IsOpen = false;
                Banner.ActionButton = null;
            }
            ShowCommand();
        };

        var scan = Identify(ActionButton(T("扫描二维码", "Scan QR code"), () => ImportSiteQr(CameraCode), glyph: "\uED14"), "ScanSite");
        var file = Identify(ActionButton(T("从图片导入", "Scan from image"), () => ImportSiteQr(ImageCode), glyph: "\uEB9F"), "OpenSiteImage");
        scan.Style = file.Style = Design("ChirpSurfaceButton");
        var qr = Stack(Divider(T("或使用二维码", "Or use a QR code")), AccessPair(scan, file));
        qr.Spacing = 18;
        body.Children.Add(qr);
        return body;
    }

    private Button SiteCodeButton(TextBox input)
    {
        static Grid ButtonContent(string text, FrameworkElement icon)
        {
            var row = Line(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center }, icon);
            row.ColumnSpacing = 8;
            row.HorizontalAlignment = HorizontalAlignment.Center;
            return row;
        }
        var label = T("连接", "Connect");
        var connecting = T("连接中", "Connecting");
        var ring = new ProgressRing { Width = 20, Height = 20, IsActive = false };
        var caption = ButtonContent(label, Glyph("\uE72A"));
        var loading = ButtonContent(connecting, ring);
        var check = Glyph("\uE73E", 23);
        check.Style = Design("ChirpToolIcon");
        var content = new Grid { Children = { caption, loading, check } };
        var button = WideAccessButton(new Button { Style = Design("ChirpPrimary"), Content = content }, 48);
        Identify(button, "InspectSite");
        AutomationProperties.SetLiveSetting(button, AutomationLiveSetting.Polite);
        void ShowStep(UIElement step, string name)
        {
            foreach (var item in content.Children) item.Opacity = item == step ? 1 : 0;
            AutomationProperties.SetName(button, name);
        }
        ShowStep(caption, label);

        async Task CheckAndConnect()
        {
            var fade = systemUI.AnimationsEnabled ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(140) } : null;
            foreach (var item in content.Children) item.OpacityTransition = fade;
            ring.Visibility = Visible(fade != null);
            ring.IsActive = fade != null;
            ShowStep(loading, connecting);
            try
            {
                await ConnectSiteCode(input.Text.Trim(), fade, () => ShowStep(check, T("已连接", "Connected")));
            }
            finally
            {
                ring.IsActive = false;
                if (input == SiteCodeEditor) ShowStep(caption, label);
            }
        }

        async Task Submit()
        {
            if (input != SiteCodeEditor || !button.IsEnabled || accessBusy) return;
            await Run(() => AtAccess(CheckAndConnect), progress: false);
            if (input == SiteCodeEditor && Owner.AtFront()) input.Focus(FocusState.Programmatic);
        }
        button.Click += async (_, _) => await Submit();
        // Restoring text before the editor is loaded may not raise TextChanged.
        button.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        input.TextChanged += (_, _) =>
        {
            DisarmLaunch();
            button.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        };
        input.KeyDown += async (_, args) =>
        {
            if (args.Key != VirtualKey.Enter || !button.IsEnabled) return;
            args.Handled = true;
            await Submit();
        };
        return button;
    }

    private async Task ConnectSiteCode(string link, ScalarTransition? fade, Action showCheck)
    {
        var owner = sessionNumber;
        Banner.IsOpen = false;
        // Start the request immediately. Only a successful fast connection waits for the spinner.
        var minimum = fade != null ? Task.Delay(240) : Task.CompletedTask;
        JsonNode next;
        try
        {
            var site = await InspectSite(link);
            next = await ConnectSite(site);
        }
        catch (IOException e) when (e.Message == "INVALID_SERVER_ADDRESS")
        {
            RequireSession(owner);
            InvalidSiteCode();
            return;
        }
        catch (ProtocolException e) when (e.Message is "IDENTITY_CHANGED" or "SERVER_CONFIGURATION_CHANGED")
        {
            RequireSession(owner);
            Notice(T("服务器身份与连接码或本机记录不符，或配置已回退。请向管理员确认连接码。",
                "The server identity doesn't match the code or saved record, or its configuration was rolled back. Check the code with your administrator."), InfoBarSeverity.Error);
            return;
        }
        await minimum;
        RequireSession(owner);
        showCheck();
        if (fade != null)
        {
            await Task.Delay(420);
            RequireSession(owner);
            WelcomeBody.OpacityTransition = fade;
            WelcomeBody.Opacity = 0;
            await Task.Delay(fade.Duration);
            WelcomeBody.Opacity = 1;
            RequireSession(owner);
        }
        AcceptState(next);
    }

    private Task ImportSiteQr(Func<Task<string?>> readCode) => Run(() => AtAccess(async () =>
    {
        if (SiteCodeEditor != null && await readCode() is { } code) await ImportSiteCode(code);
    }));

    // Validate imported codes locally before replacing a draft or leaving another site.
    private async Task ImportSiteCode(string link)
    {
        if (!link.StartsWith("chirp://connect?", StringComparison.Ordinal)) throw new IOException("WRONG_CODE_KIND");
        await InspectSite(link);
        if (state?["site"] != null) await ChangeSite();
        Banner.IsOpen = false;
        if (SiteCodeEditor is { } editor)
        {
            editor.Text = link;
            editor.SelectionStart = link.Length;
        }
        else
        {
            choosingSite = true;
            RenderAccess(link);
        }
    }

    private Grid SiteChoice(JsonNode site, bool primary = false)
    {
        var origin = site.Str("origin");
        var last = state?["lastLogin"];
        var account = last != null && last.Str("origin") == origin ? MemberName(last) : "";
        var details = account == "" ? (FrameworkElement)Text(origin, 15, "ChirpHeading") : Caption(account, origin, 15);
        var connect = AccessButton(T("连接", "Connect"), async () => AcceptState(await ConnectSite(site)), primary);
        Label(connect, T($"连接到 {origin}", $"Connect to {origin}"));
        return Line(details, Illustration(Gull.Language, account == "" ? 36 : 44), connect);
    }

    private StackPanel SiteIdentity(JsonNode site) => Stack(Line(Identify(Heading(site.Str("origin"), 17), "ReviewOrigin"), Illustration(Gull.Language, 48)),
        Secondary(T("可与管理员核对下面两项信息。", "You can check these details with your administrator.")),
        CodeField(T("服务器编号", "Server ID"), site.Str("sid")), CodeField(T("根指纹", "Root fingerprint"), site.Str("fingerprint")));
    private async Task<JsonNode> InspectSite(string link)
    {
        try { return await Rpc("inspect", new { link }) ?? throw new IOException("INVALID_SERVER_CONFIGURATION"); }
        catch (ProtocolException e) when (e.Message is "INVALID" or "INVALID_SERVER_CONFIGURATION")
        {
            // Inspection happens locally, before the server has sent a configuration.
            throw new IOException("INVALID_SERVER_ADDRESS", e);
        }
    }

    private async Task<JsonNode> ConnectSite(JsonNode site)
    {
        Banner.IsOpen = false;
        var scope = site.Str("scope");
        var next = await Rpc("connect", new { scope });
        if (next?["site"] == null || next.Str("scope") != scope) throw new IOException("INVALID_SERVER_CONFIGURATION");
        return next;
    }
    private async Task ChangeSite()
    {
        var next = await Rpc("disconnect");
        choosingSite = true;
        AcceptState(next);
    }

    private StackPanel AccountHeader(JsonNode site, string title)
    {
        var details = T("服务器信息", "Server details");
        var info = Tool("\uE946", details, () => AtAccess(() => Read(details, SiteIdentity(site))));
        var verified = Glyph("\uE930", 16);
        verified.Style = Design("ChirpMintIcon");
        var status = Line(Secondary(T("服务器已验证", "Server verified")), verified);
        status.ColumnSpacing = 6;
        var origin = Text(site.Str("origin"), 15, "ChirpHeading");
        origin.FlowDirection = FlowDirection.LeftToRight;
        var address = Stack(origin, status);
        address.Spacing = 4;
        var change = QuietButton(T("切换", "Switch server"), () => AtAccess(ChangeSite), "\uE8AB");
        Identify(change, "ChangeSite");
        Label(change, T("切换服务器", "Switch server"));
        var actions = Row(Identify(info, "SiteDetails"), change);
        var header = Stack(Heading(title, 30), Line(address, trailing: actions));
        header.Spacing = 12;
        header.Margin = new Thickness(0, 0, 0, 6);
        return header;
    }

    private Button AccountOption(string title, string hint, Gull pose, Func<Task> action)
    {
        var button = QuietButton(title, () => AtAccess(action));
        var content = Line(Caption(title, hint), Illustration(pose, 56), Glyph("\uE76C", 13));
        button.Content = content;
        button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        button.Padding = new Thickness(12, 7, 14, 7);
        // The caption and icon have their own theme brushes. Pairing can start disabled before load.
        void UpdateOpacity() => content.Opacity = button.IsEnabled ? 1 : .55;
        button.Loaded += (_, _) => UpdateOpacity();
        button.IsEnabledChanged += (_, _) => UpdateOpacity();
        AutomationProperties.SetHelpText(button, hint);
        return WideAccessButton(button, 74);
    }

    private StackPanel AccountOptions(bool firstAccount, bool canPair)
    {
        var label = T("注册新账号", "Create an account");
        Task Register() => Enroll(false);
        var divider = Divider(T("已有账号？", "Already have an account?"));
        divider.Margin = new Thickness(0, 10, 0, 2);
        var options = Stack();
        var methods = Stack();
        methods.Spacing = 3;
        var register = Identify(AccountOption(label, T("填写昵称，保存备份后提交申请", "Choose a name, save a backup and apply."), Gull.Identity, Register), "StartRegistration");
        if (firstAccount)
            options.Children.Add(new Border { Style = Design("ChirpPanel"), Child = register });
        else
            methods.Children.Add(register);
        if (firstAccount) options.Children.Add(divider);
        if (canPair)
        {
            if (methods.Children.Count != 0) methods.Children.Add(Rule());
            var pair = AccountOption(T("配对这台电脑", "Pair this PC"),
                T("用已登录的设备扫码授权", "Scan with a signed-in device."),
                Gull.Laptop, () => StartVerification(new { action = "candidate" }));
            methods.Children.Add(Identify(NeedsTime(pair), "PairThisDevice"));
        }
        if (methods.Children.Count != 0) methods.Children.Add(Rule());
        var recover = AccountOption(T("恢复账号", "Recover account"),
            T("需要 .chirpkey 文件和恢复密码", "Use your .chirpkey file and password."),
            Gull.Key, () => Enroll(true));
        methods.Children.Add(Identify(recover, "StartRecovery"));
        if (firstAccount) options.Children.Add(new Border { Style = Design("ChirpPanel"), Child = methods });
        else options.Children.Add(DetailSection(T("添加其他账号", "Add another account"), "\uE710", methods, "OtherAccounts"));
        return options;
    }

    // A restored or freshly paired identity can have no display name yet.
    // Don't imply that the first letters of its identifier are a nickname.
    private string AccountTitle(JsonNode row)
    {
        if (row.Str("name").Length != 0) return MemberName(row);
        var account = row.Str("account");
        var saved = state.Rows("accounts").FirstOrDefault(r => r.Str("account") == account && r.Str("name").Length != 0);
        if (saved != null) return MemberName(saved);
        var tail = account.Length < 6 ? account : account[^6..].ToUpperInvariant();
        return T($"账号 · {tail}", $"Account · {tail}");
    }

    private StackPanel ChooseIdentity(JsonNode site)
    {
        var rows = state.Rows("accounts").ToArray();
        var attempt = state?["pairAttempt"];
        var reminder = state.Bool("pickup") ? null : attempt;
        var paired = reminder == null ? null : rows.SingleOrDefault(row =>
            row.Str("account") == reminder.Str("account") && row.Str("id") == reminder.Str("device") &&
            row.Str("fingerprint") == reminder.Str("fingerprint"));
        var firstAccount = rows.Length == 0 && attempt == null;
        var heading = firstAccount ? T("添加账号", "Add an account") :
            rows.Length == 0 ? T("配对这台电脑", "Pair this PC") : T("选择账号", "Choose an account");
        var panel = Stack(AccountHeader(site, heading));
        panel.Spacing = 16;
        if (reminder != null && paired == null) panel.Children.Add(PairingReminder(reminder, false));
        foreach (var row in rows.OrderByDescending(r => r == paired).ThenByDescending(r => r.Bool("selected")))
        {
            var pending = row.Bool("pending");
            var kind = row.Str("kind");
            var caption = pending ? kind switch
            {
                "recover" => T("恢复申请", "Recovery"),
                "register" => T("注册申请", "Registration"),
                _ => T("待首次登录", "Ready to sign in")
            } : T("已保存在这台电脑", "Saved on this PC");
            var application = pending && kind is "recover" or "register";
            var status = application ? applicationReceipts.Status(state.Str("scope"), row) : "";
            var description = status switch
            {
                "approved" => T("已通过", "Approved"),
                "rejected" => T("已拒绝", "Declined"),
                "pending" => T("审批中", "Awaiting approval"),
                _ when application && !row.Bool("correctable") => T("待查询", "Check for updates"),
                _ when row.Bool("correctable") => T("需要新昵称", "New name needed"),
                _ => ""
            };
            var details = Stack(NameHeading(AccountTitle(row), 16));
            details.VerticalAlignment = VerticalAlignment.Center;
            details.Spacing = 4;
            if (status == "approved")
                details.Children.Add(Text(kind == "register" ? T("注册已通过", "Registration approved") :
                    T("恢复已通过", "Recovery approved"), 13, "ChirpMintText"));
            else if (row.Bool("selected"))
                details.Children.Add(Text(T("上次登录", "Last sign-in"), 13, "ChirpAccent"));
            else details.Children.Add(Secondary(description == "" ? caption : $"{caption}  ·  {description}"));
            var info = Tool("\uE946", T("账号与设备详情", "Account and device details"), () => Read(caption, DeviceIdentity(row)));
            var identity = Stack();
            Button SignIn(bool primary) => NeedsTime(AccessButton(
                pending && kind == "register" ? T("激活并登录", "Activate and sign in") : T("登录", "Sign in"),
                () => Login(row), primary, "\uE72A"));
            if (!pending || status == "approved")
            {
                var signIn = SignIn(status == "approved" || row.Bool("selected") || rows.Length == 1);
                var actions = Row(info, signIn);
                actions.VerticalAlignment = VerticalAlignment.Center;
                identity.Children.Add(Line(details, Portrait(row, 48), actions));
            }
            else
            {
                identity.Children.Add(Line(details, Portrait(row, 48), info));
                var discard = QuietButton(PendingActionLabels(kind).Discard, () => AtAccess(() => DiscardApplication(row)),
                    application ? null : "\uE74D");
                if (!application) discard.Style = Design("ChirpQuietDanger");
                if (status == "rejected")
                {
                    identity.Children.Add(Secondary(T("删除这台电脑上的申请记录后，可以重新申请。", "Remove this local record to apply again.")));
                    discard.Style = Design("ChirpDestructiveButton");
                    identity.Children.Add(WideAccessButton(discard));
                }
                else if (row.Bool("correctable"))
                {
                    identity.Children.Add(Text(T("这个昵称不可用", "This name isn't available"), 14, "ChirpDanger"));
                    identity.Children.Add(Secondary(T("更换昵称后仍可使用已保存的备份。", "Your saved backup will still work with a new name.")));
                    identity.Children.Add(AccessPair(AccessButton(T("修改昵称", "Edit name"), () => SubmitMissingApplication(row), true), discard));
                }
                else if (application)
                    identity.Children.Add(AccessPair(AccessButton(T("查看进度", "Check status"), () => CheckApplication(row), true), discard));
                else
                    identity.Children.Add(AccessPair(SignIn(rows.Length == 1), discard));
            }
            panel.Children.Add(new Border { Style = Design("ChirpCard"), Child = identity });
            if (reminder != null && row == paired) panel.Children.Add(PairingReminder(reminder, true));
        }
        if (state.Bool("pickup") && attempt != null)
        {
            panel.Children.Add(Card(Line(Caption(T("继续设备配对", "Resume pairing"), T("上次授权还差最后一步。完成后就能在这台电脑上登录。", "Finish setting up this PC to sign in with the account you authorized.")), Illustration(Gull.Key, 52)),
                PairingFields(attempt),
                AccessPair(NeedsTime(AccessButton(T("完成配对", "Finish pairing"), async () =>
                {
                    await LocalPresence();
                    AcceptState(await Rpc("pickup"));
                }, true)),
                    DestructiveButton(T("放弃配对", "Discard pairing"), () => AtAccess(async () =>
                    {
                        var box = Dialogs.Box(XamlRoot, T("放弃这次配对？", "Discard pending pairing?"),
                            Text(T("之后需要重新配对。本机记录会删除，服务器上的登记仍然保留。", "You'll need to pair again. The registration on the server remains.")),
                            T("保留配对记录", "Keep pairing"), T("放弃配对", "Discard pairing"), false, danger: true);
                        if (await Dialogs.Show(box) == ContentDialogResult.Primary)
                        {
                            await LocalPresence();
                            AcceptState(await Rpc("discardPickup", new { account = attempt.Str("account"), device = attempt.Str("device") }));
                        }
                    })))));
        }
        panel.Children.Add(AccountOptions(firstAccount, !state.Bool("pickup") && attempt == null));
        return panel;
    }

    private Expander PairingFields(JsonNode attempt, bool deviceVisible = false)
    {
        var details = Stack();
        if (!deviceVisible) details.Children.Add(CodeField(T("新设备编号", "New device ID"), attempt.Str("device")));
        if (attempt.Str("fingerprint") is { Length: > 0 } fingerprint)
            details.Children.Add(CodeField(T("设备指纹", "Device fingerprint"), fingerprint));
        details.Children.Add(CodeField(T("账号编号", "Account ID"), attempt.Str("account")));
        return DetailSection(T("配对设备详情", "Pairing details"), "\uE8D7", details, "PairingFields");
    }

    private Border PairingReminder(JsonNode attempt, bool saved)
    {
        var account = attempt.Str("account");
        var device = attempt.Str("device");
        var dismiss = AccessButton(T("仅移除此提醒", "Dismiss reminder only"), async () =>
        {
            if (await Ask(T("移除此配对提醒？", "Dismiss this pairing reminder?"),
                Stack(CodeField(T("新设备编号", "New device ID"), device), Text(T("只移除提醒。已保存的身份和服务器上的设备登记都会保留。", "Saved identities and device registrations will stay in place."))),
                T("移除提醒", "Dismiss"), true))
                AcceptState(await Rpc("dismissPairing", new { account, device }));
        });
        dismiss.Style = Design(saved ? "ChirpSecurityAction" : "ChirpButton");
        var body = Stack();
        if (saved)
        {
            body.Children.Add(Line(Caption(T("配对完成", "Paired"),
                T("账号已保存，可在上方登录。", "Account saved. Sign in above.")), Illustration(Gull.Laptop, 44), dismiss));
            body.Children.Add(PairingFields(attempt));
        }
        else
        {
            body.Children.Add(Line(Caption(T("配对未完成", "Pairing incomplete"),
                T("先在原设备的「个人设备」中查找下方编号。如已登记，请先撤销。", "Look for this ID in My devices on the original device. If listed, revoke it first.")), Illustration(Gull.Laptop, 48)));
            body.Children.Add(CodeField(T("新设备编号", "New device ID"), device));
            body.Children.Add(PairingFields(attempt, deviceVisible: true));
            body.Children.Add(Line(Secondary(T("确认未登记或已撤销后，再移除本机提醒。移除提醒不会撤销设备。", "Once the device is no longer listed, dismiss this reminder to pair again.")), trailing: dismiss));
        }
        return Identify(new Border { Style = Design("ChirpCard"), Child = body }, "PairingReminder");
    }

    private StackPanel DeviceIdentity(JsonNode row)
    {
        var panel = DeviceFields(row);
        if (row.Str("trust") is "seen" or "verified" or "newDevice")
            panel.Children.Insert(0, Secondary(DeviceDescription(row)));
        var name = Heading(AccountTitle(row), 17);
        panel.Children.Insert(0, Line(row["platform"] == null ? name : WithActions(name, PlatformBadge(row), 200), Portrait(row, 44)));
        return panel;
    }
    private StackPanel DeviceFields(JsonNode row, bool includeFingerprint = true)
    {
        var panel = Stack(CodeField(T("账号编号", "Account ID"), row.Str("account")));
        var id = row.Str("device") == "" ? row.Str("id") : row.Str("device");
        if (id.Length != 0) panel.Children.Add(CodeField(T("设备编号", "Device ID"), id));
        if (includeFingerprint) panel.Children.Add(CodeField(T("设备指纹", "Device fingerprint"), row.Str("fingerprint")));
        if (row.Str("request").Length != 0) panel.Children.Add(CodeField(T("申请编号", "Request ID"), row.Str("request")));
        return panel;
    }
    private async Task<bool?> ConfirmLogin(JsonNode row)
    {
        var registering = row.Bool("pending") && row.Str("kind") == "register";
        var recovering = row.Bool("pending") && row.Str("kind") == "recover";
        var portrait = new Grid { Children = { Portrait(row, 76) } };
        if (registering)
        {
            var check = Glyph("\uE73E", 14);
            check.Style = Design("ChirpMintIcon");
            portrait.Children.Add(new Border { Style = Design("ChirpApprovalBadge"), Child = check, Margin = new Thickness(0, 0, -4, -2) });
        }
        var photo = new Viewbox { Child = portrait, HorizontalAlignment = HorizontalAlignment.Center };
        var name = Identify(NameHeading(AccountTitle(row), 23), "LoginDisplayName");
        var profile = Stack(name);
        profile.VerticalAlignment = VerticalAlignment.Center;
        profile.Spacing = 4;
        var server = Identify(Secondary((state?["site"]).Str("origin")), "LoginServer");
        var cover = ShoreHeading(Line(profile, photo), Coast.Sail, 94);
        var globe = Glyph("\uE774", 15);
        globe.Style = Design("ChirpQuietIcon");
        var panel = Stack(cover, Line(server, globe));
        if (registering || recovering)
        {
            var approved = Text(registering ? T("注册申请已批准", "Registration approved") :
                T("恢复申请已通过", "Recovery approved"), 14, "ChirpMintText");
            profile.Children.Add(Identify(approved, "ApplicationApproved"));
        }
        else if (row.Bool("pending") && row.Str("kind") == "pair")
            profile.Children.Add(Text(T("设备配对成功", "Device paired"), 14, "ChirpMintText"));

        var prior = state.Rows("accounts").FirstOrDefault(x => !x.Bool("pending") && x.Str("account") == row.Str("account"));
        var identifiers = Stack(CodeField(T("本次登录的设备指纹", "Device fingerprint for this sign-in"), row.Str("fingerprint")));
        var showAccount = row.Str("name") == "" && row.Str("account") != "";
        if (showAccount) identifiers.Children.Add(CodeField(T("账号编号", "Account ID"), row.Str("account")));
        if (row.Bool("pending") && prior != null)
        {
            panel.Children.Add(Advisory(T("将替换这台电脑上的登录身份", "Your saved sign-in will change"),
                T("登录成功后，这台电脑将改用新身份。", "This PC will use the new identity after sign-in.")));
            identifiers.Children.Add(CodeField(T("原设备指纹", "Previous device fingerprint"), prior.Str("fingerprint")));
        }
        panel.Children.Add(DetailSection(showAccount ? T("账号与设备详情", "Account and device details") : T("查看设备指纹", "Device fingerprints"), "\uE946", identifiers, "LoginFingerprints"));

        var label = Text(LaunchLabel, 15, "ChirpHeading");
        var restore = Identify(new ToggleSwitch
        {
            IsOn = LaunchLogin.DefaultFor(row), MinWidth = 0, OnContent = null, OffContent = null
        }, "AutoSignInNextTime");
        AutomationProperties.SetLabeledBy(restore, label);
        var option = Line(label, Illustration(Gull.Identity, 46), restore);
        panel.Children.Add(option);
        panel.Children.Add(Secondary(registering
            ? T("首次登录会激活这个账号。", "Signing in for the first time activates this account.")
            : OtherDeviceSignOut, 14));
        photo.Width = photo.Height = 62;
        panel.Spacing = 14;
        var box = Dialogs.Box(XamlRoot, "", panel,
            row.Bool("pending") ? T("稍后登录", "Sign in later") : T("取消", "Cancel"),
            registering ? T("激活并登录", "Activate and sign in") : T("登录", "Sign in"),
            defaultPrimary: false, minWidth: 432, compactPadding: true);
        AutomationProperties.SetName(box, T("登录确认", "Confirm sign-in"));
        return await Dialogs.Show(box) == ContentDialogResult.Primary ? restore.IsOn : null;
    }
    private async Task Login(JsonNode row)
    {
        if (await ConfirmLogin(row) is not bool autoSignIn) return;
        await LocalPresence();
        JsonNode? signedIn;
        try { signedIn = await Rpc("login", row.Selector(enabled: autoSignIn)); }
        catch (ProtocolException e) when (row.Bool("pending") && e.Message is "REGISTRATION_PENDING" or "REGISTRATION_REJECTED" or "APPLICATION_NOT_RECEIVED")
        {
            applicationReceipts.Forget(state.Str("scope"), row);
            RenderAccess();
            throw;
        }
        applicationReceipts.Forget(state.Str("scope"), row);
        AcceptState(signedIn);
    }
    private (string Keep, string Discard) PendingActionLabels(string kind) => kind is "register" or "recover"
        ? (T("保留记录", "Keep record"), T("删除本机记录", "Delete local record"))
        : (T("保留身份", "Keep identity"), T("删除暂存身份", "Delete local identity"));

    private Border DiscardRegistrationWarning()
    {
        var icon = Glyph("\uE7BA", 21);
        icon.Style = Design("ChirpRoseIcon");
        icon.VerticalAlignment = VerticalAlignment.Top;
        icon.Margin = new Thickness(0, 1, 0, 0);
        var message = Text(T("删除后，这次注册的备份将失效。", "Deleting this record invalidates the backup for this registration."), 15, "ChirpDanger");
        var warning = Stack(Identify(message, "DiscardRegistrationWarning"),
            Text(T("这台电脑会失去激活账号所需的密钥。服务器上的申请不会撤回。如需停止审批，请联系管理员。",
                "This PC will lose the key needed to activate the account. The server still has your request. Contact the administrator to stop the review.")));
        warning.Spacing = 7;
        return new Border { Style = Design("ChirpCaution"), Child = Line(warning, icon) };
    }
    private async Task DiscardApplication(JsonNode row)
    {
        string action = "";
        string title;
        StackPanel panel;
        var kind = row.Str("kind");
        if (kind == "register")
        {
            JsonNode? receipt;
            try { receipt = await Rpc("requestStatus", row.Selector()) ?? throw new IOException("REQUEST_FAILED"); }
            catch (ProtocolException e) when (e.Message == "APPLICATION_NOT_RECEIVED") { receipt = null; }
            if (receipt.Str("state") == "approved")
            {
                await ShowReceipt(receipt!, row);
                return;
            }
            if (receipt != null) RememberReceipt(receipt);
            title = T("删除本机的注册记录？", "Delete this local registration?");
            panel = Stack(Line(Heading(MemberName(row), 17), Portrait(row, 40)));
            if (receipt.Str("state") == "pending")
            {
                action = "discard-pending-registration";
                panel.Children.Add(DiscardRegistrationWarning());
            }
            else if (receipt.Str("state") == "rejected")
                panel.Children.Add(Text(T("这份申请已被拒绝。删除本机记录后可以重新申请。原备份已失效，请自行删除。",
                    "Your request was declined. You can apply again after deleting this local record. The previous backup is no longer valid. Delete it manually.")));
            else
                panel.Children.Add(Text(T("这会移除本机的申请和密钥，已保存的备份文件会保留。",
                    "This removes the request and key from this PC. Your backup files will remain.")));
        }
        else
        {
            title = kind == "recover" ? T("删除本机的恢复记录？", "Delete this local recovery record?") :
                T("删除暂存的登录身份？", "Delete this saved sign-in?");
            panel = Stack(Line(Heading(AccountTitle(row), 18), Portrait(row, 46)),
                Advisory(kind == "recover" ? T("之后无法再用这份申请登录", "You can’t use this request to sign in again") :
                    T("这台电脑会失去暂存的身份", "This PC will lose the paired identity"),
                    kind == "recover"
                        ? T("仅删除本机记录。服务器仍保留申请和设备登记。",
                            "Only the record on this PC will be deleted. The server keeps the request and device registration.")
                        : T("之后需要重新配对。服务器上的设备登记仍会保留。",
                            "You'll need to pair again. The device stays registered on the server."), danger: true),
                DetailSection(T("查看设备详情", "Device details"), "\uE946", DeviceFields(row), "DiscardDeviceDetails"));
        }
        var (keep, discard) = PendingActionLabels(kind);
        var box = Dialogs.Box(XamlRoot, title, panel, keep, discard, defaultPrimary: false, danger: true, compactPadding: kind == "recover");
        if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
        await LocalPresence();
        JsonNode? next;
        try { next = await Rpc("discardPending", row.Selector(action: action)); }
        catch (ProtocolException e) when (e.Message == "ACTIVATION_REQUIRED" && kind == "register")
        {
            // Approval may have won the race while the user was confirming.
            await CheckApplication(row);
            return;
        }
        applicationReceipts.Forget(state.Str("scope"), row);
        AcceptState(next);
    }
    private async Task CheckApplication(JsonNode row)
    {
        JsonNode receipt;
        try { receipt = await Rpc("requestStatus", row.Selector()) ?? throw new IOException("REQUEST_FAILED"); }
        catch (ProtocolException e) when (e.Message == "APPLICATION_NOT_RECEIVED")
        {
            applicationReceipts.Forget(state.Str("scope"), row);
            await SubmitMissingApplication(row);
            return;
        }
        catch (IOException e) when (e.Message == "REQUEST_FAILED" || e is ProtocolException { Transient: true })
        {
            throw new IOException("APPLICATION_QUERY_FAILED", e);
        }
        await ShowReceipt(receipt, row);
    }
    private async Task SubmitMissingApplication(JsonNode row)
    {
        var name = row.Str("name");
        if (row.Bool("correctable"))
        {
            var input = Identify(new TextBox { Header = T("新昵称", "New display name"), Text = name, MaxLength = 160 }, "CorrectRegistrationName");
            var panel = Stack(Text(T("服务器未接受原昵称。换一个昵称即可继续使用原来的离线备份。",
                "The server declined this name. Choose a new one to keep your existing backup.")), input);
            var box = Dialogs.Box(XamlRoot, T("修改昵称", "Edit name"), panel, T("取消", "Cancel"), T("重新提交", "Submit again"));
            box.IsPrimaryButtonEnabled = false;
            box.Opened += (_, _) => input.SelectAll();
            input.TextChanged += (_, _) => box.IsPrimaryButtonEnabled = input.Text.Trim() != name && DesktopText.ValidName(input.Text.Trim());
            if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
            var corrected = input.Text.Trim();
            if (corrected == name || !DesktopText.ValidName(corrected)) throw new IOException("INVALID_NAME");
            name = corrected;
        }
        else if (!await Ask(T("申请未送达", "Application not received"),
            Text(T($"服务器未收到「{AccountTitle(row)}」的申请。要用原来的资料补交吗？", $"The server didn't receive the request for {AccountTitle(row)}. Send the original details now?")),
            T("补交申请", "Send application"), preferCancel: true))
        {
            RenderAccess();
            return;
        }
        await LocalPresence();
        JsonNode? receipt;
        try { receipt = await Rpc("requestAgain", row.Selector(name)); }
        catch (ProtocolException e) when (e.Transient) { throw new IOException("APPLICATION_UNCONFIRMED", e); }
        finally { await ReloadAccess(); }
        if (receipt != null) await ShowReceipt(receipt);
    }
    private async Task ReloadAccess()
    {
        if (!Online && !closed && !locking && !stopped && !lockedByOS) AcceptState(await Rpc("state"));
    }
    private void RememberReceipt(JsonNode receipt)
    {
        applicationReceipts.Remember(state.Str("scope"), receipt);
        RenderAccess();
    }
    private Task ShowReceipt(JsonNode receipt, JsonNode? checkedRow = null)
    {
        RememberReceipt(receipt);
        if (checkedRow != null && ClockReady && receipt.Str("state") == "approved")
            return Login(checkedRow);
        if (receipt.Str("kind") == "register") return ShowRegistrationReceipt(receipt.Str("state"), checkedRow != null, receipt.Str("name"));
        var status = receipt.Str("state") switch
        {
            "approved" => T("恢复申请已通过，请登录。", "Recovery approved. Sign in to continue."),
            "rejected" => T("恢复申请已被拒绝。请在账号列表中选择「删除本机记录」。", "Recovery declined. Select “Delete local record” in the account list."),
            _ => T("请通过其他可信渠道，与管理员核对下方的申请编号和完整设备指纹。", "Check the request ID and full device fingerprint with the administrator using another trusted channel.")
        };
        return Read(T("恢复申请回执", "Recovery request"), Stack(
            Line(Heading(AccountTitle(receipt), 18), Portrait(receipt, 44),
                receipt.Str("state") == "pending" ? Pill(T("等待审批", "Awaiting approval"), Tone.Blue) : null),
            Text(status),
            CodeField(T("申请编号", "Request ID"), receipt.Str("request")),
            CodeField(T("设备指纹", "Device fingerprint"), receipt.Str("fingerprint")),
            DetailSection(T("完整账号编号", "Full account ID"), "\uE946",
                CodeField(T("本次恢复的账号", "Account to recover"), receipt.Str("account")), "ReceiptIDs")));
    }

    private async Task ShowRegistrationReceipt(string result, bool checkedStatus, string name)
    {
        var (title, detail, glyph, tone) = result switch
        {
            "approved" => (T("注册申请已批准", "Registration approved"),
                T("回到账号列表后，选择「激活并登录」。", "Select “Activate and sign in” in the account list."), "\uE930", Tone.Mint),
            "rejected" => (T("注册申请已被拒绝", "Registration declined"),
                T("如需重新申请，请先删除本机记录。", "To apply again, delete this local record in the account list first."), "\uE7BA", Tone.Rose),
            "pending" when checkedStatus => (T("注册申请正在审批中", "Awaiting approval"),
                T("通过后即可登录。你可以稍后再查看进度。", "You can sign in once approved. Check back later."), "\uE823", Tone.Blue),
            "pending" => (T("注册申请已提交", "Registration submitted"),
                T("等待管理员审批。稍后可在账号下点「查看进度」。", "Check your account for updates while the administrator reviews your request."), "\uE823", Tone.Blue),
            _ => throw new IOException("REQUEST_FAILED")
        };
        var halo = new Border
        {
            Style = Design(tone == Tone.Blue ? "ChirpPill" : $"Chirp{tone}Tile"),
            Width = 110, Height = 110, CornerRadius = new CornerRadius(55),
            HorizontalAlignment = HorizontalAlignment.Center
        };
        var gull = Illustration(result == "approved" ? Gull.Key : Gull.Mail, 150);
        // Trim the transparent space above and below the bird in the square atlas.
        gull.Margin = new Thickness(0, -16, 0, -12);
        var art = new Viewbox
        {
            Child = new Grid { Children = { halo, gull } },
            HorizontalAlignment = HorizontalAlignment.Center, MaxWidth = 150
        };
        var icon = Glyph(glyph, 21);
        icon.Style = Design(tone == Tone.Blue ? "ChirpToolIcon" : $"Chirp{tone}Icon");
        var heading = Identify(Heading(title, 21), "RegistrationStatus");
        var hint = Secondary(detail, 15);
        heading.TextAlignment = hint.TextAlignment = TextAlignment.Center;
        // Read the result and its next step together even when the text wraps.
        AutomationProperties.SetName(heading, T($"{title}，{detail}", $"{title}. {detail}"));
        AutomationProperties.SetAccessibilityView(hint, AccessibilityView.Raw);
        var row = Line(heading, icon);
        row.ColumnSpacing = 8;
        row.HorizontalAlignment = HorizontalAlignment.Center;
        var content = Stack(art, row);
        if (!string.IsNullOrEmpty(name))
        {
            var account = NameHeading(name, 16);
            account.TextAlignment = TextAlignment.Center;
            content.Children.Add(account);
        }
        content.Children.Add(hint);
        content.Spacing = 8;
        content.MaxWidth = 320;
        var close = result == "approved" ? T("返回账号选择", "Back to accounts") : T("知道了", "OK");
        var box = Dialogs.Box(XamlRoot, "", content, close, minWidth: 320,
            fitContent: height => art.MaxHeight = Math.Max(48, height - 96 * systemUI.TextScaleFactor));
        box.CenterCloseButton = true;
        box.CloseButtonStyle = Design("ChirpDialogPrimary");
        AutomationProperties.SetName(box, T("注册申请", "Registration"));
        box.Opened += (_, _) => Reveal(art);
        await Dialogs.Show(box);
    }
}
