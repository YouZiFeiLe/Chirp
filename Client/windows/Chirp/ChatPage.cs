using System.Text;
using System.Text.Json.Nodes;
using DispatcherQueuePriority = Microsoft.UI.Dispatching.DispatcherQueuePriority;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.System;
using Windows.UI.Core;

namespace Chirp;

public sealed partial class MessageCell : ContentControl
{
    private ChatTimeline.Message? current;
    internal Action<double?>? PositionAtTop { get; set; }
    public MessageCell()
    {
        DataContextChanged += (_, _) => Bind();
        Loaded += (_, _) => Bind();
        Unloaded += (_, _) => Release();
    }
    private void Release()
    {
        if (current != null) App.Page?.RecycleMessage(current, this);
        PositionAtTop = null;
        current = null;
        Content = null;
    }
    private void Bind()
    {
        if (!IsLoaded || current == DataContext) return;
        Release();
        if (DataContext is ChatTimeline.Message message && App.Page is { } page)
        {
            current = message;
            page.RealizeMessage(message, this);
        }
    }
}

public sealed partial class MainPage
{
    private readonly ChatTimeline chat = new();
    private readonly Dictionary<ChatTimeline.Message, MessageCell> visibleCells = new();
    private readonly Dictionary<ChatTimeline.Message, (Button Button, TextBlock Hint)> restoreButtons = new();
    private int UnreadCount => chat.Unread;
    private TextBox? composer;
    private TextBlock? bytesLine, recentHint, latestText, emptyChatTitle, emptyChatHint;
    private TextBlock? uploadJumpText, uploadJumpName, uploadJumpExtension;
    private Button? keepDraft;
    private FontIcon? attachmentRestriction;
    private bool awaitingLatest;
    private long latestArrivedUntil;
    private Button? sendText, attach, latest, cancelUpload, findUpload;
    private Grid? emptyTranscript;
    private ListView? messages;
    private ScrollViewer? chatScroll;
    private MessageCell? readingStart;
    private bool readingStartQueued;
    private long extentChanged, enteringSequence = -1;
    private bool followLatest = true, scrolling, composing, submitting;
    private int compositionTicket;
    private string composerAudience = "", composerRound = "";
    private ChatAccess ChatAccessNow => ChatAccess.Read(call, AudioService.Now, readiness.Recovering || routeSuspended);
    private bool ChatVisible => Online && section == "stage" && stageColumns?.RightVisible == true &&
        messages is { IsLoaded: true, ActualHeight: > 0 } && Owner.AtFront() && Dialogs.NoticeFor(XamlRoot) == null;

