using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Chirp;

public sealed partial class MainPage
{
    private void ResetLocalizedViews()
    {
        DropStage();
        DropChatView();
        lobbyPage = peoplePage = adminPage = null;
        adminRosters.Clear();
        roomList = contacts = adminList = null;
        adminQuery = null;
        roomCount = contactCount = null;
        roomDetail = summaryHost = devicesHost = null;
        roomColumns = null;
        roomPanes = null;
        lobbyNavigation?.CallHost.Children.Remove(ReturnCall);
        lobbyNavigation = null;
        roomRows.Reset();
        noRooms = null;
        roomDetailStamp = roomDetailId = "";
        adminCategory = contactCategory = null;
        accountPage = null;
        lobbySignature = contactsKey = profileStamp = "";
        if (pendingCallback != "") LinkNotice.IsOpen = false;
    }
    private void ClearSessionViews()
    {
        deviceRequest++;
        deviceLoadFailed = false;
        adminRefresh++;
        adminLoading = adminLoadFailed = adminWriting = false;
        expandedAdminRows.Clear();
        personalDevices = administration = null;
        selectedRoom = "";
        roomUnread = 0;
        validDirectoryUntil = 0;
        if (joining != null) { joining.Cancelled = true; joining.Revoke(); }
        joining = null;
        EntryNotice.IsOpen = false;
        EntryNotice.ActionButton = null;
        EntryNotice.Message = "";
        LinkNotice.ActionButton = null;
        LinkNotice.IsOpen = false;
    }

    private void ApplySettingsAppearance()
    {
        if (closed || stopped || locking || lockedByOS) return;
        ApplyAppearance(SiteCodeEditor?.Text ?? "");
        ResumeCallback();
    }

    private string SystemSettingsTitle => T("系统设置", "System settings");
    private string SettingsSignOutHint => call == null ? T("稍后可从首页重新登录", "Return to sign in later") :
        T("同时离开当前房间", "Also leave this room");
    private string TrayLabel => T("关闭窗口时收起到托盘", "Minimize to tray on close");
    private string HelloAction => state.Bool("hello") ?
        T("关闭 Windows Hello 登录保护", "Disable Windows Hello") : T("启用 Windows Hello 登录保护", "Enable Windows Hello");

    private (ComboBox Language, ComboBox Theme, ToggleSwitch Tray) AppearanceControls(DispatcherQueueHandler translate, ContentDialog? dialog = null)
    {
        var language = Choice(T("显示语言", "Language"), [T("跟随系统", "System"), "简体中文", "English"], DesktopStorage.GetInt("language", 0));
        var theme = Choice(T("主题", "Theme"), [T("跟随系统", "System"), T("浅色", "Light"), T("深色", "Dark")], DesktopStorage.GetInt("theme", 0));
        var tray = Switch(TrayLabel, KeepInTray);
        Identify(language, "LanguageChoice");
        Identify(theme, "ThemeChoice");
        Identify(tray, "CloseToTray");
        tray.Header = null;
        tray.Toggled += (_, _) => DesktopStorage.Set("tray", tray.IsOn ? 1 : 0);
        void Changed(object sender, SelectionChangedEventArgs args)
        {
            if (theme.SelectedIndex < 0 || language.SelectedIndex < 0) return;
            if (theme.SelectedIndex == DesktopStorage.GetInt("theme", 0) && language.SelectedIndex == DesktopStorage.GetInt("language", 0)) return;
            bool languageChanged = language.SelectedIndex != DesktopStorage.GetInt("language", 0);
            DesktopStorage.Set("theme", theme.SelectedIndex);
            DesktopStorage.Set("language", language.SelectedIndex);
            if (languageChanged) DispatcherQueue.TryEnqueue(translate);
            else
            {
                ApplyTheme();
                if (dialog != null && XamlRoot.Content is FrameworkElement root) dialog.RequestedTheme = root.RequestedTheme;
            }
        }
        language.SelectionChanged += Changed;
        theme.SelectionChanged += Changed;
        return (language, theme, tray);
    }

    private static readonly Version AppVersion = typeof(App).Assembly.GetName().Version!;
    private readonly CancellationTokenSource stopUpdates = new();
    private static string DisplayVersion(Version version) => $"{version.ToString(3)} ({version.Revision})";
    private sealed record ReleaseResult(Version? Latest);

