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

    private static void ResetAttachmentScope()
    {
        StopAttachmentPreparation();
        attachmentRevision = clearingRevision = "";
        retiredRevisions.Clear();
        unavailableFiles.Clear();
        ClosePreviews();
    }

    private static void ClosePreviews(string? id = null)
    {
        foreach (var page in App.Pages)
            if (id is null || page.previewId == id) page.attachmentPreview?.Hide();
    }

    private static void RetireAttachments(string previous)
    {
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
        internal readonly StackPanel Details = new() { Spacing = 4 };
        internal readonly TextBlock Caption = Secondary("");
        internal readonly StackPanel Actions = new() { Spacing = 4 };
        internal (JsonNode? File, string Name, ImageSource? Image, bool Open)? LastDetails;
        internal (JsonNode? File, bool Open, bool Pause, bool Retry, bool Cancel, bool Cancelling)? LastActions;
    }
    private readonly Dictionary<string, AttachmentView> attachmentViews = new();

    private static void RefreshAttachment(string id)
    {
        var sending = SendingAttachment;
        foreach (var page in App.Pages) page.UpdateAttachmentView(id, sending);
    }

    private void UpdateAttachmentView(string id, bool sending)
    {
        if (!attachmentViews.TryGetValue(id, out var view)) return;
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
                var preview = new Image { Source = image, MaxHeight = 100, MaxWidth = 150, HorizontalAlignment = HorizontalAlignment.Left };
                if (open) preview.Tapped += async (_, _) => await Run(() => PreviewAttachment(id, name));
                view.Details.Children.Add(preview);
            }
            view.Details.Children.Add(Text(file is null ? name : name + " · " + Math.Ceiling(file.Num("size") / 1024d) + " KB"));
        }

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
        if (pause) buttons.Children.Add(ActionButton(T("暂停下载", "Pause download"), () => FileAction("pauseFile", id)));
        if (retry) buttons.Children.Add(ActionButton(state!.Mine ? T("重试上传", "Retry upload") : T("继续下载", "Resume download"), () => FileAction("resumeFile", id)));
        if (cancel) buttons.Children.Add(ActionButton(cancelling ? T("重试取消", "Retry cancellation") : T("取消上传", "Cancel upload"), () => CancelFile(id)));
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
        { Complete: true, Remote: "delivered" } => T("服务器副本已删除，本地仍可用", "Server copy removed. Local copy available."),
        { Complete: true, Remote: "expired" } => T("服务器副本已过期，本地仍可用", "Server copy expired. Local copy available."),
        { Complete: true } => T("已完成", "Complete"),
        { Remote: "delivered" or "expired", Cached: false } => T("附件已不可用", "File unavailable"),
        { Remote: "paused" } => T("发送方已暂停上传", "The sender paused the upload"),
        { Remote: "completed" } => T("附件可下载", "Available to download"),
        _ => T("等待上传完成", "Waiting for upload")
    };

    private void AddOpenActions(StackPanel content, JsonNode file)
    {
        var id = file.Str("id");
        var name = file.Str("name");
        if (file.Str("mimeType") is "image/jpeg" or "image/png" or "image/gif" or "image/webp" or "image/heic" or "image/heif")
            content.Children.Add(ActionButton(T("预览原图", "Preview image"), () => PreviewAttachment(id, name)));
        content.Children.Add(ActionButton(T("保存到文件夹", "Save to folder"), async () =>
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