    private (Grid Page, Grid Editor) ChatView()
    {
        var list = messages = Identify(ListBoxView(T("本次房间聊天", "Room messages")), "ChatMessages");
        list.ItemContainerStyle = Design("ChirpMessageRow");
        list.ItemTemplate = (DataTemplate)Application.Current.Resources["ChirpMessage"];
        list.ItemsSource = chat.Items;
        var icon = Illustration(Gull.Mail, 132);
        var prompt = emptyChatTitle = Heading("", 17);
        var detail = emptyChatHint = Secondary("");
        prompt.TextAlignment = detail.TextAlignment = TextAlignment.Center;
        var empty = Identify(Stack(icon, prompt, detail), "ChatEmpty");
        empty.Spacing = 7;
        icon.Margin = new Thickness(0, 0, 0, -6);
        empty.VerticalAlignment = VerticalAlignment.Center;
        empty.HorizontalAlignment = HorizontalAlignment.Center;
        empty.IsHitTestVisible = false;
        empty.MaxWidth = 258;
        empty.Margin = new Thickness(12, 0, 12, 0);
        var placeholder = emptyTranscript = new Grid { Children = { empty }, Visibility = Visible(chat.Items.Count == 0) };
        var transcript = new Grid { Children = { list, placeholder } };
        placeholder.SizeChanged += (_, args) =>
        {
            icon.Visibility = Visible(args.NewSize.Height >= 206);
            detail.Visibility = Visible(args.NewSize.Height >= 96);
            prompt.Visibility = Visible(args.NewSize.Height >= 42);
        };
        list.Loaded += (_, _) =>
        {
            if (list != messages) return;
            ObserveScroll();
            QueueLatest();
            CheckRead();
        };
        list.SizeChanged += (_, args) => { if (args.NewSize.Height > 0 && list == messages) QueueLatest(); };
        recentHint = Secondary("");
        latest = Identify(ActionButton(T("回到最新消息", "Jump to latest"), () =>
        {
            awaitingLatest = followLatest = true;
            if (latest?.FocusState != FocusState.Unfocused) composer?.Focus(FocusState.Programmatic);
            QueueLatest();
            return Task.CompletedTask;
        }, true), "ChatLatest");
        latestText = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        var jump = Line(latestText, Glyph("\uE74B", 14));
        jump.ColumnSpacing = 7;
        latest.Content = jump;
        latest.HorizontalAlignment = HorizontalAlignment.Center;
        latest.MinHeight = 34;
        latest.Margin = new Thickness(0, 10, 0, 3);
        latest.Padding = new Thickness(14, 5, 14, 5);
        latest.CornerRadius = new CornerRadius(18);
        cancelUpload = Identify(DestructiveButton(T("取消发送", "Cancel upload"), () =>
            chat.ActiveUpload is { } row ? FileAction(row, "cancel") : Task.CompletedTask), "ChatCancelUpload");
        cancelUpload.Padding = new Thickness(10, 4, 10, 4);
        cancelUpload.MinHeight = 32;
        findUpload = Identify(QuietButton("", () =>
        {
            if (messages != null && chat.ActiveUpload is { } row && chat.Items.Contains(row))
            {
                followLatest = false;
                messages.ScrollIntoView(row, ScrollIntoViewAlignment.Leading);
                UpdateLatest();
            }
            return Task.CompletedTask;
        }), "ChatFindUpload");
        findUpload.Style = Design("ChirpSecurityAction");
        findUpload.Padding = new Thickness(9, 1, 9, 1);
        findUpload.MaxWidth = 172;
        var uploadName = uploadJumpName = Secondary("", 12);
        uploadName.TextWrapping = TextWrapping.NoWrap;
        uploadName.TextTrimming = TextTrimming.CharacterEllipsis;
        var jumpLabel = uploadJumpText = Text("", 13, "ChirpAccent");
        var extension = uploadJumpExtension = Secondary("", 12);
        var fileName = Line(uploadName, trailing: extension);
        fileName.ColumnSpacing = 0;
        jumpLabel.HorizontalAlignment = fileName.HorizontalAlignment = HorizontalAlignment.Center;
        findUpload.Content = new StackPanel { Children = { jumpLabel, fileName } };
        findUpload.Visibility = cancelUpload.Visibility = Visibility.Collapsed;
        var title = Heading(T("聊天", "Chat"), 19);
        var heading = Line(recentHint, title);
        ToolTipService.SetToolTip(title, T("离开房间后，聊天内容会清空。", "Chat clears when you leave the room."));
        // Match the member toolbar even when both contextual actions are hidden.
        heading.MinHeight = 36;
        var input = composer = new TextBox
        {
            Text = chat.Draft, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, MaxHeight = 98,
            PlaceholderText = T("发送消息", "Write a message"), MinHeight = 44, IsSpellCheckEnabled = false, IsTextPredictionEnabled = false,
            Style = Design("ChirpComposer")
        };
        Identify(input, "ChatComposer");
        AutomationProperties.SetName(input, T("房间消息", "Room message"));
        input.BeforeTextChanging += (_, args) =>
        {
            if (input != composer) return;
            if (DesktopText.FitsDraft(DesktopText.WireText(args.NewText))) return;
            args.Cancel = true;
            chat.RejectEdit();
            UpdateComposer();
        };
        input.TextChanged += (_, _) =>
        {
            if (input != composer) return;
            // Sending and restoring update the model before the editor.
            // Only a user's edit across the empty boundary is a draft event.
            var wasEmpty = chat.Draft.Length == 0;
            if (chat.Edit(input.Text, composerAudience) && wasEmpty != (chat.Draft.Length == 0))
                protocol?.Notify("logs", new { action = wasEmpty ? "compose" : "discardDraft" });
            UpdateComposer();
        };
        input.TextCompositionStarted += (_, _) =>
        {
            if (input != composer) return;
            compositionTicket++;
            composing = true;
            UpdateComposer();
        };
        input.TextCompositionEnded += (_, _) =>
        {
            if (input != composer) return;
            var ticket = compositionTicket;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (input != composer || ticket != compositionTicket) return;
                composing = false;
                UpdateComposer();
            });
        };
        input.Paste += (_, args) =>
        {
            if (input == composer && !composing && TryPasteImage()) args.Handled = true;
        };
        input.PreviewKeyDown += async (_, args) =>
        {
            static bool Down(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
            if (input != composer) return;
            var action = ChatKeyboard.KeyDown(args.Key, args.KeyStatus, composing, Down);
            if (action == ChatKeyAction.PassThrough) return;
            // A plain TextBox can disable its Paste command for non-text formats.
            if (action == ChatKeyAction.Paste)
            {
                if (TryPasteImage(args.KeyStatus.WasKeyDown)) args.Handled = true;
                return;
            }
            args.Handled = true;
            if (action == ChatKeyAction.Send) await Run(PostText);
        };
        attach = new Button { Style = Design("ChirpTool"), Content = Glyph("\uE723", 19),
            VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 4) };
        Label(attach, T("添加附件", "Add attachment"));
        sendText = ActionButton(T("发送", "Send"), PostText, true, "\uE724");
        ToolTipService.SetToolTip(sendText, T("Enter 发送，Shift + Enter 换行", "Enter to send, Shift + Enter for a new line"));
        sendText.MinHeight = 44;
        sendText.CornerRadius = new CornerRadius(14);
        sendText.Padding = new Thickness(12, 6, 12, 6);
        sendText.VerticalAlignment = VerticalAlignment.Bottom;
        Identify(attach, "ChooseAttachment");
        Identify(sendText, "SendMessage");
        bytesLine = Secondary("", 13);
        bytesLine.Margin = new Thickness(8, 0, 4, 4);
        bytesLine.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(bytesLine, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        keepDraft = Identify(QuietButton(T("继续编辑", "Keep editing"), () =>
        {
            // Acknowledge a rejected edit without sending, discarding text or accepting a new audience.
            if (input == composer && !composing && chat.Rejected && DesktopText.WireText(input.Text) == chat.Draft)
            {
                chat.Edit(chat.Draft, chat.DraftAudience);
                UpdateComposer();
                input.Focus(FocusState.Programmatic);
            }
            return Task.CompletedTask;
        }), "KeepOriginalDraft");
        keepDraft.Style = Design("ChirpSecurityAction");
        keepDraft.Visibility = Visibility.Collapsed;
        var entry = Line(input, attach, sendText);
        var restricted = attachmentRestriction = Glyph("\uE733", 12);
        restricted.Style = Design("ChirpQuietIcon");
        restricted.HorizontalAlignment = HorizontalAlignment.Right;
        restricted.VerticalAlignment = VerticalAlignment.Bottom;
        restricted.Margin = new Thickness(0, 0, 2, 6);
        restricted.IsHitTestVisible = false;
        restricted.Visibility = Visibility.Collapsed;
        entry.Children.Add(restricted);
        entry.ColumnSpacing = 8;
        entry.VerticalAlignment = VerticalAlignment.Bottom;
        var editor = new Grid { Children = { entry } };

        var uploadActions = new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 10,
            Children = { findUpload, cancelUpload }
        };
        var header = Line(heading, trailing: uploadActions);
        header.ColumnSpacing = 6;
        var footer = Stack(latest, Line(bytesLine, trailing: keepDraft));
        footer.Spacing = 2;
        var page = Split(header, transcript, footer);
        page.RowSpacing = 0;
        page.Padding = new Thickness(14, 0, 0, 0);
        editor.Padding = new Thickness(8, 10, 0, 16);
        header.Padding = new Thickness(0, 10, 0, 10);
        heading.ColumnSpacing = 10;
        page.Loaded += (_, _) => { if (input == composer) UpdateComposer(); };
        return (page, editor);
    }

    private void ObserveScroll()
    {
        var scroll = messages == null ? null : FindScroll(messages);
        if (scroll == chatScroll) return;
        if (chatScroll != null)
        {
            chatScroll.ViewChanging -= ScrollChanging;
            chatScroll.ViewChanged -= ScrollChanged;
            chatScroll.UnregisterPropertyChangedCallback(ScrollViewer.ScrollableHeightProperty, extentChanged);
        }
        chatScroll = scroll;
        if (scroll == null) return;
        scroll.ViewChanging += ScrollChanging;
        scroll.ViewChanged += ScrollChanged;
        extentChanged = scroll.RegisterPropertyChangedCallback(ScrollViewer.ScrollableHeightProperty, (_, _) => QueueLatest());
    }
    private void ScrollChanging(object? sender, ScrollViewerViewChangingEventArgs args)
    {
        if (!scrolling && sender is ScrollViewer s)
            followLatest = s.ScrollableHeight - args.FinalView.VerticalOffset <= 16;
    }
    private void ScrollChanged(object? sender, ScrollViewerViewChangedEventArgs args)
    {
        if (args.IsIntermediate) QueueReadingStart();
        else CheckRead();
    }
    private void QueueLatest()
    {
        if (!followLatest || scrolling || messages is not { IsLoaded: true } list || chat.Items.Count == 0) return;
        scrolling = DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            if (list != messages) return;
            try
            {
                if (!followLatest || chat.Items.Count == 0 || !list.IsLoaded) return;
                ObserveScroll();
                // ScrollIntoView can align a tall attachment to its top after ChangeView,
                // hiding the actions and making the client think the reader scrolled up.
                if (chatScroll is { } scroll) scroll.ChangeView(null, scroll.ScrollableHeight, null, true);
                else list.ScrollIntoView(chat.Items[^1], ScrollIntoViewAlignment.Default);
            }
            finally
            {
                scrolling = false;
                DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, CheckRead);
            }
        });
    }
    private void QueueReadingStart()
    {
        if (readingStartQueued) return;
        // The panel updates its visible range after raising ViewChanged.
        readingStartQueued = DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            readingStartQueued = false;
            UpdateReadingStart();
        });
    }

    // A scrolled conversation can start partway through a run of messages.
    // Use the reserved gutter to identify the sender without moving the text.
    private void UpdateReadingStart()
    {
        if (messages?.ItemsPanelRoot is not ItemsStackPanel panel) return;
        MessageCell? first = null;
        double y = 0;
        for (var i = panel.FirstVisibleIndex; i >= 0 && i < chat.Items.Count && i <= panel.LastVisibleIndex; i++)
        {
            if (!visibleCells.TryGetValue(chat.Items[i], out var cell) || !cell.IsLoaded || cell.ActualHeight <= 0) continue;
            y = cell.TransformToVisual(messages).TransformPoint(default).Y;
            if (y + cell.ActualHeight < 22) continue;
            first = cell;
            break;
        }
        if (readingStart != first) readingStart?.PositionAtTop?.Invoke(null);
        readingStart = first;
        first?.PositionAtTop?.Invoke(y);
    }
    private void CheckRead()
    {
        if (messages == null || chat.Items.Count == 0) return;
        QueueReadingStart();
        if (ChatVisible && chatScroll is { } scroll && scroll.ScrollableHeight - scroll.VerticalOffset <= 12 &&
            messages.ContainerFromItem(chat.Items[^1]) is FrameworkElement { IsLoaded: true, ActualHeight: > 0 } last)
        {
            var y = last.TransformToVisual(messages).TransformPoint(new Windows.Foundation.Point()).Y;
            var bottom = messages.ActualHeight;
            if (y < bottom && y + last.ActualHeight > 0)
            {
                followLatest = true;
                if (awaitingLatest)
                {
                    awaitingLatest = false;
                    latestArrivedUntil = AudioService.Now + 5000;
                    _ = ClearArrival(latestArrivedUntil);
                }
                if (UnreadCount > 0)
                {
                    chat.MarkRead(chat.Items[^1]);
                    UpdateDock();
                }
            }
        }
        UpdateLatest();
        UpdateUploadShortcut();
    }
    // Keep the cancel command reachable even when the original upload has
    // scrolled out of view, or left the bounded transcript.
    private void UpdateUploadShortcut()
    {
        if (cancelUpload == null || findUpload == null || recentHint == null || messages == null) return;
        var row = chat.ActiveUpload;
        var visible = row != null;
        if (row != null && fileCells.TryGetValue(row, out var file) && file.Commands is { IsLoaded: true, ActualHeight: > 0 } commands)
        {
            var point = commands.TransformToVisual(messages).TransformPoint(default);
            visible = point.Y < 0 || point.Y + commands.ActualHeight > messages.ActualHeight;
        }
        cancelUpload.Visibility = Visible(visible);
        findUpload.Visibility = Visible(visible && row != null && chat.Items.Contains(row));
        recentHint.Visibility = Visible(!visible);
        if (!visible || row?.File is not { } item) return;
        var filename = item.Str("name");
        var changed = !Equals(cancelUpload.Tag, filename);
        if (changed && uploadJumpName is { } name && uploadJumpExtension is { } extension)
        {
            cancelUpload.Tag = filename;
            ToolTipService.SetToolTip(cancelUpload, T("取消发送", "Cancel upload") + " · " + filename);
            ToolTipService.SetToolTip(findUpload, filename);
            (name.Text, extension.Text) = DesktopText.UploadNameParts(filename);
        }
        var total = item.Num("total");
        var percent = total > 0 && item.Str("phase") == "uploading" ?
            $" {Math.Clamp(item.Num("progress"), 0, total) * 100 / total}%" : "";
        var caption = T("查看上传", "View upload") + percent;
        if (uploadJumpText is { } label && (label.Text != caption || changed))
        {
            label.Text = caption;
            AutomationProperties.SetName(findUpload, caption + " · " + filename);
        }
    }
    private async Task ClearArrival(long until)
    {
        await Task.Delay(5050);
        if (until != latestArrivedUntil || closed) return;
        latestArrivedUntil = 0;
        UpdateLatest();
    }

    private void UpdateLatest()
    {
        if (latest == null || recentHint == null || latestText == null) return;
        if (emptyTranscript != null) emptyTranscript.Visibility = Visible(chat.Items.Count == 0);
        latest.Visibility = Visible(chat.Items.Count > 0 && !followLatest);
        var caption = UnreadCount == 0 ? T("回到最新消息", "Jump to latest") :
            T($"{UnreadCount} 条新消息", UnreadCount == 1 ? "1 new message" : $"{UnreadCount} new messages");
        if (latestText.Text != caption)
        {
            latestText.Text = caption;
            AutomationProperties.SetName(latest, caption);
        }
        if (!followLatest)
        {
            awaitingLatest = false;
            latestArrivedUntil = 0;
        }
        var arrived = latestArrivedUntil > AudioService.Now;
        var hintStyle = Design(arrived ? "ChirpMintText" : "ChirpSecondary");
        if (recentHint.Style != hintStyle) recentHint.Style = hintStyle;
        recentHint.Text = arrived ? T("已到最新 · 离房清空", "Up to date · Clears on leaving") :
            chat.Trimmed ? T("最近 1000 条 · 离房清空", "Last 1,000 · Cleared on leaving") :
            T("离房即清空", "Cleared on leaving");
    }
    private StackPanel RecipientPanel(IEnumerable<JsonNode> rows, ContentControl? inspector = null, bool forReceipt = false)
    {
        var panel = Stack();
        Action? hidePrevious = null;
        panel.Spacing = 8;
        foreach (var person in rows)
        {
            var info = Stack();
            var name = MemberName(person);
            if (person.Str("name") != "" && person.Str("name") != name)
                info.Children.Add(Caption(T("站点昵称", "Site name"), person.Str("name"), 14));
            if (person.Str("fingerprint") != "")
                info.Children.Add(CodeField(T("设备指纹", "Device fingerprint"), person.Str("fingerprint")));
            info.Children.Add(DeviceFields(person, includeFingerprint: false));
            var trust = Secondary("");
            ShowMemberTrust(trust, person);
            // Only the totals above the list are delivery information.
            if (forReceipt && person.Str("trust") == "verified") trust.Style = Design("ChirpSecondary");
            var profile = Stack(NameHeading(name, 15), trust);
            profile.Spacing = 2;
            var header = Line(profile, Portrait(person, 34), PlatformBadge(person, compact: true));
            header.ColumnSpacing = 9;
            var label = name + " · " + (person.Str("trust") == "self" ? trust.Text : DeviceDescription(person));
            if (inspector == null)
            {
                panel.Children.Add(Disclosure(header, info, label));
                continue;
            }

            info.Children.Insert(0, NameHeading(name, 17));
            info.Spacing = 9;
            var chevron = Glyph("\uE76C", 13);
            var toggle = Identify(new Button
            {
                Content = Line(header, trailing: chevron),
                Style = Design("ChirpSurfaceButton"), Padding = new Thickness(14, 10, 14, 10),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch
            }, $"ReviewRecipient{panel.Children.Count}");
            void Display(bool open)
            {
                toggle.Style = Design(open ? "ChirpCurrentChoice" : "ChirpSurfaceButton");
                chevron.Glyph = open ? "\uE76B" : "\uE76C";
                var action = open ? T("收起详情", "Hide details") : T("查看设备", "Show device");
                Label(toggle, $"{label} · {action}");
                inspector.Content = open ? info : null;
                inspector.Visibility = Visible(open);
            }
            toggle.Click += (_, _) =>
            {
                var open = !ReferenceEquals(inspector.Content, info);
                hidePrevious?.Invoke();
                Display(open);
                hidePrevious = open ? () => Display(false) : null;
            };
            Display(false);
            panel.Children.Add(toggle);
        }
        if (panel.Children.Count == 0)
            panel.Children.Add(Secondary(T("这条消息只有你能看到，后来加入的成员无法补读。", "Only you can see this message. People who join later won’t receive it.")));
        return panel;
    }
    private Grid ReviewRecipients(JsonNode[] recipients, string text)
    {
        var reason = Line(Text(T("编辑消息期间，房间成员有变化。请确认谁会收到这条消息。",
            "The room changed while you were writing. Check who will receive this message.")), Tile("\uE716", Tone.Amber));
        var content = Text(text, 15);
        content.IsTextSelectionEnabled = true;
        var label = Heading(T("待发消息", "Your message"), 15);
        var full = false;
        var more = new Button { Style = Design("ChirpSecurityAction"), Visibility = Visibility.Collapsed };
        Identify(more, "ExpandDraft");
        var article = Scroll(content);
        article.MaxHeight = 198;
        var preview = Stack(Line(label, trailing: more), article);
        preview.Spacing = 5;
        void ShowMessage()
        {
            var action = full ? T("收起", "Collapse") : T("查看全文", "Show full message");
            more.Content = Line(Text(action, 14, "ChirpAccent"), Glyph(full ? "\uE70E" : "\uE70D", 13));
            Label(more, action);
            article.ChangeView(null, 0, null, true);
            content.MaxLines = full ? 0 : 3;
        }
        content.TextTrimming = TextTrimming.CharacterEllipsis;
        content.IsTextTrimmedChanged += (_, _) => more.Visibility = Visible(full || content.IsTextTrimmed);
        more.Click += (_, _) => { full = !full; ShowMessage(); };
        ShowMessage();
        var heading = Heading(recipients.Length == 0 ? T("现在只有你在房间里", "You’re the only one here") :
            T($"接收成员 · {recipients.Length} 人", $"Recipients · {recipients.Length}"), 16);
        var inspector = new ContentControl
        {
            Width = 394, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Center,
            IsTabStop = false, Visibility = Visibility.Collapsed
        };
        var names = RecipientPanel(recipients, inspector);
        names.Padding = new Thickness(3, 3, 6, 3);
        var list = Scroll(names);
        list.MaxHeight = 222;
        var main = Stack(reason, heading, list, Inset(preview));
        main.Width = 446;
        main.VerticalAlignment = VerticalAlignment.Center;
        var panel = Line(main, trailing: inspector);
        panel.ColumnSpacing = 22;
        return panel;
    }
    private void UpdateComposer()
    {
        if (composer == null || sendText == null || attach == null || bytesLine == null) return;
        var access = ChatAccessNow;
        composerAudience = access.Audience;
        composerRound = access.Round;
        bool maintenance = (lobby?["maintenance"]).Bool("active");
        if (attach.Flyout == null || (attach.Flyout is MenuFlyout) != access.HasRecipients)
        {
            attach.Flyout?.Hide();
            attach.Flyout = AttachmentFlyout(access.HasRecipients);
        }
        if (composer.IsEnabled != access.CanEdit) composer.IsEnabled = access.CanEdit;
        sendText.IsEnabled = access.CanSend && chat.CanSend && !submitting && !composing;
        // Mark longer restrictions without flashing a badge on each text send.
        var uploading = chat.SendingFile;
        attach.IsEnabled = access.CanSend && !pickingFile && !maintenance && !uploading && chat.Pending == null;
        if (attachmentRestriction != null) attachmentRestriction.Visibility = Visible(maintenance || uploading);
        var reason = maintenance ? T("维护期间暂时不能发附件。", "Attachments are unavailable during maintenance.") :
            uploading ? T("正在发送文件，暂时不能添加新附件。", "An upload is in progress. You can only send one file at a time.") : "";
        if (AutomationProperties.GetHelpText(attach) != reason)
        {
            AutomationProperties.SetHelpText(attach, reason);
            ToolTipService.SetToolTip(attach, reason == "" ? T("添加附件", "Add attachment") : reason);
        }
        UpdateUploadShortcut();
        RefreshFileExpiry();
        if (emptyChatTitle != null && emptyChatHint != null && chat.Items.Count == 0)
        {
            emptyChatTitle.Text = access.HasRecipients ? T("聊点什么吧", "Start a conversation") : T("现在只有你在房间里", "Just you for now");
            emptyChatHint.Text = access.HasRecipients ? T("只显示本次入房后的消息。", "Only messages from this visit appear here.") :
                T("此时发送的消息只有你能看到，后来加入的人无法补读。", "Only you can see messages sent now. Anyone joining later won’t receive them.");
        }
        if (keepDraft != null)
        {
            keepDraft.Visibility = Visible(chat.Rejected && chat.Draft.Length > 0);
            keepDraft.IsEnabled = !composing && access.CanEdit;
        }
        foreach (var (row, (button, hint)) in restoreButtons)
        {
            button.IsEnabled = !composing && chat.CanRestore(row, Entry);
            DescribeRestore(row, button, hint);
        }
        var warning = chat.Rejected ? (chat.Draft.Length > 0 ?
            T("新内容太长，原稿已保留。\n发送前请先点「继续编辑」。", "Too long to add. Choose Keep editing before sending your original draft.") :
            T("内容太长，未加入输入框。请分段输入。", "Too long to add. Enter it in smaller parts.")) :
            !string.IsNullOrWhiteSpace(chat.Draft) && !DesktopText.CanSend(chat.Draft) ? T("请移除文本中的控制字符。", "Remove control characters before sending.") :
            chat.Draft != "" && access.CanSend && chat.DraftAudience != composerAudience ? T("房间成员有变化，发送前请再核对。", "Room members changed. Review them before sending.") :
            !access.CanSend && !access.Switching ? T("可以继续编辑，安全连接就绪后即可发送。", "Keep editing. Sending resumes when the secure connection is ready.") :
            maintenance ? T("维护期间仍可发文字，暂时不能发附件。", "You can still send text. Attachments are paused for maintenance.") : "";
        int bytes = Encoding.UTF8.GetByteCount(chat.Draft);
        bytesLine.Visibility = Visible(warning != "" || bytes > 3500);
        if (bytesLine.Visibility == Visibility.Visible)
        {
            bytesLine.Style = Design(chat.Rejected ? "ChirpDanger" : warning != "" ? "ChirpAmberText" : "ChirpSecondary");
            int left = 4096 - bytes;
            bytesLine.Text = warning != "" ? warning : left < 3 ? T("将到长度上限，请分开发送。", "At the limit. Send in parts.") :
                T($"约还可输入 {left / 3} 个汉字", $"About {left} English letters left");
        }
        UpdateLatest();
    }
    private void DescribeRestore(ChatTimeline.Message row, Button button, TextBlock hint)
    {
        var matches = chat.Draft == row.Snapshot.Str("text");
        button.Visibility = Visible(!matches);
        var message = matches ? T("已在输入框，不会自动重发。", "In the draft. Nothing is resent automatically.") :
            chat.Draft.Length == 0 ? T("恢复后不会自动发送。", "Restoring won’t send it.") :
            T("输入框已有草稿，留空后才能恢复。", "Clear the current draft before restoring this message.");
        if (hint.Text != message)
        {
            hint.Text = message;
            hint.Style = Design(matches ? "ChirpMintText" : "ChirpSecondary");
            hint.FontSize = 12;
            AutomationProperties.SetHelpText(button, message);
        }
    }

    private async Task PostText()
    {
        if (submitting || composing || !chat.CanSend || !ChatAccessNow.CanSend || !Online || composerRound != Group) return;
        var audience = composerAudience;
        var entry = Entry;
        var text = chat.Draft;
        var recipients = ChatAccess.Recipients(call).ToArray();
        var owner = sessionNumber;
        submitting = true;
        UpdateComposer();
        try
        {
            if (chat.DraftAudience != audience && !await InCallDialog(T("核对房间成员", "Review room members"),
                ReviewRecipients(recipients, text), recipients.Length == 0
                    ? T("仅发给自己", "Send only to me")
                    : T($"确认发送给 {recipients.Length} 人", recipients.Length == 1 ? "Send to 1 person" : $"Send to {recipients.Length} people"),
                canConfirm: () => ChatAccessNow.CanSend && chat.CanSend && text == chat.Draft,
                current: () => call.Str("audience") == audience, sidePanel: true)) return;
            RequireEntry(entry, owner);
            if (!ChatAccessNow.CanSend || audience == "" || audience != call.Str("audience") || text != chat.Draft)
                throw new IOException("RECIPIENTS_CHANGED");
            var round = Group;
            var author = call.Rows("peers").Single(p => p.Bool("self"));
            var snapshot = new JsonObject
            {
                ["entry"] = entry, ["hash"] = audience, ["text"] = text, ["self"] = true, ["sender"] = entry,
                ["author"] = ChatTimeline.SnapshotIdentity(author),
                ["name"] = MemberName(me), ["sentAt"] = DateTimeOffset.Now.ToUnixTimeMilliseconds(),
                ["audience"] = new JsonArray(recipients.Select(ChatTimeline.SnapshotIdentity).ToArray())
            };
            var row = chat.Begin(snapshot);
            if (row == null) return;
            if (ChatVisible) enteringSequence = row.Sequence;
            if (composer != null) composer.Text = "";
            followLatest = true;
            UpdateComposer();
            QueueLatest();
            var succeeded = false;
            try
            {
                await Rpc("chat", new { entry, group = round, audience, text });
                succeeded = true;
            }
            finally
            {
                if (chat.Finish(row, succeeded)) Repaint(row);
            }
        }
        finally
        {
            if (Entry == entry)
            {
                submitting = false;
                UpdateComposer();
                if (ChatVisible && sendText?.FocusState != FocusState.Unfocused) composer?.Focus(FocusState.Keyboard);
            }
        }
    }
    private void AppendMessage(JsonNode row)
    {
        if (chat.Receive(row) is not { } message) return;
        if (message.Own) followLatest = true;
        if (followLatest && ChatVisible) enteringSequence = message.Sequence;
        UpdateComposer();
        UpdateDock();
        QueueLatest();
    }
    internal void RecycleMessage(ChatTimeline.Message row, MessageCell cell)
    {
        if (visibleCells.TryGetValue(row, out var current) && current == cell)
        {
            if (readingStart == cell) readingStart = null;
            visibleCells.Remove(row);
            restoreButtons.Remove(row);
            fileCells.Remove(row);
        }
    }
    // Secondary actions stay in the tab order. Hovering a continuation or
    // focusing its button reveals that individual message’s details.
    private void ContinueMessage(MessageCell cell, Grid line, Button info, JsonNode? author)
    {
        var mark = info.Content;
        PersonPicture? portrait = null;
        bool hover = false, first = false;
        bool contrast = new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast;
        void Refresh()
        {
            bool action = hover || info.FocusState != FocusState.Unfocused || contrast;
            bool identify = first && author != null && !action;
            if (identify) portrait ??= Portrait(author, 26);
            var content = identify ? portrait : mark;
            if (info.Content != content) info.Content = content;
            info.Opacity = action || identify ? 1 : 0;
        }
        line.PointerEntered += (_, _) => { hover = true; Refresh(); };
        line.PointerExited += (_, _) => { hover = false; Refresh(); };
        info.GotFocus += (_, _) => Refresh();
        info.LostFocus += (_, _) => Refresh();
        cell.PositionAtTop = offset =>
        {
            if (first == offset.HasValue) return;
            first = offset.HasValue;
            Refresh();
        };
        Refresh();
    }

    internal void RealizeMessage(ChatTimeline.Message row, MessageCell cell)
    {
        if (row.Snapshot.Str("entry") != Entry || closed) return;
        visibleCells[row] = cell;
        var snapshot = row.Snapshot;
        var continuation = chat.IsContinuation(row);
        var who = row.Own ? T("我", "You") : snapshot["author"] is { } sender ? MemberName(sender) : snapshot.Str("name");
        var time = DateTimeOffset.FromUnixTimeMilliseconds(snapshot.Num("sentAt")).ToLocalTime().ToString("HH:mm", DisplayCulture);
        var pending = row.Status == ChatTimeline.Delivery.Pending;
        var failed = row.Status == ChatTimeline.Delivery.Failed;
        var info = Identify(MemberInfoButton(snapshot.Str("sender"), who, snapshot), $"ChatDevices{row.Sequence}");
        var body = Stack();
        bool onColor = row.Own && row.File == null && row.Status != ChatTimeline.Delivery.Failed;
        if (row.File != null) body.Children.Add(FileCard(row));
        else
        {
            var text = Text(snapshot.Str("text"), 15, onColor ? "ChirpOnCover" : "ChirpBody");
            text.IsTextSelectionEnabled = true;
            text.LineHeight = 22;
            body.Children.Add(text);
            if (failed)
            {
                body.Children.Add(Rule());
                var alert = Glyph("\uE7BA", 15);
                alert.Style = Design("ChirpRoseIcon");
                var status = Line(Text(T("暂时无法确认是否送达", "Delivery is uncertain"), 14, "ChirpDanger"), alert);
                status.ColumnSpacing = 6;
                body.Children.Add(status);
                body.Children.Add(Secondary(T("重发前请先问问对方，避免重复。", "Check with them before sending again.")));
                var restore = ActionButton(T("恢复到草稿", "Restore draft"), () =>
                {
                    if (!composing && composer != null && chat.Restore(row, Entry))
                    {
                        protocol?.Notify("logs", new { action = "restoreDraft" });
                        composer.Text = chat.Draft;
                        composer.SelectionStart = composer.Text.Length;
                        composer.Focus(FocusState.Programmatic);
                        UpdateComposer();
                    }
                    else Notice(T("请先处理当前草稿。", "Finish the current draft first."));
                    return Task.CompletedTask;
                });
                restore.IsEnabled = !composing && chat.CanRestore(row, Entry);
                Identify(restore, $"ChatRestore{row.Sequence}");
                var hint = Secondary("", 12);
                restoreButtons[row] = (restore, hint);
                DescribeRestore(row, restore, hint);
                body.Children.Add(restore);
                body.Children.Add(hint);
            }
        }
        body.Spacing = 8;
        var bubble = new Border
        {
            Style = Design(onColor ? "ChirpOutgoing" : "ChirpIncoming"),
            HorizontalAlignment = row.Own ? HorizontalAlignment.Right : HorizontalAlignment.Left, Child = body
        };
        // Continuations keep a distinct, keyboard-accessible device and
        // recipient button, aligned in the gutter. Never merge snapshots.
        bool grouped = continuation && row.File == null && !failed && !pending;
        FrameworkElement message;
        if (grouped)
        {
            Label(info, $"{who}  ·  {time}  ·  " + T("发送时的设备与接收范围", "Devices and recipients at send time"));
            info.VerticalAlignment = VerticalAlignment.Center;
            var inline = Line(bubble, info);
            inline.ColumnSpacing = 8;
            ContinueMessage(cell, inline, info, row.Own ? null : snapshot["author"]);
            message = inline;
        }
        else
        {
            var byline = NameHeading(who, 14);
            byline.MaxLines = 1;
            var details = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            if (!row.Own) details.Children.Add(PlatformBadge(snapshot["author"], compact: true, subtle: true));
            if (pending)
            {
                var clockIcon = Glyph("\uE823", 13);
                clockIcon.Style = Design("ChirpToolIcon");
                details.Children.Add(clockIcon);
                details.Children.Add(Text(T("发送中", "Sending"), 12, "ChirpAccent"));
            }
            else details.Children.Add(Secondary(time, 12));
            details.Children.Add(info);
            var header = Line(byline, trailing: details);
            header.ColumnSpacing = 8;
            header.HorizontalAlignment = row.Own ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            var stack = Stack(header, bubble);
            stack.Spacing = 3;
            var portrait = row.Own ? null : Portrait(snapshot["author"], 28);
            if (portrait != null)
            {
                portrait.VerticalAlignment = VerticalAlignment.Top;
                var authorLine = Line(stack, portrait);
                authorLine.ColumnSpacing = 8;
                message = authorLine;
            }
            else message = stack;
            if (row.Own) bubble.CornerRadius = new CornerRadius(15, 4, 15, 15);
            // Avoid a clipped strip of the byline along the top edge.
            // Keep its layout slot and reveal it whenever the button has focus.
            bool clipped = false;
            void ShowByline() => header.Opacity = clipped && info.FocusState == FocusState.Unfocused ? 0 : 1;
            cell.PositionAtTop = offset =>
            {
                clipped = offset < -10;
                ShowByline();
                if (portrait != null)
                {
                    // Shift only the portrait. Changing the row height here
                    // would move the message the user is trying to read.
                    var top = clipped ? Math.Clamp(4 - offset!.Value, header.ActualHeight + 5,
                        Math.Max(header.ActualHeight + 5, stack.ActualHeight - 28)) : 0;
                    portrait.Translation = new System.Numerics.Vector3(0, (float)top, 0);
                }
            };
            info.GotFocus += (_, _) => ShowByline();
            info.LostFocus += (_, _) => ShowByline();
        }
        message.MaxWidth = 510;
        message.HorizontalAlignment = row.Own ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        message.Margin = new Thickness(row.Own ? 20 : 0, grouped ? 1 : 7, row.Own ? 0 : 8, 1);
        cell.Content = message;
        if (row.Sequence == enteringSequence)
        {
            // Consume once, so recycled cells and receipt updates do not move.
            enteringSequence = -1;
            if (followLatest && ChatVisible) Reveal(message, 6, 175);
        }
    }
    private void Repaint(ChatTimeline.Message row)
    {
        if (visibleCells.TryGetValue(row, out var cell)) RealizeMessage(row, cell);
    }
    private void DropChatView()
    {
        if (messages != null) messages.ItemsSource = null;
        messages = null;
        readingStart = null;
        enteringSequence = -1;
        ObserveScroll();
        composer = null;
        attach?.Flyout?.Hide();
        sendText = attach = latest = cancelUpload = findUpload = keepDraft = null;
        attachmentRestriction = null;
        awaitingLatest = false;
        latestArrivedUntil = 0;
        emptyTranscript = null;
        bytesLine = recentHint = latestText = emptyChatTitle = emptyChatHint = null;
        uploadJumpText = uploadJumpName = uploadJumpExtension = null;
        visibleCells.Clear();
        restoreButtons.Clear();
        fileCells.Clear();
        compositionTicket++;
        composing = scrolling = false;
    }
    private void ClearTranscript()
    {
        DropChatView();
        chat.Clear();
        ClearTransferUI();
        submitting = false;
        followLatest = true;
        composerAudience = composerRound = "";
    }
}