    private void TranslateRelease(InfoBar? bar)
    {
        if (bar is { IsOpen: true, Tag: ReleaseResult result }) ShowRelease(bar, result.Latest);
    }

    private void ShowRelease(InfoBar bar, Version? latest)
    {
        bar.ActionButton = null;
        if (latest == null)
        {
            bar.Severity = InfoBarSeverity.Warning;
            bar.Message = T("无法检查更新，请稍后重试。", "Couldn’t check for updates. Try again later.");
        }
        else if (latest <= AppVersion)
        {
            bar.Severity = InfoBarSeverity.Success;
            bar.Message = T("Chirp 已是最新版本。", "Chirp is up to date.");
        }
        else
        {
            var version = DisplayVersion(latest);
            bar.Severity = InfoBarSeverity.Informational;
            bar.Message = T($"Chirp {version} 已发布。\n请下载 Windows 版并覆盖安装。",
                $"Chirp {version} is available.\nRun the Windows installer to update.");
            var link = new HyperlinkButton
            {
                Content = T("前往下载页", "Open download page"),
                NavigateUri = new Uri(ReleaseChecker.DownloadPage)
            };
            ToolTipService.SetToolTip(link, ReleaseChecker.DownloadPage);
            bar.ActionButton = Identify(link, "OpenDownloadPage");
        }
        bar.Tag = new ReleaseResult(latest);
        bar.IsOpen = true;
    }

    private async Task CheckForUpdates(Button? source = null)
    {
        bool automatic = source == null;
        var dialog = automatic ? null : Dialogs.NoticeFor(XamlRoot);
        var latest = await ReleaseChecker.Windows.CheckAsync(automatic, stopUpdates.Token);
        if (closed || stopped) return;
        if (source == null)
        {
            if (latest == null) protocol?.Notify("logs", new { action = "automaticUpdateCheckFailed" });
            else if (latest > AppVersion) ShowRelease(UpdateNotice, latest);
            return;
        }
        // Don't send a late manual result to a different page or dialog.
        if (!source.IsLoaded || dialog != Dialogs.NoticeFor(XamlRoot)) return;
        if (dialog != null) UpdateNotice.IsOpen = false;
        ShowRelease(dialog ?? UpdateNotice, latest);
    }

    private FrameworkElement AboutChirpSection(bool inDialog = false)
    {
        var heading = Identify(Heading(T("关于 Chirp", "About Chirp"), inDialog ? 15 : 17), "AboutTitle");
        var caption = T("Chirp 版本", "Chirp version");
        var label = Identify(inDialog ? Secondary(caption) : Text(caption), "VersionLabel");
        var number = Identify(Secondary(DisplayVersion(AppVersion)), "AppVersion");
        number.IsTextSelectionEnabled = true;
        var checkLabel = T("检查更新", "Check for updates");
        var check = new Button
        {
            Style = Design("ChirpSecurityAction"), Content = checkLabel,
            MinHeight = 32, Padding = new Thickness(8, 3, 8, 3)
        };
        Identify(check, "CheckForUpdates");
        check.Click += async (_, _) =>
        {
            if (!check.IsEnabled) return;
            check.MinWidth = check.ActualWidth;
            check.IsEnabled = false;
            check.Content = T("检查中…", "Checking…");
            try { await Run(() => CheckForUpdates(check), progress: false); }
            finally
            {
                check.Content = checkLabel;
                check.MinWidth = 0;
                check.IsEnabled = true;
            }
        };

        HyperlinkButton Link(string address, string name, TextBlock text, FrameworkElement? leading)
        {
            var arrow = Glyph("\uE8A7", 12);
            arrow.Style = Design(inDialog ? "ChirpToolIcon" : "ChirpQuietIcon");
            var row = Line(text, leading, arrow);
            if (inDialog)
            {
                text.Style = Design("ChirpAccent");
                text.FontWeight = Microsoft.UI.Text.FontWeights.Normal;
                row.ColumnSpacing = 6;
            }
            var link = new HyperlinkButton
            {
                NavigateUri = new Uri(address), Content = row, MinHeight = 32, Padding = new Thickness(0, 0, 10, 0),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch
            };
            AutomationProperties.SetName(link, name);
            ToolTipService.SetToolTip(link, address);
            return link;
        }
        const string repository = "https://github.com/YouZiFeiLe/Chirp";
        var projectLabel = Identify(Text(T("项目地址", "Project link")), "ProjectLabel");
        var project = Link(repository, T("在 GitHub 上查看 Chirp", "View Chirp on GitHub"), projectLabel,
            inDialog ? null : new Grid { Width = SettingArtSize, Children = { GitHubMark() } });
        var privacyLabel = T("隐私政策与联系方式", "Privacy policy and contact");
        var privacy = Link(repository + "/blob/main/PRIVACY.md", privacyLabel, Text(privacyLabel),
            inDialog ? null : Illustration(Gull.Privacy, SettingArtSize));
        Identify(project, "ProjectRepository");
        Identify(privacy, "PrivacyPolicy");

        // The sign-in dialog already has a title and a command bar. Keep the
        // two external links on one wrapping line and leave the settings in focus.
        if (inDialog)
        {
            var version = WithActions(heading, Row(label, number), 280);
            version.VerticalAlignment = VerticalAlignment.Center;
            var footer = Stack(WithActions(version, check, 432), Row(project, privacy));
            footer.Spacing = 2;
            return footer;
        }
        var icon = new Image
        {
            Source = new BitmapImage(new Uri("ms-appx:///Assets/App.png")),
            Width = 38, Height = 38
        };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        var details = Stack(label, number);
        details.Spacing = 2;
        details.VerticalAlignment = VerticalAlignment.Center;
        var versionRow = WithActions(Line(details, new Grid { Width = SettingArtSize, Height = SettingArtSize, Children = { icon } }), check, 320);
        check.Unloaded += (_, _) =>
        {
            if (UpdateNotice.ActionButton == null) UpdateNotice.IsOpen = false;
        };
        return SettingsGroup(heading, versionRow, project, privacy);
    }

