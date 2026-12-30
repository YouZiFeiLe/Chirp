using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Chirp;

public sealed partial class MainPage
{
    private bool pickingFile;
    private int cacheGeneration;
    private readonly Dictionary<ChatTimeline.Message, FileElements> fileCells = new();
    private readonly SemaphoreSlim thumbnailSlots = new(2);
    private sealed record FileElements(TextBlock Status, TextBlock Receipt, ProgressBar Progress, StackPanel Commands)
    {
        internal string LastActions = "";
        internal Image? Thumbnail;
        internal Button? OpenThumbnail;
        internal readonly TextBlock Expiry = Secondary("");
        internal readonly TextBlock Export = Text("", 13, "ChirpAccent");
        internal readonly TextBlock Percentage = Text("", 14, "ChirpAccent");
        internal readonly ProgressRing Preparing = new()
        {
            Width = 16, Height = 16, IsActive = false, VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed, Margin = new Thickness(0, 0, 7, 0)
        };
        internal readonly TextBlock Hint = Secondary("");
        internal readonly Grid More = new() { VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        internal Control? Save;
        internal long LastExpiryTick;
    }
    private static string MimeType(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".jpg" or ".jpeg" or ".jpe" or ".jfif" or ".pjp" or ".pjpeg" => "image/jpeg",
        ".png" => "image/png", ".gif" => "image/gif", ".webp" => "image/webp",
        ".heif" => "image/heif", ".heic" or ".hif" => "image/heic", _ => "application/octet-stream"
    };
    private static bool LocalSelection(string path) =>
        Path.IsPathFullyQualified(path) && path.Length > 3 && char.IsAsciiLetter(path[0]) &&
        path[1] == ':' && path[2] == '\\' && !path.AsSpan(2).Contains(':') &&
        (File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) == 0;

