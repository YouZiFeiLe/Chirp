using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using System.Text.Json.Nodes;

namespace Chirp;

public sealed partial class MainPage
{
    private static string attachmentRevision = "";
    private static string clearingRevision = "";
    private static CancellationTokenSource? preparingAttachment;
    private static bool SendingAttachment => preparingAttachment is not null || transfers.Values.Any(t => t.Running && t.Operation == "upload");
    private static readonly HashSet<(string Revision, string Id)> cancellationRequests = new();
    private static void StopAttachmentPreparation()
    {
        var previous = preparingAttachment;
        preparingAttachment = null;
        previous?.Cancel();
    }
    private static readonly HashSet<string> retiredRevisions = new();
    private static readonly HashSet<string> unavailableFiles = new();
    private ContentDialog? attachmentPreview;
    private string previewId = "";

    private static bool AttachmentCurrent(string entry, string revision) =>
        entry.Length != 0 && revision.Length != 0 && entry == ownEntry && revision == attachmentRevision && clearingRevision.Length == 0;
    private static bool AttachmentCurrent(JsonNode? data) => AttachmentCurrent(data.Str("entry"), data.Str("revision"));

    private void ApplyAttachmentScope(JsonNode? room)
    {
        var next = room.Str("cacheRevision");
        if (next.Length == 0 || retiredRevisions.Contains(next) || clearingRevision.Length != 0) return;
        var replaced = attachmentRevision.Length != 0 && attachmentRevision != next;
        if (replaced) RetireAttachments(attachmentRevision);
        attachmentRevision = next;
        if (replaced) DrawMessages();
    }

    private void ResetAttachmentScope()
    {
        ResetDeliveries();
        StopAttachmentPreparation();
        attachmentRevision = clearingRevision = "";
        retiredRevisions.Clear();
        unavailableFiles.Clear();
        ClosePreviews();
    }

    private void ClosePreviews(string? id = null)
    {
        if (id is null || previewId == id) attachmentPreview?.Hide();
    }

    private void RetireAttachments(string previous)
    {
        ResetDeliveries();
        StopAttachmentPreparation();
        if (previous.Length != 0) retiredRevisions.Add(previous);
        ClosePreviews();
        thumbnails.Clear();
        transfers.Clear();
        unavailableFiles.Clear();
        transcript.RemoveFiles();
    }

    private async Task<bool> ClearAttachmentCache(string entry, string revision)
    {
        if (entry.Length == 0 && revision.Length == 0 && ownEntry.Length == 0 && call is null)
        {
            await Rpc("clearCache", new { entry, revision });
            return true;
        }
        if (!AttachmentCurrent(entry, revision)) return false;
        clearingRevision = revision;
        StopAttachmentPreparation();
        ClosePreviews();
        try
        {
            var result = await Rpc("clearCache", new { entry, revision });
            if (entry == ownEntry && clearingRevision == revision)
            {
                RetireAttachments(revision);
                attachmentRevision = result.Str("revision");
            }
            return entry == ownEntry && result.Str("revision") == attachmentRevision;
        }
        finally
        {
            if (clearingRevision == revision) clearingRevision = "";
            DrawMessages();
        }
    }

    private void ApplyTransfer(JsonNode? update)
    {
        if (update is null || !AttachmentCurrent(update)) return;
        var id = update.Str("id");
        if (id.Length == 0) return;
        var last = transfers.GetValueOrDefault(id) ?? new AttachmentStatus("", false);
        var state = last.Apply(update);
        if (ReferenceEquals(last, state)) return;
        var wasSending = SendingAttachment;
        transfers[id] = state;
        if (state.Error == "MAINTENANCE_ACTIVE") RefreshAfterRejection(state.Error);
        if (state.Terminal)
        {
            unavailableFiles.Add(id); ClosePreviews(id); thumbnails.Remove(id);
        }
        var added = state.Mine && transcript.BeginUpload(id);
        if (added || wasSending != SendingAttachment) DrawMessages(followLocal: added);
        else RefreshAttachment(id);
    }

    private Task<JsonNode?> FileAction(string op, string id) =>
        Rpc(op, new { id, entry = ownEntry, revision = attachmentRevision });

    private async Task CancelFile(string id)
    {
        if (!transfers.TryGetValue(id, out var state) || !state.CanCancel) return;
        var request = (attachmentRevision, id);
        if (!cancellationRequests.Add(request)) return;
        RefreshAttachment(id);
        try { await FileAction("cancelFile", id); }
        finally { cancellationRequests.Remove(request); RefreshAttachment(id); }
    }

