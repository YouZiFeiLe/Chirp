using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Chirp;

public sealed partial class MainPage
{
    private bool composing;
    private int compositionRevision;

    private void BeforeDraftChange(TextBox sender, TextBoxBeforeTextChangingEventArgs e)
    {
        if (DesktopText.FitsDraft(DesktopText.WireText(e.NewText))) return;
        e.Cancel = true; Show(() => SharedCopy.Error("CLIENT_CHAT_TEXT_TOO_LONG", english), InfoBarSeverity.Warning);
    }
    private void DraftChanged(object sender, TextChangedEventArgs e)
    {
        var value = DesktopText.WireText(Draft.Text);
        if (value == transcript.Draft) return;
        if (value.Length == 0 || transcript.Draft.Length == 0) LogUI(value.Length == 0 ? "clearDraft" : "compose");
        transcript.Draft = value;
        UpdateSendButton();
        UpdateRestoreButtons();
    }
    private readonly Dictionary<ChatTimeline.Message, Button> restoreButtons = new();
    private void UpdateRestoreButtons() { foreach (var button in restoreButtons.Values) button.IsEnabled = transcript.Draft.Length == 0; }
    private void UpdateSendButton() => SendChat.IsEnabled = !routeSuspended && call.Bool("ready") && transcript.CanSend;
    private void SynchronizeDraft()
    {
        if (DesktopText.WireText(Draft.Text) != transcript.Draft) Draft.Text = transcript.Draft;
        UpdateSendButton();
        UpdateRestoreButtons();
    }
    private void CompositionStarted(TextBox sender, TextCompositionStartedEventArgs e) { compositionRevision++; composing = true; }
    private void CompositionEnded(TextBox sender, TextCompositionEndedEventArgs e)
    {
        var revision = compositionRevision;
        DispatcherQueue.TryEnqueue(() => { if (compositionRevision == revision) composing = false; });
    }
    private void ResetDraft()
    {
        restoreButtons.Clear();
        SynchronizeDraft();
    }
    private static ScrollViewer? FindScroller(DependencyObject root)
    {
        if (root is ScrollViewer scroll) return scroll;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            if (FindScroller(VisualTreeHelper.GetChild(root, i)) is { } child) return child;
        return null;
    }
    private bool followChatEnd = true;
    private bool chatScrollQueued;
    private ScrollViewer? chatScroller;
    private long chatExtentToken;
    private ScrollViewer? ObserveChatScroller()
    {
        var scroll = FindScroller(Messages);
        if (chatScroller == scroll) return scroll;
        if (chatScroller is not null)
        {
            chatScroller.ViewChanging -= ChatViewChanging;
            chatScroller.UnregisterPropertyChangedCallback(ScrollViewer.ScrollableHeightProperty, chatExtentToken);
        }
        chatScroller = scroll;
        if (scroll is not null)
        {
            scroll.ViewChanging += ChatViewChanging;
            // Virtualized rows can settle on a new height after the initial append or scroll.
            chatExtentToken = scroll.RegisterPropertyChangedCallback(ScrollViewer.ScrollableHeightProperty,
                (_, _) => { if (followChatEnd) QueueChatEnd(); });
        }
        return scroll;
    }
    private void ChatViewChanging(object? sender, ScrollViewerViewChangingEventArgs args)
    {
        // Compare the requested position with the extent before virtualization adjusts it.
        // Ignore temporary offsets while following an append that also trimmed the oldest row.
        if (!chatScrollQueued && sender is ScrollViewer scroll)
            followChatEnd = scroll.ScrollableHeight - args.FinalView.VerticalOffset <= 16;
    }
    private void ChatViewportResized(object sender, SizeChangedEventArgs args)
    {
        if (args.NewSize.Height > 0 && Messages.Items.Count != 0 && followChatEnd) QueueChatEnd();
    }
    private void QueueChatEnd()
    {
        if (chatScrollQueued || ChatPanel.Visibility != Visibility.Visible) return;
        // Coalesce a burst of messages and scroll once, after the list measures its new extent.
        chatScrollQueued = DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            chatScrollQueued = false;
            if (!closed && followChatEnd && ChatPanel.Visibility == Visibility.Visible &&
                ObserveChatScroller() is { } scroll && scroll.ScrollableHeight > scroll.VerticalOffset)
                scroll.ChangeView(null, scroll.ScrollableHeight, null, true);
        });
    }
    private async Task ShowPendingSend(ChatTimeline.Message row, Border gutter)
    {
        // Fast acknowledgements should never flash a progress indicator.
        await Task.Delay(350);
        if (closed || row.Status != ChatTimeline.Delivery.Sending || !messageViews.ContainsKey(row)) return;
        var progress = new ProgressRing { Width = 16, Height = 16, IsActive = true };
        Label(progress, T("正在发送…", "Sending…"));
        gutter.Child = progress;
    }
    private void AddSendFailure(StackPanel content, ChatTimeline.Message row)
    {
        var failedRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, HorizontalAlignment = HorizontalAlignment.Right };
        var warnIcon = Glyph("\uE7BA", 12);
        warnIcon.Foreground = ThemeBrush("WarningBrush");
        var failedLabel = Text(T("发送失败", "Failed to send"), 12);
        failedLabel.Foreground = ThemeBrush("WarningBrush");
        failedRow.Children.Add(warnIcon);
        failedRow.Children.Add(failedLabel);
        content.Children.Add(failedRow);
        var restore = ActionButton(T("恢复到草稿", "Restore to draft"), () =>
        {
            if (transcript.Restore(row, ownEntry))
            {
                LogUI("restoreDraft");
                SynchronizeDraft();
            }
            return Task.CompletedTask;
        }, glyph: "\uE7A7");
        restore.MinHeight = 30;
        restore.Padding = new Thickness(10, 4, 10, 4);
        restore.FontSize = 12;
        restore.HorizontalAlignment = HorizontalAlignment.Right;
        restore.IsEnabled = transcript.Draft.Length == 0;
        restoreButtons[row] = restore;
        content.Children.Add(restore);
    }
    private bool FinishSend(ChatTimeline.Message row, bool succeeded)
    {
        if (!transcript.Finish(row, succeeded)) return false;
        if (messageViews.TryGetValue(row, out var view) && view.FinishSend is { } finish)
        {
            finish();
            messageViews[row] = view with { FinishSend = null };
        }
        UpdateSendButton();
        return true;
    }
    private async Task SendDraft()
    {
        if (composing || routeSuspended || !call.Bool("ready") || transcript.Begin(ownEntry, T("你", "You")) is not { } row) return;
        SynchronizeDraft();
        DrawMessages(followLocal: true);
        try
        {
            await Rpc("chat", new { entry = row.Entry, group = call.Str("group"), text = row.Text });
        }
        catch { if (FinishSend(row, false)) throw; return; }
        FinishSend(row, true);
    }
}