    private FlyoutBase AttachmentFlyout(bool hasRecipients)
    {
        if (!hasRecipients)
        {
            var hint = Identify(Text(T("其他成员加入后才能发送附件。", "You can send attachments once another member joins.")), "AttachmentHint");
            hint.MaxWidth = 254;
            return new Flyout { Content = hint, Placement = FlyoutPlacementMode.TopEdgeAlignedLeft };
        }
        var picker = new MenuFlyout
        {
            Placement = FlyoutPlacementMode.TopEdgeAlignedLeft,
            MenuFlyoutPresenterStyle = Design("ChirpAttachmentMenu")
        };
        void Add(string caption, string glyph, bool photos)
        {
            var item = Identify(new MenuFlyoutItem { Text = caption, Icon = Glyph(glyph), MinHeight = 40 }, photos ? "ChoosePhoto" : "ChooseFile");
            item.Click += async (_, _) => await Run(() => PickFile(photos));
            picker.Items.Add(item);
        }
        Add(T("选择照片", "Choose a photo"), "\uEB9F", true);
        Add(T("选择文件", "Choose a file"), "\uE8A5", false);
        return picker;
    }
    private async Task PickFile(bool photos)
    {
        // The last peer can leave while the menu is open.
        var access = ChatAccessNow;
        if (pickingFile || !Online || !access.CanSend || !access.HasRecipients || access.Audience != composerAudience ||
            chat.Pending != null || chat.SendingFile) return;
        var owner = sessionNumber;
        var entry = Entry;
        var audience = access.Audience;
        var maintenance = (lobby?["maintenance"]).Num("revision");
        int version = cacheGeneration;
        void Check()
        {
            RequireEntry(entry, owner);
            var status = lobby?["maintenance"];
            if (status.Bool("active") || maintenance != status.Num("revision")) throw new IOException("MAINTENANCE");
            if (version != cacheGeneration) throw new IOException("ATTACHMENT_UNAVAILABLE");
            var current = ChatAccessNow;
            if (call.Str("audience") != audience || !current.HasRecipients) throw new IOException("RECIPIENTS_CHANGED");
            if (!current.CanSend) throw new IOException("CONTENT_PAUSED");
            if (chat.SendingFile || chat.Pending != null) throw new IOException("ATTACHMENT_BUSY");
        }
        pickingFile = true;
        UpdateComposer();
        try
        {
            Check();
            var cache = await Rpc("cache", new { entry });
            Check();
            var epoch = cache.Num("epoch");
            var path = await Dialogs.Open(Owner, photos
                ? [".jpg", ".jpeg", ".png", ".heif", ".heic", ".webp", ".gif", ".jpe", ".jfif", ".hif", ".pjp", ".pjpeg"]
                : ["*"], commitButtonText: T("发送", "Send"));
            if (path == null) return;
            Check();
            protocol?.Notify("logs", new { action = photos ? "selectPhoto" : "selectFile" });
            if (!LocalSelection(path)) throw new IOException("ATTACHMENT_INVALID");
            // Hold a read-only share until the engine opens the selected file.
            // The thumbnail and the encrypted stream must refer to the same file.
            using var source = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            long size = source.Length;
            if (size > 100L * 1024 * 1024) throw new IOException("FILE_TOO_LARGE");
            var mime = size <= 20L << 20 ? MimeType(path) : "application/octet-stream";
            byte[]? data = null;
            try
            {
                if (mime.StartsWith("image/", StringComparison.Ordinal))
                {
                    try { data = await Images.Thumbnail(path); }
                    catch (Exception e) when (e is not OperationCanceledException) { mime = "application/octet-stream"; }
                }
                Check();
                await Rpc("sendFile", new { entry, audience, epoch, maintenance, path, mime, data });
            }
            finally { if (data != null) CryptographicOperations.ZeroMemory(data); }
        }
        finally
        {
            if (entry == Entry)
            {
                pickingFile = false;
                UpdateComposer();
            }
        }
    }
    private void TransferUpdated(JsonNode update)
    {
        if (chat.UpdateFile(update) is not { } row) return;
        if (fileCells.TryGetValue(row, out var view)) UpdateFileCard(row, view);
        if (update.Bool("owner")) UpdateComposer();
    }
    private FrameworkElement FileCard(ChatTimeline.Message row)
    {
        var file = row.File!;
        var name = Heading(file.Str("name"), 15);
        name.IsTextSelectionEnabled = true;
        var icon = file.Bool("image") ? "\uEB9F" : Path.GetExtension(file.Str("name")).ToLowerInvariant() switch
        {
            ".mp3" or ".m4a" or ".wav" or ".flac" or ".aac" or ".ogg" => "\uE8D6",
            ".mp4" or ".mov" or ".mkv" or ".webm" => "\uE8B2",
            ".pdf" or ".txt" or ".md" or ".json" or ".csv" or ".log" => "\uE8A5",
            _ => "\uE7C3"
        };
        var fileInfo = Stack(name, Secondary(Bytes(file.Num("size"))));
        fileInfo.Spacing = 2;
        var tile = Tile(icon, file.Bool("image") ? Tone.Iris : Tone.Amber);
        if (row.Cleared)
        {
            tile.Style = Design("ChirpInset");
            if (tile.Child is FontIcon image) image.Style = Design("ChirpQuietIcon");
            return Stack(Line(fileInfo, tile), Secondary(file.Bool("image") ?
                T("临时副本已清理，无法预览图片。", "Temporary copy cleared. Photo preview unavailable.") :
                T("临时副本已清理，无法再另存。", "Temporary copy cleared. Saving is no longer available.")));
        }
        var status = Text("");
        var receipt = Secondary("");
        var progress = new ProgressBar { Maximum = 1, Height = 5 };
        Label(progress, T("附件传输进度", "File transfer progress"));
        var commands = Stack();
        if (row.Own) commands.Loaded += (_, _) => UpdateUploadShortcut();
        var view = fileCells[row] = new FileElements(status, receipt, progress, commands);
        var title = Line(fileInfo, tile, view.More);
        title.ColumnSpacing = 9;
        var state = Line(status, view.Preparing, view.Percentage);
        state.ColumnSpacing = 0;
        view.Percentage.Margin = new Thickness(7, 0, 0, 0);
        var box = Stack(title, state, progress, view.Hint, view.Expiry, receipt, commands, view.Export);
        box.Spacing = 7;
        box.MinWidth = 220;
        if (file.Bool("thumbnail") && file.Bool("image"))
        {
            var thumbnail = view.Thumbnail = new Image { MaxHeight = 142, MaxWidth = 200, Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Left };
            var open = view.OpenThumbnail = Identify(ActionButton(T("查看图片", "View image"), () => PreviewImage(row)),
                $"ChatThumbnail{row.Sequence}");
            open.Content = thumbnail;
            open.CornerRadius = new CornerRadius(9);
            open.Padding = new Thickness(3);
            Label(open, T("查看图片", "View image"));
            thumbnail.Loaded += async (_, _) =>
            {
                if (thumbnail.Source != null || !fileCells.TryGetValue(row, out var current) || current != view) return;
                await thumbnailSlots.WaitAsync();
                try
                {
                    if (row.Cleared || !thumbnail.IsLoaded || file.Str("entry") != Entry || !row.File.Bool("thumbnail")) return;
                    var image = await DecodeFile(row, true);
                    if (thumbnail.IsLoaded && !row.Cleared && file.Str("entry") == Entry && row.File.Bool("thumbnail") &&
                        fileCells.TryGetValue(row, out var active) && active == view && thumbnail.Source == null) thumbnail.Source = image;
                    else image.Dispose();
                }
                catch (Exception) { open.Visibility = Visibility.Collapsed; }
                finally { thumbnailSlots.Release(); }
            };
            thumbnail.Unloaded += (_, _) => ReleaseThumbnail(thumbnail);
            box.Children.Insert(1, open);
        }
        UpdateFileCard(row, view);
        return box;
    }
    private static void ReleaseThumbnail(Image thumbnail)
    {
        if (thumbnail.Source is SoftwareBitmapSource source)
        {
            thumbnail.Source = null;
            source.Dispose();
        }
    }
    private string TransferText(JsonNode file)
    {
        var stateName = file.Str("state");
        var phase = file.Str("phase");
        if (phase == "cancelled" && file.Str("problem") == "MAINTENANCE") return T("维护开始，已停止准备文件", "Maintenance started. Preparation stopped.");
        if (stateName == "cancelled" || phase == "cancelled") return file.Bool("owner") ?
            T("发送已取消", "Upload cancelled") : T("文件传输已取消", "File transfer cancelled");
        if (stateName == "expired")
            return file.Bool("cached") ? T("本机可用", "Available locally") : T("文件已过期", "File expired");
        if (stateName == "delivered") return file.Bool("cached") ?
            T("分发已结束 · 本机可用", "Distribution ended · Available locally") : T("分发已结束", "Distribution ended");
        if (phase == "waiting" && stateName == "paused") return T("对方已暂停上传", "Sender paused the upload");
        if (phase == "waiting" && stateName != "completed") return T("等待对方上传完成", "Waiting for upload");
        if (phase is "uploading" or "downloading" && file.Num("rate") == 0) return T("通话优先，传输暂缓", "Transfer on hold for the call");
        return phase switch
        {
            "waiting" => T("排队下载中", "Queued for download"),
            "encrypting" => T("正在准备文件", "Preparing file"),
            "reserving" => T("正在准备上传", "Preparing upload"),
            "uploading" => T("上传中", "Uploading"),
            "downloading" => T("下载中", "Downloading"),
            "confirming" => T("本机可用", "Available locally"),
            "paused" => file.Bool("owner") ? T("已暂停上传", "Upload paused") : T("已暂停下载", "Download paused"),
            "ready" => file.Bool("owner") ? T("已上传", "Uploaded") : T("已校验 · 本机可用", "Verified · Available locally"),
            "missed" => file.Bool("owner") ? T("文件未发出", "File not sent") : T("未能接收附件", "Attachment missed"),
            "failed" => file.Bool("owner") ? T("上传未完成", "Upload incomplete") : T("下载未完成", "Download incomplete"),
            "receiptPending" => T("本机可用", "Available locally"),
            "cancelPending" => T("尚未确认取消", "Cancellation unconfirmed"),
            _ => T("传输中断", "Transfer interrupted")
        };
    }
    private string TransferHint(JsonNode file)
    {
        bool cached = file.Bool("cached");
        bool owner = file.Bool("owner");
        var problem = file.Str("problem");
        var phase = file.Str("phase");
        var remote = file.Str("state");
        if (remote == "expired" && cached)
            return T("服务器副本已过期，请在离房前另存。", "The server copy expired. Save a copy before leaving.");
        if (remote is "expired" or "delivered")
            return cached ? T("离房前请另存需要的文件。", "Save a copy before leaving.") :
                owner ? T("如需再次发送，请重新选择文件。", "Select the file again to resend it.") :
                    T("如需下载，请让对方重新发送。", "Ask the sender to resend it for download.");
        if (remote == "cancelled" || phase == "cancelled")
            return owner ? "" : T("如果还需要，请对方重新发送。", "Ask the sender to resend it if you still need it.");
        if (phase == "missed")
        {
            if (problem == "ATTACHMENT_QUOTA")
                return owner ? T("附件空间不足。腾出空间后再发。", "Not enough space for this file. Free up space and try again.") :
                    T("附件空间不足。腾出空间后，请对方重发。", "Not enough space. Free up space and ask the sender to try again.");
            if (problem == "ATTACHMENT_CACHE_FAILED")
                return owner ? T("请检查附件缓存，再重新选择文件。", "Check the attachment cache and select the file again.") :
                    T("请检查附件缓存，再让对方重发。", "Check the attachment cache and ask the sender to try again.");
            return owner ? T("请重新选择文件。", "Select the file again.") : T("请让发送者核对名单后重发。", "Ask the sender to check the recipients and try again.");
        }
        if (phase == "waiting")
            return remote == "completed" ? T("空闲后自动下载，也可以立即尝试。", "Downloads when a slot opens. You can also try now.") :
                T("上传完成后会自动排队下载。", "Queues automatically when the upload finishes.");
        if (phase is "downloading" or "uploading" && file.Num("rate") == 0)
            return T("通话稳定后会自动继续。", "Resumes when the call stabilizes.");
        if (phase == "failed" && problem is "" or "REQUEST_FAILED")
            return T("请检查网络后重试。", "Check your connection and try again.");
        if (phase == "confirming") return T("正在通知发送者。", "Sending a receipt to the sender.");
        if (phase == "receiptPending") return file.Bool("running") ?
            T("正在重发回执。", "Resending receipt.") :
            T("回执还未确认，无需重新下载。", "Receipt pending. No need to download again.");
        if (problem != "") return Error(problem);
        if (phase == "ready" && cached && !owner)
            return T("另存后，离开房间也能保留。", "Save a copy to keep it after leaving.");
        return "";
    }
    private string ReceiptSummary(JsonNode? counts) => counts == null ? "" :
        T($"已收回执 {counts.Num("Received")}  ·  等待 {counts.Num("Pending")}  ·  跳过 {counts.Num("Skipped")}",
            $"Receipts {counts.Num("Received")}  ·  Waiting {counts.Num("Pending")}  ·  Skipped {counts.Num("Skipped")}");
    private void RefreshFileExpiry()
    {
        if (messages is not { IsLoaded: true } || section != "stage" || stageColumns?.RightVisible != true) return;
        var now = UnixNow;
        foreach (var (row, view) in fileCells)
            if (view.LastExpiryTick != now && view.Expiry.Visibility == Visibility.Visible && row.File is { } file)
                UpdateExpiry(view, file, now);
    }
    private void UpdateExpiry(FileElements view, JsonNode file, long now)
    {
        var expires = file.Num("expires");
        view.LastExpiryTick = now;
        bool show = expires > 0 && file.Str("state") is not ("cancelled" or "delivered" or "expired") &&
            file.Str("phase") is not ("cancelled" or "missed");
        view.Expiry.Visibility = Visible(show);
        if (!show) return;
        var remaining = Math.Max(0, expires - now);
        if (remaining > 0 && file.Bool("owner") && file.Str("state") == "paused" && file.Str("phase") == "failed")
        {
            view.Expiry.Text = T($"请在 {remaining / 60} 分 {remaining % 60:00} 秒内重试上传", $"Retry upload within {remaining / 60} min {remaining % 60:00} s");
            return;
        }
        view.Expiry.Text = remaining <= 0 ? T("已到有效期，等待服务器更新", "Expiry reached. Waiting for an update.") :
            remaining < 60 ? T($"服务器副本 {remaining} 秒后过期", $"Server copy expires in {remaining} s") :
            T($"服务器副本 {remaining / 60} 分 {remaining % 60:00} 秒后过期", $"Server copy expires in {remaining / 60} min {remaining % 60:00} s");
    }
    private void UpdateExport(ChatTimeline.Message row)
    {
        if (!fileCells.TryGetValue(row, out var view)) return;
        if (view.Save != null) view.Save.IsEnabled = !row.Saving;
        view.Export.Visibility = Visible(row.Saving || row.Saved);
        view.Export.Text = row.Saving ? T("正在保存…", "Saving…") : row.Saved ?
            T("已保存到所选文件夹", "Saved to the selected folder") : "";
    }
    private void UpdateFileCard(ChatTimeline.Message row, FileElements view)
    {
        if (row.Cleared || row.File is not { } file) return;
        if (!file.Bool("thumbnail") && view.Thumbnail is { } thumbnail)
        {
            if (view.OpenThumbnail != null) view.OpenThumbnail.Visibility = Visibility.Collapsed;
            ReleaseThumbnail(thumbnail);
        }
        var phase = file.Str("phase");
        var remote = file.Str("state");
        var owner = file.Bool("owner");
        var running = file.Bool("running");
        var cached = file.Bool("cached");
        var stopped = remote is "expired" or "cancelled" or "delivered" || phase is "missed" or "cancelled" || owner && remote == "completed";
        var total = file.Num("total");
        var transferred = Math.Clamp(file.Num("progress"), 0, Math.Max(0, total));
        if (view.OpenThumbnail != null) view.OpenThumbnail.IsEnabled = cached;
        bool paused = phase == "paused";
        bool limited = phase is "uploading" or "downloading" && file.Num("rate") is > 0 and < 8388608;
        bool hold = phase is "uploading" or "downloading" && file.Num("rate") == 0;
        bool preparing = !stopped && running && phase is "encrypting" or "reserving";
        view.Preparing.Visibility = Visible(preparing);
        view.Preparing.IsActive = preparing;
        bool showProgress = !preparing && !stopped && total > 0 && phase is not ("confirming" or "receiptPending") &&
            (running || paused && transferred > 0);
        view.Progress.Visibility = Visible(showProgress);
        view.Progress.ShowPaused = showProgress && (paused || hold);
        view.Progress.Value = total > 0 ? (double)transferred / total : 0;
        view.Percentage.Visibility = Visible(showProgress);
        view.Percentage.Text = total > 0 ? $"{transferred * 100 / total}%" : "";
        view.Percentage.Style = Design(paused || hold ? "ChirpSecondary" : "ChirpAccent");
        var status = TransferText(file);
        if (limited) status += T(" · 通话中已降速", " · Slower during call");
        view.Status.Style = Design(phase is "failed" or "missed" or "cancelPending" ? "ChirpDanger" :
            phase == "cancelled" || remote == "cancelled" ? "ChirpBody" :
            paused || hold ? "ChirpAmberText" : cached && (!running || phase is "confirming" or "receiptPending") ? "ChirpMintText" : "ChirpBody");
        view.Status.Text = status;
        view.Hint.Text = TransferHint(file);
        view.Hint.Visibility = Visible(view.Hint.Text != "");
        view.Receipt.Text = file.Bool("hidden") && owner ? T("已无法查看回执。", "Delivery details are no longer available.") :
            !owner || running || remote is not ("completed" or "delivered" or "expired") ? "" : ReceiptSummary(file["delivery"]);
        UpdateExpiry(view, file, UnixNow);
        view.Receipt.Visibility = Visible(view.Receipt.Text != "");
        string key = $"{phase}|{remote}|{cached}|{running}|{file.Bool("posted")}|{file.Bool("needsCancel")}|{file.Bool("paused")}|{file.Bool("hidden")}|{file.Str("problem")}|{hold}";
        if (view.LastActions == key) return;
        view.LastActions = key;
        view.Commands.Children.Clear();
        view.More.Children.Clear();
        view.More.Visibility = Visibility.Collapsed;
        view.Save = null;
        var actions = Row();
        Button Command(string id, string label, Func<Task> run, bool primary = false, string? icon = null)
        {
            var button = Identify(ActionButton(label, run, primary, icon), $"ChatFile{row.Sequence}{id}");
            if (id == "Cancel") button.Style = Design("ChirpDestructiveButton");
            button.Padding = new Thickness(9, 6, 9, 6);
            actions.Children.Add(button);
            return button;
        }
        bool cancelPending = file.Bool("needsCancel");
        if (!stopped && !cancelPending)
        {
            if ((running || phase == "waiting") && (owner ? file.Bool("posted") : !cached))
                Command("Pause", hold ? T("保持暂停", "Stay paused") : owner ? T("暂停上传", "Pause upload") : phase != "waiting" ? T("暂停下载", "Pause download") :
                    remote == "completed" ? T("暂停排队", "Pause queue") : T("暂停自动下载", "Pause auto-download"),
                    () => FileAction(row, "pause"), icon: english && phase == "waiting" ? null : "\uE769");
            if (!running && (phase is "failed" or "paused" or "receiptPending" || phase == "waiting" && remote == "completed") && (!owner || cached))
                Command("Resume", phase == "receiptPending" ? T("重发回执", "Resend receipt") :
                    phase == "failed" ? owner ? T("重试上传", "Retry upload") : T("重试下载", "Retry download") :
                    owner ? T("继续上传", "Resume upload") : phase == "paused" ? T("继续下载", "Resume download") :
                    T("立即下载", "Download now"),
                    () => FileAction(row, "resume"), true);
        }
        if (phase == "missed" && file.Str("problem") is "ATTACHMENT_QUOTA" or "ATTACHMENT_CACHE_FAILED")
            Command("Cache", T("查看附件缓存", "Review cache"), () =>
            {
                CheckFile(row);
                return CacheOptions();
            }, icon: "\uE8B7");
        if (owner && (!stopped || cancelPending))
            Command("Cancel", cancelPending ? T("重试取消", "Retry cancellation") : T("取消发送", "Cancel upload"), () => FileAction(row, "cancel"));
        var extras = new MenuFlyout
        {
            MenuFlyoutPresenterStyle = Design("ChirpAttachmentMenu"),
            Placement = FlyoutPlacementMode.TopEdgeAlignedRight
        };
        bool secondary = owner && actions.Children.Count > 0;
        Control More(string id, string label, string glyph, Func<Task> run)
        {
            if (!secondary) return Command(id, label, run, icon: glyph);
            var item = Identify(new MenuFlyoutItem { Text = label, Icon = Glyph(glyph), MinHeight = 40 }, $"ChatFile{row.Sequence}{id}");
            item.Click += async (_, _) => await Run(run);
            extras.Items.Add(item);
            return item;
        }
        if (cached)
        {
            if (file.Bool("image")) More("Preview", T("预览", "Preview"), "\uE890", () => PreviewImage(row));
            view.Save = More("Save", T("另存", "Save"), "\uE74E", () => SaveAttachment(row));
        }
        if (owner && file.Bool("posted") && !file.Bool("hidden"))
            More("Delivery", T("投递回执", "Receipts"), "\uE8F3", () => Delivery(row));
        if (extras.Items.Count > 0)
        {
            var more = Identify(new Button { Style = Design("ChirpTool"), Content = Glyph("\uE712"), Flyout = extras },
                $"ChatFile{row.Sequence}More");
            Label(more, T("更多附件操作", "More attachment actions"));
            view.More.Children.Add(more);
            view.More.Visibility = Visibility.Visible;
        }
        view.Commands.Children.Add(actions);
        view.Commands.Visibility = Visible(actions.Children.Count != 0);
        UpdateExport(row);
    }
    private void CheckFile(ChatTimeline.Message row)
    {
        if (row.Cleared || row.Snapshot.Str("entry") != Entry || Entry == "" || !Online) throw new OperationCanceledException();
    }
    private async Task FileAction(ChatTimeline.Message row, string action)
    {
        CheckFile(row);
        if (action == "cancel" && !row.File.Bool("needsCancel") &&
            !await InCallDialog(T("取消发送？", "Cancel upload?"),
                Stack(Heading(row.File.Str("name"), 17), Advisory(T("将停止发送这个文件", "This stops the upload"),
                    T("对方已收到的文件内容、缩略图和密钥无法收回。", "File data, thumbnails and keys already sent can’t be taken back."))),
                T("取消发送", "Cancel upload"), canConfirm: () => !row.Cleared &&
                    row.File.Str("state") is not ("expired" or "completed" or "cancelled" or "delivered"),
                danger: true, dismiss: T("返回聊天", "Back to chat"))) return;
        CheckFile(row);
        await Rpc("fileAction", new { entry = Entry, id = row.FileID, action });
    }
    private async Task Delivery(ChatTimeline.Message row)
    {
        CheckFile(row);
        var result = await Rpc("delivery", new { entry = Entry, id = row.FileID });
        CheckFile(row);
        if (result == null) return;
        TransferUpdated(result);
        var progress = new ProgressBar { Maximum = 1 };
        Label(progress, T("接收端已报告的比例", "Share of recipients reporting receipt"));
        var totals = new Grid { ColumnSpacing = 8 };
        TextBlock Count(string title, string style)
        {
            var number = Text("0", 24, style);
            var caption = Secondary(title);
            number.TextAlignment = caption.TextAlignment = TextAlignment.Center;
            var column = Stack(number, caption);
            column.Spacing = 1;
            Grid.SetColumn(column, totals.ColumnDefinitions.Count);
            totals.ColumnDefinitions.Add(new ColumnDefinition());
            totals.Children.Add(column);
            return number;
        }
        var received = Count(T("已收回执", "Received"), "ChirpMintText");
        var pending = Count(T("等待回执", "Pending"), "ChirpAccent");
        var skipped = Count(T("已跳过", "Skipped"), "ChirpHeading");
        var unavailable = Secondary("");
        var people = row.Snapshot.Rows("audience").ToArray();
        var content = Stack(Line(Heading(result.Str("name"), 17), Tile("\uE8A5")),
            Inset(totals, progress, unavailable),
            Secondary(T("回执只统计数量，无法判断具体是谁收到或打开了文件。",
                "Receipts are totals only. They don’t show who received or opened this file.")),
            Heading(T($"发送时的接收设备 · {people.Length}", $"Recipients at send time · {people.Length}"), 16),
            Identify(RecipientPanel(people, forReceipt: true), "AttachmentRecipients"));
        await ReadInCall(T("投递回执", "Delivery receipts"), content, () =>
        {
            var counts = row.File?["delivery"];
            bool hidden = row.File.Bool("hidden");
            var total = counts.Num("Received") + counts.Num("Skipped") + counts.Num("Pending");
            var available = !hidden && total > 0;
            progress.Visibility = totals.Visibility = Visible(available);
            unavailable.Visibility = Visible(!available);
            if (!available)
            {
                unavailable.Text = hidden ? T("服务器已不再提供回执。", "Receipts are no longer available.") : T("暂时没有回执", "No receipts yet");
                return;
            }
            progress.Value = (double)counts.Num("Received") / total;
            received.Text = counts.Num("Received").ToString(DisplayCulture);
            pending.Text = counts.Num("Pending").ToString(DisplayCulture);
            skipped.Text = counts.Num("Skipped").ToString(DisplayCulture);
        });
    }
    private async Task<SoftwareBitmapSource> DecodeFile(ChatTimeline.Message row, bool thumb, Action<double>? aspect = null)
    {
        CheckFile(row);
        var file = row.File!;
        long size = thumb ? 6144 : file.Num("size");
        if (size is <= 0 or > 20971520) throw new IOException("ATTACHMENT_INVALID");
        var bytes = new byte[(int)size];
        try
        {
            var used = 0;
            for (int index = 0; ; index++)
            {
                CheckFile(row);
                var part = await Rpc("preview", new { entry = Entry, id = row.FileID, thumb, index });
                var data = part.Data();
                try
                {
                    if (data.Length == 0 || data.Length > bytes.Length - used ||
                        !part.Bool("done") && (thumb || data.Length != 262144)) throw new IOException("ATTACHMENT_INVALID");
                    data.CopyTo(bytes, used);
                    used += data.Length;
                }
                finally { CryptographicOperations.ZeroMemory(data); }
                if (part.Bool("done")) break;
            }
            CheckFile(row);
            if (used != size && !thumb) throw new IOException("ATTACHMENT_INVALID");
            var actual = thumb ? bytes[..used] : bytes;
            try
            {
                using var bitmap = await Images.AttachmentImage(actual, thumb ? 256 : 2048);
                CheckFile(row);
                aspect?.Invoke((double)bitmap.PixelWidth / bitmap.PixelHeight);
                var image = new SoftwareBitmapSource();
                try
                {
                    await image.SetBitmapAsync(bitmap);
                    CheckFile(row);
                    if (!row.File.Bool(thumb ? "thumbnail" : "cached")) throw new OperationCanceledException();
                    return image;
                }
                catch { image.Dispose(); throw; }
            }
            finally { if (thumb) CryptographicOperations.ZeroMemory(actual); }
        }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }
    private async Task PreviewImage(ChatTimeline.Message row)
    {
        CheckFile(row);
        // Count the user action once, independent of thumbnail rendering
        // and the number of records required to display the original.
        protocol?.Notify("logs", new { action = "previewAttachment" });
        SoftwareBitmapSource bitmap;
        double aspect = 1;
        try { bitmap = await DecodeFile(row, false, value => aspect = value); }
        catch (Exception e) when (e is not OperationCanceledException && e is not ProtocolException)
        { throw new IOException("ATTACHMENT_INVALID", e); }
        var preview = new Image { Source = bitmap, Stretch = Stretch.Uniform };
        try
        {
            CheckFile(row);
            Label(preview, row.File.Str("name"));
            var viewport = Identify(new ScrollViewer
            {
                Content = preview, ZoomMode = ZoomMode.Enabled, MinZoomFactor = 1, MaxZoomFactor = 6,
                HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Enabled,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center
            }, "ImagePreview");
            viewport.SizeChanged += (_, args) =>
            {
                var height = Math.Max(1, Math.Min(args.NewSize.Height - 2, (args.NewSize.Width - 2) / aspect));
                preview.Width = height * aspect;
                preview.Height = height;
            };
            var scale = Text("100%", 14, "ChirpHeading");
            scale.Width = 54;
            scale.TextAlignment = TextAlignment.Center;
            var zoomHelp = Secondary("");
            Task Zoom(float amount)
            {
                float zoom = Math.Clamp(amount, 1f, 6f);
                var ratio = zoom / Math.Max(1f, viewport.ZoomFactor);
                double Center(double offset, double size, double imageSize) =>
                    Math.Max(0, (offset + Math.Min(size, imageSize * viewport.ZoomFactor) * .5) * ratio - size * .5);
                viewport.ChangeView(Center(viewport.HorizontalOffset, viewport.ViewportWidth, preview.ActualWidth),
                    Center(viewport.VerticalOffset, viewport.ViewportHeight, preview.ActualHeight), zoom, true);
                return Task.CompletedTask;
            }
            var smaller = Tool("\uE71F", T("缩小", "Zoom out"), () => Zoom(viewport.ZoomFactor / 2));
            var larger = Tool("\uE8A3", T("放大", "Zoom in"), () => Zoom(viewport.ZoomFactor * 2));
            var fit = ActionButton(T("适合窗口", "Fit"), () => Zoom(1));
            void Sync()
            {
                scale.Text = viewport.ZoomFactor.ToString("P0", DisplayCulture);
                fit.IsEnabled = smaller.IsEnabled = viewport.ZoomFactor > 1;
                larger.IsEnabled = viewport.ZoomFactor < 6;
                zoomHelp.Text = viewport.ZoomFactor > 1 ? T("滚动查看细节，双击恢复", "Scroll to explore. Double-click to fit.") :
                    T("双击图片放大", "Double-click to zoom");
            }
            viewport.ViewChanged += (_, _) => Sync();
            preview.DoubleTapped += (_, args) => { args.Handled = true; _ = Zoom(viewport.ZoomFactor > 1 ? 1 : 2); };
            Sync();
            var controls = new StackPanel
            {
                Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center,
                Spacing = 5, Children = { smaller, scale, larger, fit }
            };
            var footer = Stack(Line(zoomHelp, trailing: controls), Secondary(T("需要保留这张图片，请在离房前另存。", "Save a copy before leaving to keep this picture.")));
            footer.Spacing = 2;
            var content = Stack(viewport, footer);
            content.Spacing = 9;
            bool save = await InCallDialog(row.File.Str("name"), content, T("另存到文件夹", "Save to folder"),
                current: () => !row.Cleared && row.File.Bool("cached"), canConfirm: () => !row.Saving,
                dismiss: T("关闭预览", "Close preview"), fitPreview: height => viewport.Height = Math.Min(680, height - 105));
            if (save) await SaveAttachment(row);
        }
        finally { preview.Source = null; bitmap.Dispose(); }
    }
    private async Task SaveAttachment(ChatTimeline.Message row)
    {
        CheckFile(row);
        if (!await InCallDialog(T("另存到文件夹", "Save to folder"), Stack(
            Line(Caption(row.File.Str("name"), Bytes(row.File.Num("size")), 17), Tile("\uE74E")),
            Advisory(T("保存的副本会在离房后保留", "Saved copies remain after you leave"),
                T("保存的文件已解密，请留意文件夹是否会同步到云端。打开前请确认来源可信。",
                    "The saved file is decrypted. Check whether the folder syncs to the cloud. Verify the source before opening.")),
            Secondary(T("不会覆盖已有的同名文件。", "Existing files won’t be overwritten."))),
            T("选择文件夹", "Choose folder"), current: () => !row.Cleared && row.File.Bool("cached"))) return;
        CheckFile(row);
        protocol?.Notify("logs", new { action = "prepareExport" });
        var path = await Dialogs.Folder(Owner);
        CheckFile(row);
        if (path == null) return;
        row.Saving = true;
        row.Saved = false;
        UpdateExport(row);
        try
        {
            var saved = await Rpc("saveFile", new { entry = Entry, id = row.FileID, path });
            CheckFile(row);
            row.Saved = true;
            Notice(T($"已保存 {saved.Str("name")}", $"Saved {saved.Str("name")}"), InfoBarSeverity.Success);
        }
        finally { row.Saving = false; UpdateExport(row); }
    }
    private async Task CacheOptions()
    {
        protocol?.Notify("logs", new { action = "cacheSettings" });
        var owner = sessionNumber;
        var entry = Entry;
        if (entry == "")
        {
            await Read(T("附件缓存", "Attachment cache"), EmptyState(Gull.Folder,
                T("当前没有房间缓存", "No room cache"),
                T("离开房间时会自动清理临时附件。\n另存到电脑的文件会保留。", "Temporary attachments clear when you leave. Files saved to your computer are kept.")));
            return;
        }
        var info = await Rpc("cache", new { entry });
        RequireEntry(entry, owner);
        var reserved = info.Num("reserved");
        var summary = T($"已预留 {Bytes(reserved)} / 512 MiB", $"Reserved {Bytes(reserved)} / 512 MiB");
        var bar = new ProgressBar { Maximum = 536870912, Value = reserved };
        Label(bar, summary);
        var count = T($"{info.Num("count")} 个附件 · {info.Num("active")} 个传输中",
            $"{info.Num("count")} attachments · {info.Num("active")} active");
        var usage = Heading(T($"磁盘已用 {Bytes(info.Num("written"))}", $"{Bytes(info.Num("written"))} on disk"), 18);
        var panel = Stack(Line(Caption(RoomName(call.Str("room")), count, 17), Illustration(Gull.Folder, 56)),
            Inset(usage, Secondary(summary), bar, Secondary(T("预留空间用于存放完整附件。离开房间时会自动清理。",
                "Space is reserved for the complete files. This cache clears when you leave."))));
        if (info.Num("count") == 0 && info.Num("active") == 0 && reserved == 0)
        {
            await InCallDialog(T("附件缓存", "Attachment cache"), panel, "");
            return;
        }
        panel.Children.Add(Advisory(T("清空会停止附件传输", "Clearing stops transfers"),
            T("聊天中的原文件将无法再次打开。\n文字、通话和另存的文件会保留。",
                "You won’t be able to reopen these attachments in chat. Text, calls and files you saved are kept.")));
        if (!await InCallDialog(T("附件缓存", "Attachment cache"), panel, T("清空缓存", "Clear cache"), danger: true)) return;
        RequireEntry(entry, owner);
        await Rpc("clearCache", new { entry });
        Notice(T("附件缓存已清空", "Attachment cache cleared"), InfoBarSeverity.Success);
    }
    private void CacheCleared()
    {
        cacheGeneration++;
        chat.ClearAttachments();
        fileCells.Clear();
        foreach (var row in visibleCells.Keys.Where(x => x.Cleared).ToArray()) Repaint(row);
        UpdateComposer();
    }
    private void ClearTransferUI()
    {
        cacheGeneration++;
        pickingFile = false;
        fileCells.Clear();
    }
}