    private sealed class AttachmentView(ChatTimeline.Message message)
    {
        internal readonly ChatTimeline.Message Message = message;
        internal readonly StackPanel Details = new() { Spacing = 6 };
        internal readonly ProgressBar Progress = new() { Minimum = 0, Maximum = 100, Visibility = Visibility.Collapsed };
        internal readonly TextBlock Caption = Secondary("", 12);
        internal readonly StackPanel DeliveryPanel = new() { Spacing = 4, Visibility = Visibility.Collapsed };
        internal readonly TextBlock DeliveryLine = Secondary("", 12);
        internal readonly ActionWrapPanel Actions = new();
        internal (JsonNode? File, string Name, ImageSource? Image, bool Open)? LastDetails;
        internal (JsonNode? File, bool Open, bool Pause, bool Retry, bool Cancel, bool Cancelling)? LastActions;
    }
    private readonly Dictionary<string, AttachmentView> attachmentViews = new();

    private static string FormatAttachmentSize(long bytes)
    {
        if (bytes < 1024) return $"{Math.Max(0, bytes)} B";
        if (bytes < 1024 * 1024) return $"{Math.Ceiling(bytes / 1024d):N0} KB";
        return $"{bytes / (1024d * 1024d):F1} MB";
    }

    private Button CompactFileButton(string label, string glyph, Func<Task> action)
    {
        var btn = ActionButton(label, action, glyph: glyph);
        btn.MinHeight = 30;
        btn.Padding = new Thickness(9, 4, 9, 4);
        btn.FontSize = 12;
        return btn;
    }

    private void RefreshAttachment(string id) => UpdateAttachmentView(id, SendingAttachment);

    private void UpdateAttachmentView(string id, bool sending)
    {
        if (!attachmentViews.TryGetValue(id, out var view)) return;
        UpdateDeliveryView(id, view);
        var file = view.Message.File;
        var state = transfers.GetValueOrDefault(id);
        var name = file?.Str("name") ?? state?.Name ?? "";
        var image = thumbnails.GetValueOrDefault(id);
        var open = file is not null && state?.CanOpen == true && !unavailableFiles.Contains(id) && AttachmentCurrent(ownEntry, attachmentRevision);
        var details = (file, name, image, open);
        if (view.LastDetails != details)
        {
            view.LastDetails = details;
            view.Details.Children.Clear();
            if (image is not null)
            {
                var preview = new Image { Source = image, MaxHeight = 140, MaxWidth = 210, Stretch = Stretch.Uniform };
                var frame = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    BorderBrush = ThemeBrush("EdgeBrush"),
                    BorderThickness = new Thickness(1),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Child = preview
                };
                if (open)
                {
                    frame.Tapped += async (_, _) => await Run(() => PreviewAttachment(id, name));
                    ToolTipService.SetToolTip(frame, T("点击预览原图", "Click to preview image"));
                }
                view.Details.Children.Add(frame);
            }
            var isImage = file?.Str("mimeType") is "image/jpeg" or "image/png" or "image/gif" or "image/webp" or "image/heic" or "image/heif";
            var fileIcon = Glyph(isImage || image is not null ? "\uEB9F" : "\uE7C3", 16);
            fileIcon.Style = Design("ChirpBrandIcon");
            var iconBox = new Border
            {
                Background = ThemeBrush("PanelBrush"),
                BorderBrush = ThemeBrush("EdgeBrush"),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Width = 34, Height = 34,
                VerticalAlignment = VerticalAlignment.Center,
                Child = fileIcon
            };
            var title = Text(name.Length > 0 ? name : T("附件", "Attachment"), 13.5, "ChirpHeading");
            title.MaxLines = 2;
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            var meta = Stack(title);
            meta.Spacing = 1;
            if (file is not null) meta.Children.Add(Secondary(FormatAttachmentSize(file.Num("size")), 11.5));
            view.Details.Children.Add(Line(meta, iconBox));
        }

        if (state is { Running: true })
        {
            view.Progress.Visibility = Visibility.Visible;
            var indeterminate = state.Operation == "export" || (state.Operation == "download" && state.Progress >= 100);
            view.Progress.IsIndeterminate = indeterminate;
            if (!indeterminate) view.Progress.Value = Math.Clamp(state.Progress, 0, 100);
        }
        else view.Progress.Visibility = Visibility.Collapsed;