    private static Grid SettingLabel(FrameworkElement icon, string label, string hint = "")
    {
        var text = Stack(Text(label));
        text.Spacing = 2;
        text.VerticalAlignment = VerticalAlignment.Center;
        if (hint.Length != 0) text.Children.Add(Secondary(hint));
        var title = Line(text, icon);
        title.VerticalAlignment = VerticalAlignment.Center;
        return title;
    }

    private static Grid SettingChoice(FrameworkElement icon, ComboBox choice)
    {
        var label = (string)choice.Header;
        choice.Header = null;
        AutomationProperties.SetName(choice, label);
        choice.MinWidth = 156;
        choice.VerticalAlignment = VerticalAlignment.Center;
        return WithActions(SettingLabel(icon, label), choice, 284);
    }

    private Button SignOutButton(bool subtle = false)
    {
        var title = T("退出登录", "Sign out");
        var button = subtle ? QuietButton(title, ConfirmLogout) : ActionButton(title, ConfirmLogout);
        var glyph = new PathIcon { Data = (Microsoft.UI.Xaml.Media.Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(
            typeof(Microsoft.UI.Xaml.Media.Geometry),
            "M1 1H10V2.7H2.7V17.3H10V19H1Z M7 9.1H15.9L12.5 5.7L13.8 4.4L19.4 10L13.8 15.6L12.5 14.3L15.9 10.9H7Z"),
            Width = 16, Height = 16 };
        var content = Line((FrameworkElement)button.Content, glyph);
        content.ColumnSpacing = 8;
        button.Content = content;
        return button;
    }

    private Grid ProtectionSetting(FrameworkElement icon, Func<Task> change, Func<Task> lockNow, string hint = "")
    {
        var enabled = state.Bool("hello");
        var hello = Identify(ActionButton(enabled ? T("关闭保护", "Disable") : T("启用", "Enable"), change), "HelloProtection");
        Label(hello, HelloAction);
        hello.MinWidth = 94;
        var title = T("Windows Hello 登录保护", "Windows Hello");
        if (hint.Length == 0) hint = T("保护本机保存的所有 Chirp 账号", "Protect all Chirp accounts saved here");
        if (!enabled) return Line(SettingLabel(icon, title, hint), trailing: hello);
        var lockButton = Identify(ActionButton(T("立即锁定", "Lock now"), lockNow, true, "\uE72E"), "LockNow");
        var detail = SettingLabel(icon, title, hint);
        var header = Line(detail, trailing: Pill(T("已启用", "Enabled"), Tone.Mint));
        var actions = Row(hello, lockButton);
        actions.HorizontalAlignment = HorizontalAlignment.Right;
        var panel = Stack(header, actions);
        panel.Spacing = 6;
        return new Grid { Children = { panel } };
    }

    private Grid WelcomeTools(Func<Task> diagnostics, Func<Task> licenses)
    {
        Button EntryButton(string label, Gull pose, Func<Task> action)
        {
            var button = ActionButton(label, action);
            var row = Line((FrameworkElement)button.Content, Illustration(pose, 42), Glyph("\uE76C", 12));
            row.ColumnSpacing = 8;
            button.Content = row;
            button.HorizontalAlignment = HorizontalAlignment.Stretch;
            button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
            button.Padding = new Thickness(8, 3, 12, 3);
            return button;
        }
        var logs = Identify(EntryButton(T("日志管理", "Diagnostics"), Gull.Journal, diagnostics), "Diagnostics");
        var notices = Identify(EntryButton(T("许可声明", "Licenses"), Gull.License, licenses), "Licenses");
        var tools = Line(logs, trailing: notices);
        tools.ColumnDefinitions[1].Width = new GridLength(1, GridUnitType.Star);
        return tools;
    }

    private async Task WelcomeOptions()
    {
        if (accessBusy || lockedByOS || stopped || state == null || Online) return;
        DisarmLaunch();
        int owner = sessionNumber;
        int language = DesktopStorage.GetInt("language", 0), theme = DesktopStorage.GetInt("theme", 0);
        Func<Task>? selected = null;
        var choices = Stack();
        choices.Spacing = 9;
        var box = Dialogs.Box(XamlRoot, T("设置", "Settings"), choices, T("完成", "Done"), minWidth: 458,
            compactPadding: true);
        box.Resources["ContentDialogPadding"] = new Thickness(20, 16, 20, 16);
        box.Resources["ContentDialogTitleMargin"] = new Thickness(0, 0, 0, 8);
        box.CloseButtonStyle = Design("ChirpDialogPrimary");
        Task Pick(Func<Task> command)
        {
            selected = command;
            box.Hide();
            return Task.CompletedTask;
        }
        void TranslateDialog()
        {
            if (!box.IsLoaded || owner != sessionNumber || !CanShowDialog || Online) return;
            language = DesktopStorage.GetInt("language", 0);
            ApplySettingsAppearance();
            box.Language = Language;
            box.Title = T("设置", "Settings");
            box.CloseButtonText = T("完成", "Done");
            TranslateRelease(Dialogs.NoticeFor(XamlRoot));
            choices.Children.Clear();
            Populate();
            (Microsoft.UI.Xaml.Input.FocusManager.FindFirstFocusableElement(choices) as Control)?.Focus(FocusState.Keyboard);
        }
        void Populate()
        {
            var (languages, themes, tray) = AppearanceControls(TranslateDialog, box);
            static Canvas Art(Gull pose) => Illustration(pose, 44);
            var general = Stack(SettingChoice(Art(Gull.Language), languages), SettingChoice(Art(Gull.Palette), themes),
                SettingSwitch(Art(Gull.Laptop), TrayLabel, "", tray));
            general.Spacing = 4;
            choices.Children.Add(general);

            var accounts = Stack();
            accounts.Spacing = 4;
            if (!state.Bool("locked") && !state.Bool("corrupt") && !state.Bool("reconnecting") && !state.Bool("expired"))
                accounts.Children.Add(ProtectionSetting(Art(Gull.Key), () => Pick(ToggleProtection), () => Pick(() => EndSession("lock"))));
            if (CanEraseAccounts)
            {
                var erase = Identify(DestructiveButton(T("清空本机所有账号", "Clear all local accounts"), () => Pick(EraseAll), "\uE74D"), "EraseLocal");
                if (accounts.Children.Count > 0) accounts.Children.Add(Rule());
                accounts.Children.Add(Line(SettingLabel(Art(Gull.Identity), T("本机账号", "Local accounts")), trailing: erase));
            }
            if (accounts.Children.Count != 0)
            {
                choices.Children.Add(Rule());
                choices.Children.Add(accounts);
            }
            choices.Children.Add(Rule());
            choices.Children.Add(WelcomeTools(() => Pick(Diagnostics), () => Pick(Licenses)));
            choices.Children.Add(Rule());
            choices.Children.Add(AboutChirpSection(inDialog: true));
        }
        Populate();
        await Dialogs.Show(box);
        RequireSession(owner);
        if (language != DesktopStorage.GetInt("language", 0) || theme != DesktopStorage.GetInt("theme", 0))
            ApplySettingsAppearance();
        if (selected != null) await AtAccess(selected);
    }

    private const double SettingArtSize = 48;

    private static Grid SettingSwitch(FrameworkElement icon, string label, string hint, ToggleSwitch toggle)
    {
        toggle.Header = null;
        toggle.MinWidth = 0;
        AutomationProperties.SetHelpText(toggle, hint);
        return Line(SettingLabel(icon, label, hint), trailing: toggle);
    }

    private Button SettingLink(FrameworkElement icon, string label, Func<Task> open, string hint = "")
    {
        var button = QuietButton(label, open);
        button.HorizontalAlignment = button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        button.Content = Line(SettingLabel(icon, label, hint), trailing: Glyph("\uE76C", 12));
        if (hint.Length != 0) AutomationProperties.SetHelpText(button, hint);
        return button;
    }

    private static Border SettingsGroup(TextBlock heading, params FrameworkElement[] rows)
    {
        heading.Margin = new Thickness(12, 0, 12, 4);
        var group = Stack(heading);
        group.Spacing = 0;
        foreach (var row in rows)
        {
            row.MinHeight = 58;
            if (row is Grid grid) grid.Padding = new Thickness(12, 4, 12, 4);
            if (row is ButtonBase button) button.Padding = new Thickness(11, 3, 11, 3);
            group.Children.Add(row);
        }
        return new Border { Style = Design("ChirpCard"), Padding = new Thickness(8, 14, 8, 8), Child = group };
    }

    private static Grid SettingsPair(FrameworkElement first, FrameworkElement second)
    {
        var pair = Line(first, trailing: second);
        pair.ColumnDefinitions[1].Width = new GridLength(1, GridUnitType.Star);
        pair.ColumnSpacing = 16;
        return pair;
    }

    private ScrollViewer SettingsView()
    {
        var (language, theme, tray) = AppearanceControls(ApplySettingsAppearance);
        static Canvas Art(Gull pose) => Illustration(pose, SettingArtSize);
        var general = SettingsGroup(Heading(T("常规", "General"), 17),
            SettingChoice(Art(Gull.Language), language),
            SettingChoice(Art(Gull.Palette), theme),
            Identify(SettingLink(Art(Gull.Microphone), T("声音与麦克风", "Sound and microphone"), AudioOptions,
                T("切换设备、试听麦克风、调整提示音", "Choose devices, test your mic and adjust alerts")), "OpenAudio"));

        var signIn = SettingsGroup(Heading(T("窗口与登录", "Window and sign-in"), 17),
            SettingSwitch(Art(Gull.Laptop), TrayLabel,
                T("通话继续，麦克风状态不变", "Stay in the call with your mic unchanged"), tray),
            SettingSwitch(Art(Gull.Identity), LaunchLabel,
                T("账号已在其他设备登录时跳过", "Skip if signed in on another device"), LaunchOption()),
            ProtectionSetting(Art(Gull.Key), ToggleProtection, () => EndSession("lock"), state.Bool("hello")
                ? T("退出登录或锁屏时锁定本机所有账号", "Lock all saved accounts on sign-out or screen lock")
                : T("为本机所有账号增加身份验证", "Require verification for all saved accounts")));

        var tools = SettingsGroup(Heading(T("存储与支持", "Storage and support"), 17),
            Identify(SettingLink(Art(Gull.Folder), T("附件缓存", "Attachment cache"), CacheOptions,
                Entry == "" ? T("暂无缓存，离开房间时自动清除", "Empty · Cleared on leaving a room") : T("离开房间时自动清除", "Cleared on leaving the room")), "SettingsCache"),
            Identify(SettingLink(Art(Gull.Journal), T("日志管理", "Diagnostics"), Diagnostics,
                T("记录、导出或清除本机日志", "Record, export or clear logs")), "Diagnostics"),
            Identify(SettingLink(Art(Gull.License), T("许可声明", "Licenses"), Licenses), "Licenses"));

        var signOutTitle = T("退出登录", "Sign out");
        var signOut = Identify(SignOutButton(), "SettingsSignOut");
        signOut.HorizontalAlignment = HorizontalAlignment.Right;
        var footer = Line(Caption(signOutTitle, SettingsSignOutHint), Art(Gull.SignOut), signOut);
        var delete = DeleteAccountRow("SettingsDeleteAccount");
        footer.VerticalAlignment = delete.VerticalAlignment = VerticalAlignment.Center;
        footer.Padding = delete.Padding = new Thickness(20, 0, 20, 0);
        var account = new Border
        {
            Style = Design("ChirpCard"), Padding = new Thickness(0, 12, 0, 12),
            Child = SettingsPair(footer, delete)
        };
        return Article(Heading(SystemSettingsTitle, 28), SettingsPair(general, signIn),
            SettingsPair(tools, AboutChirpSection()), account);
    }
    private async Task Diagnostics()
    {
        protocol?.Notify("logs", new { action = "logSettings" });
        var owner = sessionNumber;
        var info = await Rpc("logs", new { action = "get" });
        var toggle = Identify(Switch(T("记录客户端日志", "Record client logs"), info.Bool("enabled")), "LogRecording");
        var title = T("日志管理", "Diagnostics");
        var note = Secondary(T("记录本机所有账号的操作、结果与耗时，不含消息、声音或密钥。\n仅保留最近 24 小时。关闭后已有记录仍会按期清理。",
            "Keeps 24 hours of activity, results and timings for all local accounts. No messages, audio or keys. Old entries still expire when logging is off."));
        toggle.Header = null;
        var export = T("导出到文件夹", "Export to folder");
        var clearLabel = T("清除日志", "Clear logs");
        var clear = Identify(new Button { Content = clearLabel, Style = Design("ChirpDestructiveButton") }, "ClearLogs");
        var heading = Line(Heading(T("记录客户端日志", "Record client logs"), 16), Illustration(Gull.Journal, 54), toggle);
        var options = Stack(heading, note, Rule(),
            Line(Caption(T("清理本机日志", "Clear local logs"), T("影响本机所有账号，已导出的文件会保留。",
                "All local accounts. Exported files are kept."), 15), trailing: clear),
            Advisory(T("导出的日志没有加密", "Exports aren’t encrypted"),
                T("时间和操作记录可能透露你的身份，请只私下分享必要的记录。", "Activity and timestamps can identify you. Share only what’s needed, in private.")));
        var confirm = Line(Caption(T("将清除本机所有账号的日志", "Clear logs for all accounts on this PC"),
            T("已导出的文件和日志开关不受影响。", "Exported files and the logging setting are unchanged.")), Illustration(Gull.Journal, 56));
        confirm.Visibility = Visibility.Collapsed;
        var box = Dialogs.Box(XamlRoot, title, new Grid { Children = { options, confirm } }, T("完成", "Done"), export, false);
        bool clearing = false;
        void ReviewClear(bool review)
        {
            clearing = review;
            options.Visibility = Visible(!review);
            confirm.Visibility = Visible(review);
            box.Title = review ? T("清除本机日志？", "Clear local logs?") : title;
            box.CloseButtonText = review ? T("取消", "Cancel") : T("完成", "Done");
            box.PrimaryButtonText = review ? clearLabel : export;
            box.PrimaryButtonStyle = Design(review ? "ChirpDialogDestructive" : "ChirpDialogPrimary");
            if (!review) clear.Focus(FocusState.Programmatic);
        }
        clear.Click += (_, _) => ReviewClear(true);
        box.CloseButtonClick += (_, args) =>
        {
            if (!clearing) return;
            args.Cancel = true;
            ReviewClear(false);
        };
        bool busy = false;
        toggle.Toggled += async (_, _) =>
        {
            if (busy) return;
            busy = true;
            toggle.IsEnabled = box.IsPrimaryButtonEnabled = clear.IsEnabled = false;
            try
            {
                await Run(async () => info = await Rpc("logs", new { action = "set", enabled = toggle.IsOn }));
                toggle.IsOn = info.Bool("enabled");
            }
            finally
            {
                toggle.IsEnabled = box.IsPrimaryButtonEnabled = clear.IsEnabled = true;
                busy = false;
            }
        };
        var result = await Dialogs.Show(box);
        RequireSession(owner);
        if (result != ContentDialogResult.Primary) return;
        if (!clearing)
        {
            if (await Dialogs.Folder(Owner) is not { } path) return;
            RequireSession(owner);
            var exported = await Rpc("logs", new { action = "export", path });
            Notice(T($"已导出 {exported.Str("name")}", $"Exported {exported.Str("name")}"), InfoBarSeverity.Success);
        }
        else
        {
            await Rpc("logs", new { action = "clear" });
            Notice(T("已清除日志", "Logs cleared"), InfoBarSeverity.Success);
        }
    }
    private async Task Licenses()
    {
        var owner = sessionNumber;
        string[] names = ["Rust", "Go", "DotNet", "RNNoise"];
        var chooser = Choice(T("组件", "Components"), ["Rust · OpenMLS", "Go · LiveKit", ".NET · WinUI", "RNNoise"], 0);
        var query = Identify(SearchBox(T("筛选含有关键词的页面", "Filter pages by keyword"), T("搜索当前组件的许可", "Search licenses in this component")), "LicenseSearch");
        var text = Mono("");
        text.LineHeight = 21;
        text.VerticalAlignment = VerticalAlignment.Top;
        var reader = Scroll(text);
        reader.IsTabStop = true;
        AutomationProperties.SetName(reader, T("许可原文", "License text"));
        var previous = Identify(new Button { Content = T("上一页", "Previous"), Style = Design("ChirpButton") }, "LicensePrevious");
        var next = Identify(new Button { Content = T("下一页", "Next"), Style = Design("ChirpButton") }, "LicenseNext");
        var count = Text("", 14, "ChirpAccent");
        count.HorizontalAlignment = HorizontalAlignment.Center;
        var panel = Stack(Line(chooser, Illustration(Gull.License, 60)), SearchField(query), Line(count, previous, next), Inset(reader));
        int index = 0, ticket = 0;
        var pages = new List<string>();
        int[] matches = [];
        void Display()
        {
            previous.IsEnabled = index > 0;
            next.IsEnabled = index + 1 < matches.Length;
            reader.ChangeView(null, 0, null, true);
            text.Inlines.Clear();
            if (matches.Length == 0)
            {
                count.Text = T("没有匹配的页面", "No matching pages");
                text.Inlines.Add(new Run { Text = T("换个关键词，或清空搜索以查看全部页面。", "Try another term or clear the search to view every page.") });
                return;
            }
            var page = matches[index];
            count.Text = matches.Length == pages.Count ? T($"第 {page + 1} / {pages.Count} 页", $"Page {page + 1} of {pages.Count}") :
                T($"第 {page + 1} 页 · 匹配 {index + 1}/{matches.Length}", $"Page {page + 1} · Result {index + 1}/{matches.Length}");
            // Preserve the notices and their original line endings.
            var value = pages[page];
            var term = query.Text.Trim();
            int start = 0;
            while (start < value.Length)
            {
                int end = value.IndexOf('\n', start);
                end = end < 0 ? value.Length : end + 1;
                var line = value[start..end];
                var run = new Run { Text = line };
                if (start == 0 || line.Contains(" — ") || line.Contains(" © ") ||
                    term.Length > 0 && line.Contains(term, StringComparison.OrdinalIgnoreCase))
                    run.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
                text.Inlines.Add(run);
                start = end;
            }
        }
        void Filter()
        {
            var term = query.Text.Trim();
            matches = Enumerable.Range(0, pages.Count).Where(i => pages[i].Contains(term, StringComparison.OrdinalIgnoreCase)).ToArray();
            index = 0;
            Display();
        }
        async Task Load()
        {
            if (chooser.SelectedIndex < 0) return;
            int version = ++ticket;
            var path = Path.Combine(AppContext.BaseDirectory, "Licenses", names[chooser.SelectedIndex] + ".txt");
            var all = await File.ReadAllTextAsync(path);
            RequireSession(owner);
            if (version != ticket) return;
            pages.Clear();
            for (int start = 0; start < all.Length;)
            {
                int end = Math.Min(start + 3200, all.Length);
                if (end < all.Length)
                {
                    int newline = all.LastIndexOf('\n', end - 1, end - start);
                    if (newline >= start) end = newline + 1;
                    else if (char.IsHighSurrogate(all[end - 1])) end--;
                }
                pages.Add(all[start..end]);
                start = end;
            }
            Filter();
        }
        query.TextChanged += (_, _) => Filter();
        previous.Click += (_, _) => { if (index > 0) index--; Display(); };
        next.Click += (_, _) => { if (index + 1 < pages.Count) index++; Display(); };
        chooser.SelectionChanged += async (_, _) => await Run(Load);
        await Load();
        var box = Dialogs.Box(XamlRoot, T("开源许可", "Open source licenses"), panel, T("关闭", "Close"),
            minWidth: 486, compactPadding: true, fitContent: height => reader.Height = Math.Clamp(height - 235, 180, 445));
        await Dialogs.Show(box);
    }
}
