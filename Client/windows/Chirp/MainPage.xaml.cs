using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage : Page
{
    private static string Storage => DesktopStorage.Root;
    private static AudioService audio => App.Audio;
    private static ProtocolClient? protocol => App.Protocol;
    internal MainWindow Owner { get; init; } = null!;
    internal void PreferencesUnavailable() => Notice(T("偏好设置无法写入，仅本次有效。", "Preferences could not be saved. Changes apply for this session only."), InfoBarSeverity.Warning);
    private static long UnixNow => DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    private CultureInfo DisplayCulture => CultureInfo.GetCultureInfo(english ? "en-US" : "zh-CN");
    private string LocalTime(long seconds) => seconds is > 0 and <= 253402300799 ?
        DateTimeOffset.FromUnixTimeSeconds(seconds).ToLocalTime().ToString("g", DisplayCulture) : "—";
    private string T(string zh, string en) => english ? en : zh;
    internal string TrayOpenLabel => T("打开 Chirp", "Open Chirp");
    internal string TrayExitLabel => T("退出 Chirp", "Exit Chirp");
    internal string TrayRoomEntry => Online && !prompting ? Entry : "";
    internal bool TrayWaiting => !call.Bool("formal");
    private string CallMicStatus => MicLive ? (audio.Listen ? T("麦克风开启", "Mic on") :
        T("开麦中，未收听", "Mic on, not listening")) :
        CanMute ? MicPendingText.TrimStart(' ', '·') : T("已静音", "Mic muted");
    internal string TrayRoomLabel => TrayWaiting ? T("查看入房进度", "Check join progress") :
        T("返回通话", "Return to call") + " · " + CallMicStatus;
    internal void ReturnFromTray(string entry)
    {
        if (entry != "" && entry == TrayRoomEntry && Dialogs.NoticeFor(XamlRoot) == null)
            Navigate("stage");
    }
    internal string TrayStatus => "Chirp" + (!Online || call == null ? "" :
        MicLive && !audio.Listen ? T(" · 麦克风已开，未收听", " · Mic on, not listening") :
        CanMute && !MicLive ? MicPendingText : "");
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(1) };
    private JsonNode? state, me, lobby, directory, call;
    private string section = "", pendingCallback = "";
    private bool english, loaded, locking, lockedByOS, stopped, statusBusy;
    private volatile bool closed;
    private int sessionNumber, workingCount;
    private readonly SessionOrder order = new();
    private long nextRefresh;
    internal bool CanShowDialog => !closed && !stopped && !locking && !lockedByOS && !prompting && Owner.AppWindow.IsVisible;
    private bool Online => me != null && !closed && !locking && !lockedByOS;
    private string Entry => call.Str("entry");
    private string Group => call.Str("group");
    private string CurrentUser => me.Str("account");
    private readonly TextBlock ReturnLabel = new() { FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly TextBlock ReturnNote = new()
    {
        FontSize = 12, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis
    };
    private readonly Button ReturnCall;

    public MainPage()
    {
        InitializeComponent();
        var shortcut = Stack(ReturnLabel, ReturnNote);
        shortcut.Spacing = 2;
        ReturnCall = Identify(new Button
        {
            Content = Line(shortcut, Glyph("\uE717", 18)), Visibility = Visibility.Collapsed,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            MinHeight = 42, HorizontalAlignment = HorizontalAlignment.Stretch, CornerRadius = new CornerRadius(10),
            Margin = new Thickness(6, 4, 6, 8), Padding = new Thickness(12, 8, 12, 8),
            Style = Design("AccentButtonStyle")
        }, "ReturnCall");
        ReturnCall.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("ms-appx:///AttentionButton.xaml") });
        Loaded += async (_, _) =>
        {
            if (loaded || closed) return;
            loaded = true;
            ApplyAppearance();
            FitWindow();
            await Run(Start);
        };
        SizeChanged += (_, _) => FitWindow();
        SetupNotices();
        WelcomeSettings.Click += async (_, _) => { DisarmLaunch(); await Run(WelcomeOptions); };
        ReturnCall.Click += (_, _) => Navigate("stage");
        clock.Tick += (_, _) => Tick();
        activityClock.Tick += (_, _) => ActivityTick();
    }

    private void FitWindow()
    {
        FitNotices();
        if (loaded) FitWorkspace();
    }

    private void FitWorkspace()
    {
        // Only the right pane clears the draggable title strip in the workspace.
        PagePanel.Padding = new Thickness(0, Online ? 0 : Owner.CaptionHeight, 0, 0);
        if (Online) FitRoomPanes();
    }

    private void UpdateReturnShortcut()
    {
        var visible = Online && call != null && section != "stage";
        ReturnCall.Visibility = Visible(visible);
        var state = !call.Bool("formal") ? T("候场中", "Waiting") : CallMicStatus;
        var hint = visible ? $"{state}  ·  {RoomName(call.Str("room"))}" : "";
        if (ReturnNote.Text == hint) return;
        ReturnNote.Text = hint;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetHelpText(ReturnCall, hint);
    }

    // Limit the crop of the illustration to keep both wingtips in view.
    private void SizeTide(object sender, SizeChangedEventArgs args)
    {
        var size = args.NewSize;
        var first = double.IsNaN(Tide.Width) && size.Width > 0 && size.Height > 0;
        if (first) SettleArtwork((Canvas)sender, size.Width, size.Height);
        Tide.Width = size.Width;
        Tide.Height = Math.Min(size.Height, size.Width * 1.42);
        Canvas.SetTop(Tide, (size.Height - Tide.Height) / 2);
        // The canvas zooms on first display. Keep the clip fixed at the column boundary.
        Art.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry
        {
            Rect = new Windows.Foundation.Rect(0, 0, size.Width, size.Height)
        };
    }

    private void ApplyTheme()
    {
        if (XamlRoot?.Content is FrameworkElement root)
            root.RequestedTheme = DesktopStorage.GetInt("theme", 0) switch
            {
                1 => ElementTheme.Light, 2 => ElementTheme.Dark, _ => ElementTheme.Default
            };
    }

    internal void ApplyWindowLanguage()
    {
        english = DesktopText.English(DesktopStorage.GetInt("language", 0), Windows.System.UserProfile.GlobalizationPreferences.Languages);
        Owner.SetPreviewCaption(T("已隐藏窗口内容", "Preview hidden"));
    }

    private void ApplyAppearance(string siteDraft = "")
    {
        ApplyWindowLanguage();
        Language = english ? "en-US" : "zh-Hans";
        if (XamlRoot?.Content is FrameworkElement root) root.Language = Language;
        ApplyTheme();
        BrandLine.Text = T("为你的声音加一把锁。", "Talk freely with friends.");
        BrandPrivacy.Text = T("数据受后量子端到端加密保护", "End-to-end encryption for calls and messages");
        var settings = T("设置", "Settings");
        WelcomeSettings.Content = Line(new TextBlock { Text = settings, VerticalAlignment = VerticalAlignment.Center }, Glyph("\uE713", 15));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(WelcomeSettings, settings);
        ReturnLabel.Text = T("返回房间", "Return to room");
        Label(ReturnCall, ReturnLabel.Text);
        TranslateRelease(UpdateNotice);
        if (state is null) return;
        ResetLocalizedViews();
        UpdateShell();
        if (Online) Navigate(section, true);
        else RenderAccess(siteDraft);
    }

    private async Task Start()
    {
        try
        {
            DesktopStorage.CheckPath(starting: true);
            Directory.CreateDirectory(Storage);
            App.Protocol = new ProtocolClient(Storage, OnNotification, action => DispatcherQueue.TryEnqueue(() => action()), audio.BeforeDispatch);
            ConfigureAudio();
            clock.Start();
            _ = CheckForUpdates();
            AcceptState(await Rpc("state"));
        }
        catch (Exception e) when (e is not OperationCanceledException) { EngineStopped(e.Message); }
    }

    // Generation boundaries keep file pickers, delayed RPCs and confirmations
    // from crossing logout, replacement of the active identity, or a screen lock.
    private async Task<JsonNode?> Rpc(string op, object? args = null)
    {
        var owner = sessionNumber;
        if (closed || locking || lockedByOS || stopped) throw new OperationCanceledException();
        var reply = await (protocol ?? throw new IOException("PROTOCOL_STOPPED")).Send(op, args);
        RequireSession(owner);
        return reply;
    }
    private void RequireSession(int owner)
    {
        if (closed || stopped || locking || lockedByOS || owner != sessionNumber) throw new OperationCanceledException();
    }
    private void RequireEntry(string entry, int owner)
    {
        RequireSession(owner);
        if (entry.Length == 0 || entry != Entry) throw new OperationCanceledException();
    }
    private async Task Run(Func<Task> action, bool progress = true)
    {
        if (closed) return;
        if (progress) { workingCount++; UpdateProgress(); }
        var owner = sessionNumber;
        try { await action(); }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (closed || owner != sessionNumber || lockedByOS || stopped) return;
            if (e.Message == "AUDIO_INPUT_FAILED") MicrophoneIssue();
            else Notice(Error(e is CryptographicException ? "HELLO_KEY_UNAVAILABLE" : e.Message), InfoBarSeverity.Error);
        }
        finally
        {
            if (progress) { workingCount--; UpdateProgress(); }
        }
    }
    internal void UpdateProgress() => Working.Visibility = Visible(!closed && Dialogs.NoticeFor(XamlRoot) == null &&
        workingCount > (exchange?.Resume == null ? 0 : 1));
    private void OnNotification(string kind, JsonNode? value)
    {
        if (closed) return;
        if (kind == "audio") { ReceiveAudio(value); return; }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (closed) return;
            if (kind == "stopped") { EngineStopped(value?.ToString() ?? "PROTOCOL_STOPPED"); return; }
            if (stopped || locking || lockedByOS) return;
            switch (kind)
            {
                case "clock": ShowClock(value); break;
                case "session": AcceptState(value); break;
                case "identity" when Online:
                    me = value; UpdateShell(); RefreshProfile(); break;
                case "lobby" when Online:
                    SetLobby(value); LobbyUpdated(); break;
                case "friends" when Online:
                    directory = SessionOrder.Latest(directory, value); FriendsUpdated(); break;
                case "verification": VerificationEvent(value); break;
                case "room" when Online: UpdateCall(value); break;
                case "securityChanged" when Online && Entry != "" && value.Str("entry") == Entry:
                    if (roomHistory.TakeChange(call, value) is { } change) SecurityChanged(change);
                    break;
                case "chat" when Online && Entry != "" && value.Str("entry") == Entry: AppendMessage(value!); break;
                case "cacheCleared" when Online && Entry != "" && value.Str("entry") == Entry: CacheCleared(); break;
                case "file" when Online && Entry != "" && value.Str("entry") == Entry: TransferUpdated(value!); break;
                case "left" when value.Str("entry") != "" &&
                    (value.Str("entry") == Entry || value.Str("entry") == joining?.Entry):
                    if (value.Str("entry") == Entry)
                    {
                        if (callMic is { On: true } mic && !audio.ClosedWithEntry(mic.Entry, mic.Epoch))
                            mic.Mute();
                        rejoinMute = RejoinMute.Remember(state, sessionNumber, call, callMic, value.Str("reason"));
                        EndCall();
                    }
                    else if (joining is { } ended) ClearAttempt(ended);
                    if (value.Str("reason") is { Length: > 0 } reason)
                        Notice(Error(reason), reason is "TRUST_REPORT_INVALID" or
                            "IDENTITY_CHANGED" or "IDENTITY_BLACKLISTED" or "AUTHORIZATION_STALE" ? InfoBarSeverity.Error : InfoBarSeverity.Warning);
                    break;
                case "warning": Notice(Error(value.Str("error")), InfoBarSeverity.Warning); break;
            }
        });
    }

    private void SetLobby(JsonNode? next)
    {
        var old = lobby?["profile"];
        lobby = SessionOrder.Latest(lobby, next);
        if (me is null || lobby is null) return;
        // An avatar edit can finish before the next lobby event.
        if (old != null && old.Str("account") == CurrentUser && old.Num("revision") > lobby["profile"].Num("revision"))
            lobby["profile"] = old.DeepClone();
        if (lobby["profile"] is { } profile) me["name"] = profile.Str("name");
        UpdateWorkspaceIdentity();
    }

    private void AcceptState(JsonNode? next)
    {
        if (closed || stopped || locking || lockedByOS || next is null || !order.Advance(next)) return;
        var wasOnline = me != null;
        if (wasOnline != (next["me"] != null)) LinkNotice.IsOpen = false;
        if (rejoinMute?.AppliesTo(next) == false) rejoinMute = null;
        if (wasOnline && (next?["me"].Str("id") != me.Str("id") || next.Str("scope") != state.Str("scope")))
            ResetSession(reconnecting: next.Bool("reconnecting"));
        state = next;
        me = state?["me"];
        if (state?["clock"] is { } reading) ShowClock(reading);
        SetLobby(state?["lobby"]);
        directory = SessionOrder.Latest(directory, state?["directory"]);
        UpdateShell();
        if (!Online)
        {
            RenderAccess();
            if (state?["lastLogin"] != null && state.Str("reason") == "DENIED")
                SuggestContinue();
            else if (!state.Bool("reconnecting") && !state.Bool("expired") && state.Str("reason").Length != 0)
                Notice(Error(state.Str("reason")), InfoBarSeverity.Warning);
            ShowDeletionResult();
        }
        else if (section.Length == 0)
        {
            Access.Content = null;
            Banner.IsOpen = false;
            nextRefresh = AudioService.Now + 60_000;
            Navigate("rooms");
            FriendsUpdated();
            AccountReminders();
        }
        else
        {
            LobbyUpdated();
            FriendsUpdated();
        }
        ResumeCallback();
    }

    private void UpdateShell()
    {
        RefreshClock();
        Art.Visibility = WelcomeScroller.Visibility = Visible(!Online);
        if (Online) WelcomeSettings.Visibility = Visibility.Collapsed;
        PlaceNotices();
        ArtColumn.Width = Online ? new GridLength(0) : new GridLength(1, GridUnitType.Star);
        Surface.Visibility = Visible(Online);
        FitWorkspace();
        UpdateReturnShortcut();
        UpdateWorkspaceIdentity();
        UpdateAccountBadges();
        if (!Online) { ServiceNotice.IsOpen = false; return; }
        if (call != null) UpdateDock();
        UpdateNotices();
    }
    private string MaintenanceTiming()
    {
        var end = (lobby?["maintenance"]).Num("end");
        return end > UnixNow ? T($"预计维护至 {LocalTime(end)}", $"Expected to end at {LocalTime(end)}") :
            T("已过预计时间，正在等待管理员结束维护", "Past the estimated end time. Waiting for the administrator");
    }
    private void UpdateNotices()
    {
        var maintenance = lobby?["maintenance"];
        if (!maintenance.Bool("active")) dismissedMaintenance = null;
        // The room preview places maintenance information beside its join button.
        var hasInlineNotice = section == "rooms" && selectedRoom.Length != 0 && selectedRoom != call.Str("room");
        var show = Online && !hasInlineNotice && maintenance.Bool("active") && dismissedMaintenance != maintenance.Num("revision");
        if (show)
        {
            var timing = MaintenanceTiming();
            ServiceNotice.Message = T($"服务器维护中，暂停加入房间和发送新附件。\n{timing}。", $"Room entry and new uploads are paused for maintenance.\n{timing}.");
        }
        ServiceNotice.IsOpen = show;
        UpdateInvitations();
    }
    private string CertificateTime(long expiry) => expiry is > 0 and <= 253402300799
        ? DateTimeOffset.FromUnixTimeSeconds(expiry).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss zzz", DisplayCulture) : "—";
    private void UpdateAccountBadges()
    {
        int count = Online ? me.List("reviews").Count : 0;
        bool due = Online && DesktopText.CertificateDue(me.Bool("admin"), me.Num("expiry"), UnixNow);
        if (lobbyNavigation is { } nav)
        {
            nav.Admin.Visibility = Visible(Online && me.Bool("admin"));
            nav.AdminBadge.Visibility = Visible(due);
            nav.ProfileBadge.Visibility = Visible(count > 0);
            nav.ProfileBadge.Value = count;
        }
    }
    private void AccountReminders()
    {
        if (me.List("reviews").Count > 0)
            Notice(T("请到「我的账号」核对新授权的设备。", "Review newly authorized devices in My account."), InfoBarSeverity.Warning);
    }
    private void LobbyUpdated()
    {
        RefreshLobby();
        UpdateNotices();
        RefreshContacts();
        RefreshProfile();
        AdminLobbyUpdated();
        if (call != null) { UpdateDock(); RefreshStage(); }
    }

    private void Navigate(string target, bool force = false)
    {
        if (!Online) return;
        if (target == "stage" && call is null || target == "admin" && !me.Bool("admin")) target = "rooms";
        if (!force && target == section) return;
        if (section == "rooms" && target != section) CancelRoomCheck();
        if (target != section) protocol?.Notify("logs", new { action = target });
        section = target;
        Surface.Content = WorkspaceView();
        UpdateNotices();
        UpdateReturnShortcut();
        FitNotices();
        UpdateActivityTimer();
        RefreshClock();
        UpdateDock();
    }
    private void Tick()
    {
        UpdateUnlockActivity();
        TryLaunchLogin();
        if (!Online) return;
        UpdateAccountBadges();
        if (call != null) TickCall();
        if (section == "admin" && maintenanceDeadline > 0 && UnixNow >= maintenanceDeadline) RenderAdmin();
        if (validDirectoryUntil > 0 && AudioService.Now >= validDirectoryUntil) { validDirectoryUntil = 0; RefreshContacts(true); }
        if (AudioService.Now >= nextRefresh && !statusBusy)
        {
            nextRefresh = AudioService.Now + 60_000;
            if (ServiceNotice.IsOpen) UpdateNotices();
            if (Owner.IsForeground) _ = Run(Refresh, false);
        }
    }
    private async Task Refresh()
    {
        if (!Online || statusBusy) return;
        statusBusy = true;
        try { AcceptState(await Rpc("refresh")); }
        finally { statusBusy = false; }
    }
    internal void WindowActivity()
    {
        UpdateActivityTimer();
        UpdateUnlockActivity();
        if (!loaded || closed || !Owner.AtFront()) return;
        ResumeCallback();
        if (!Online) return;
        CheckRead();
        if (AudioService.Now + 30_000 > nextRefresh)
        {
            nextRefresh = AudioService.Now + 60_000;
            _ = Run(Refresh, false);
        }
    }
    private void ResetSession(bool reconnecting = false)
    {
        if (!reconnecting) rejoinMute = null;
        sessionNumber++;
        DisarmLaunch();
        ClearSavedProgress();
        EntryNotice.IsOpen = false;
        EntryNotice.ActionButton = null;
        InterruptUnlock();
        CancelVerificationUI();
        invitationAlerts.Reset();
        Dialogs.Dismiss(XamlRoot);
        dismissedMaintenance = null;
        Banner.IsOpen = ServiceNotice.IsOpen = LinkNotice.IsOpen = false;
        LinkNotice.ActionButton = null;
        Banner.ActionButton = null;
        Banner.Message = ServiceNotice.Message = "";
        section = "";
        choosingSite = false;
        state = me = lobby = directory = null;
        Surface.Content = Access.Content = null;
        WelcomeSettings.Visibility = Visibility.Collapsed;
        EndCall();
        ResetLocalizedViews();
        ClearSessionViews();
        avatars.Clear();
        UpdateShell();
    }
    private void EngineStopped(string reason)
    {
        if (closed || stopped) return;
        stopped = true;
        clock.Stop();
        ResetSession();
        Access.Content = Stack(Heading(T("需要重新打开 Chirp", "Please restart Chirp"), 26),
            Secondary(Error(reason)), ActionButton(T("退出", "Exit"), App.Quit, true));
        UpdateShield();
    }
    internal void Detach()
    {
        if (closed) return;
        closed = true;
        stopUpdates.Cancel();
        clock.Stop();
        ResetSession();
    }
    internal async Task Shutdown()
    {
        if (protocol is null || stopped) return;
        try { await protocol.Send("shutdown").WaitAsync(TimeSpan.FromSeconds(3)); }
        catch (Exception e) when (e is IOException or TimeoutException or InvalidOperationException) { }
    }
}