        var caption = state is null ? "" : TransferCaption(state);
        if (view.Caption.Text != caption) view.Caption.Text = caption;
        view.Caption.Visibility = Visible(caption.Length != 0);
        var pause = state?.CanPause == true;
        var retry = state?.CanRetry == true && (!state.Mine || !sending);
        var cancel = state?.CanCancel == true && !cancellationRequests.Contains((attachmentRevision, id));
        var cancelling = state?.Cancelling == true;
        var actions = (file, open, pause, retry, cancel, cancelling);
        if (view.LastActions == actions) return;
        view.LastActions = actions;
        var buttons = view.Actions;
        buttons.Children.Clear();
        if (open) AddOpenActions(buttons, file!);
        if (pause) buttons.Children.Add(CompactFileButton(T("暂停下载", "Pause"), "\uE769", () => FileAction("pauseFile", id)));
        if (retry) buttons.Children.Add(CompactFileButton(state!.Mine ? T("重试上传", "Retry upload") : T("继续下载", "Resume"), "\uE72C", () => FileAction("resumeFile", id)));
        if (cancel) buttons.Children.Add(CompactFileButton(cancelling ? T("重试取消", "Retry cancel") : T("取消上传", "Cancel"), "\uE711", () => CancelFile(id)));
        buttons.Visibility = Visible(buttons.Children.Count != 0);
    }

    private string TransferCaption(AttachmentStatus t) => t switch
    {
        { Terminal: true, Remote: "cancelled" } => T("发送方已取消附件", "The sender cancelled the attachment"),
        { Terminal: true } => t.Error.Length > 0 ? ErrorText(t.Error) : T("附件已不可用", "File unavailable"),
        { Cancelling: true } => T("正在确认取消", "Confirming cancellation"),
        { Running: true, Network: "paused" } => T("语音优先，传输已暂停", "Transfer paused for voice"),
        { Running: true, Network: "constrained" } => T("语音优先，正在低速传输", "Transferring at a reduced rate for voice"),
        { Running: true, Operation: "export" } => T("正在保存到文件夹", "Saving to folder"),
        { Running: true, Operation: "download", Progress: 100 } => T("正在验证附件", "Verifying attachment"),
        { Running: true } => (t.Operation == "upload" ? T("上传", "Uploading") : T("下载", "Downloading")) + " " + t.Progress + "%",
        { Error: "ATTACHMENT_PAUSED" } => T("下载已暂停", "Download paused"),
        { Error.Length: > 0 } => ErrorText(t.Error),
        { Complete: true, Remote: "delivered" } => T("分发已结束，本地仍可用", "Delivery ended. Available on this device."),
        { Complete: true, Remote: "expired" } => T("服务器副本已过期，本地仍可用", "Server copy expired. Local copy available."),
        { Complete: true } => T("已完成", "Complete"),
        { Remote: "delivered" or "expired", Cached: false } => T("附件已不可用", "File unavailable"),
        { Remote: "paused" } => T("发送方已暂停上传", "The sender paused the upload"),
        { Remote: "completed" } => T("附件可下载", "Available to download"),
        _ => T("等待上传完成", "Waiting for upload")
    };

    private void AddOpenActions(ActionWrapPanel content, JsonNode file)
    {
        var id = file.Str("id");
        var name = file.Str("name");
        if (file.Str("mimeType") is "image/jpeg" or "image/png" or "image/gif" or "image/webp" or "image/heic" or "image/heif")
            content.Children.Add(CompactFileButton(T("预览原图", "Preview"), "\uE8B9", () => PreviewAttachment(id, name)));
        content.Children.Add(CompactFileButton(T("保存到文件夹", "Save"), "\uE792", async () =>
        {
            var entry = ownEntry; var revision = attachmentRevision;
            var ready = await Rpc("prepareExport", new { id, entry, revision });
            if (closed || !AttachmentCurrent(ready) || unavailableFiles.Contains(id)) return;
            var folder = await LogPicker("exportAttachment", () => Dialogs.Folder(Owner));
            if (closed || folder is null || !AttachmentCurrent(entry, revision) || unavailableFiles.Contains(id)) return;
            await Rpc("download", new { id, entry, revision, path = Path.Combine(folder, ready.Str("name")) });
        }));
    }

    private static async Task<Microsoft.UI.Xaml.Media.Imaging.SoftwareBitmapSource> DecodeAttachmentForDisplay(byte[] bytes, int side)
    {
        using var bitmap = await Images.AttachmentImage(bytes, side);
        var source = new Microsoft.UI.Xaml.Media.Imaging.SoftwareBitmapSource();
        await source.SetBitmapAsync(bitmap);
        return source;
    }

    private async Task PreviewAttachment(string id, string name)
    {
        using var screen = LogScreen("attachmentPreview");
        var entry = ownEntry; var revision = attachmentRevision;
        var result = await FileAction("previewFile", id);
        if (closed || !AttachmentCurrent(entry, revision) || !AttachmentCurrent(result) || unavailableFiles.Contains(id)) return;
        var bytes = Convert.FromBase64String(result.Str("file"));
        var view = new Image { MaxWidth = 920, MaxHeight = 640 };
        try { view.Source = await DecodeAttachmentForDisplay(bytes, 2048); }
        finally { Array.Clear(bytes); }
        if (closed || !AttachmentCurrent(entry, revision) || unavailableFiles.Contains(id)) return;
        var dialog = Dialogs.Box(XamlRoot, name, view, T("关闭", "Close"));
        previewId = id; attachmentPreview = dialog;
        try { await dialog.ShowAsync(); }
        finally { view.Source = null; attachmentPreview = null; previewId = ""; }
    }
}
