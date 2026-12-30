using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Chirp;

public sealed partial class MainPage
{
    private async Task EditProfile()
    {
        var owner = sessionNumber;
        if (lobby?["profile"] is not { } saved || !Online) return;
        var draft = new ProfileDraft(saved.Str("name"));
        var name = Identify(new TextBox { Text = draft.Name, MaxLength = 160, PlaceholderText = T("输入昵称", "Enter a name") }, "ProfileName");
        var summary = Heading(draft.Name, 21);
        var picture = Portrait(saved, 76);
        var staged = new PersonPicture { Width = 76, Height = 76, Style = picture.Style };
        var host = new Grid();
        host.Children.Add(picture);
        host.Children.Add(staged);
        var hint = Secondary("");
        Label(name, T("昵称", "Display name"));
        var invalidIcon = Glyph("\uE7BA", 15);
        invalidIcon.Style = Design("ChirpRoseIcon");
        var invalid = Line(Text(T("请输入 1 至 80 个字符的单行昵称。", "Use 1–80 characters on a single line."), 13, "ChirpDanger"), invalidIcon);
        invalid.ColumnSpacing = 6;
        var rim = new Border { IsHitTestVisible = false, Style = Design("ChirpInputError") };
        var length = Secondary("");
        var field = Stack(Line(Text(T("昵称", "Display name"), 14, "ChirpHeading"), trailing: length),
            new Grid { Children = { name, rim } }, invalid);
        field.Spacing = 5;
        bool busy = false, allowClose = false, discarding = false, checkSuggested = false;
        Action update = static () => { };
        var choose = Identify(ActionButton(T("更换头像", "Change photo"), Choose, glyph: "\uEB9F"), "ChooseProfilePhoto");
        var remove = Identify(DestructiveButton(T("移除头像", "Remove photo"), () => Stage(null, null)), "RemoveProfilePhoto");
        var undo = Identify(ActionButton(T("恢复原头像", "Undo photo"), () => Stage(null, null, false), glyph: "\uE7A7"), "UndoProfilePhoto");
        var progress = new ProgressBar { IsIndeterminate = true };
        var title = T("编辑个人资料", "Edit profile");
        var formats = Secondary(T("支持小于 5 MB 的 JPEG、PNG 或 HEIC 图片。", "Use a JPEG, PNG or HEIC under 5 MB."));
        var crop = Secondary(T("图片会居中裁成方形上传，头像显示为圆形。", "Your photo is uploaded as a centered square and shown as a circle."));
        var images = Stack(Line(Row(choose, remove), trailing: undo), formats, crop);
        images.Spacing = 5;
        AutomationProperties.SetLiveSetting(hint, AutomationLiveSetting.Polite);
        AutomationProperties.SetLiveSetting(invalid, AutomationLiveSetting.Polite);
        var editor = Stack(images, field,
            Secondary(T("这台服务器上的成员可以看到你的头像和昵称。", "Everyone on this server can see your photo and name.")), progress);
        var discard = Advisory(T("未保存的更改将丢失", "Unsaved changes will be lost"),
            T("只会丢失这次未保存的修改，已保存的资料会保留。", "Any unsaved photo or name will be discarded. Changes already saved will remain."));
        var content = Stack(ProfileCover(host, summary, hint, false, true), editor, discard);
        var box = Dialogs.Box(XamlRoot, title, content, T("取消", "Cancel"), T("保存", "Save"));
        void OfferCheck(bool show)
        {
            checkSuggested = show;
            if (!discarding)
            {
                box.PrimaryButtonText = show ? T("重新保存", "Try saving again") : T("保存", "Save");
                box.PrimaryButtonStyle = Design(show ? "ChirpDialogButton" : "ChirpDialogPrimary");
            }
        }
        void ConfirmDiscard(bool show)
        {
            discarding = show;
            if (Dialogs.NoticeFor(XamlRoot) is { } notice) notice.IsOpen = false;
            checkSuggested = false;
            box.Title = show ? T("放弃本次修改？", "Discard changes?") : title;
            box.DefaultButton = show ? ContentDialogButton.Close : ContentDialogButton.Primary;
            box.CloseButtonText = show ? T("继续编辑", "Keep editing") : T("取消", "Cancel");
            box.PrimaryButtonText = show ? T("放弃更改", "Discard changes") : T("保存", "Save");
            box.PrimaryButtonStyle = Design(show ? "ChirpDialogDestructive" : "ChirpDialogPrimary");
            update();
            if (!show) name.Focus(FocusState.Programmatic);
        }
        update = () =>
        {
            var value = draft.Name.Trim();
            length.Text = $"{value.EnumerateRunes().Count()} / 80";
            var display = draft.Valid ? value : draft.Saved;
            summary.Text = display;
            SetPortraitName(picture, display);
            SetPortraitName(staged, display);
            picture.Visibility = Visible(!draft.ChangedPicture);
            staged.Visibility = Visible(draft.ChangedPicture);
            remove.Visibility = Visible(saved.Str("avatar") != "" && (!draft.ChangedPicture || draft.Picture != null));
            undo.Visibility = Visible(draft.ChangedPicture);
            hint.Text = !draft.Valid ? T("暂时显示原昵称", "Showing saved name") :
                !draft.ChangedPicture ? T("房间名片预览", "Room preview") : draft.Picture == null
                ? T("保存后使用首字", "Save to use initials") : T("保存后更换头像", "Save to apply photo");
            formats.Visibility = Visible(!draft.ChangedPicture);
            crop.Visibility = Visible(draft.Picture != null);
            invalid.Visibility = rim.Visibility = Visible(!draft.Valid);
            progress.Visibility = Visible(busy);
            box.IsPrimaryButtonEnabled = !busy && (discarding || draft.Changed && draft.Valid);
            name.IsEnabled = choose.IsEnabled = remove.IsEnabled = undo.IsEnabled = !busy;
            editor.Visibility = Visible(!discarding);
            discard.Visibility = Visible(discarding);
        };
        Task Stage(byte[]? bytes, ImageSource? image, bool changed = true)
        {
            draft.Stage(bytes, changed);
            staged.ProfilePicture = image;
            update();
            return Task.CompletedTask;
        }
        async Task Choose()
        {
            busy = true;
            update();
            try
            {
                var path = await Dialogs.Open(Owner, ".png", ".jpg", ".jpeg", ".heif", ".heic");
                RequireSession(owner);
                if (path == null) return;
                var data = await AvatarImage.Prepare(path);
                RequireSession(owner);
                var image = await Dialogs.Bitmap(data);
                RequireSession(owner);
                await Stage(data, image);
            }
            catch (Exception e) when (e is not (IOException or OperationCanceledException)) { throw new IOException("AVATAR_INVALID", e); }
            finally { busy = false; update(); }
        }
        async Task<string> Rename(string requested)
        {
            ApplyProfile(await Rpc("profile", new { action = "name", name = requested }));
            return (lobby?["profile"]).Str("name");
        }
        async Task ChangePhoto(byte[]? data)
        {
            RequireSession(owner);
            ApplyProfile(data == null ? await Rpc("profile", new { action = "avatar/delete" })
                : await Rpc("profile", new { action = "avatar/set", data }));
        }
        async Task CheckSaved()
        {
            if (busy || statusBusy || discarding) return;
            busy = true;
            update();
            try
            {
                await Refresh();
                RequireSession(owner);
                var current = (lobby?["profile"]).Str("name");
                draft.Synchronize(current);
                name.Text = draft.Name;
                OfferCheck(false);
                Notice(T($"服务器上的昵称为「{current}」。未保存的输入仍保留在这里。", $"Current name on the server: {current}. Your unsaved edits are still here."),
                    InfoBarSeverity.Informational);
            }
            finally { busy = false; update(); }
        }
        box.Opened += (_, _) =>
        {
            if (Dialogs.NoticeFor(XamlRoot) is { } notice)
                notice.Closed += (_, _) => { if (checkSuggested) OfferCheck(false); };
        };
        name.TextChanged += (_, _) => { draft.Name = name.Text; update(); };
        box.PrimaryButtonClick += async (_, args) =>
        {
            if (discarding) { allowClose = true; return; }
            var deferral = args.GetDeferral();
            args.Cancel = true;
            busy = true;
            update();
            try
            {
                RequireSession(owner);
                draft.Synchronize((lobby?["profile"]).Str("name"));
                await draft.Save(Rename, ChangePhoto, () => RequireSession(owner));
                allowClose = true;
                args.Cancel = false;
            }
            catch (OperationCanceledException) { }
            catch (Exception e)
            {
                if (owner == sessionNumber && Online)
                {
                    var partial = draft.NameCommitted && draft.Saved == draft.Name.Trim();
                    var message = partial ? T("昵称已保存，头像尚未确认。", "Name saved. The photo change is unconfirmed. ") :
                        e.Message == "REQUEST_FAILED" ? T("暂时无法确认是否保存成功。", "We couldn’t confirm your changes. ") : Error(e.Message) + " ";
                    OfferCheck(true);
                    Notice(message + T("\n刷新可核对昵称，未保存的修改会保留。",
                            "Refresh to check the saved name. Your edits will stay here."), InfoBarSeverity.Error,
                        Identify(ActionButton(T("刷新并核对昵称", "Check saved name"), CheckSaved, true, "\uE72C"), "CheckSavedProfile"));
                }
            }
            finally
            {
                name.Text = draft.Name;
                busy = false;
                update();
                deferral.Complete();
            }
        };
        box.Closing += (_, args) =>
        {
            if (allowClose || owner != sessionNumber || !CanShowDialog || Dialogs.NoticeFor(XamlRoot) == null) return;
            args.Cancel = busy || draft.Changed;
            if (!busy && draft.Changed) ConfirmDiscard(!discarding);
        };
        update();
        if (await Dialogs.Show(box) == ContentDialogResult.Primary && !discarding)
            Notice(T($"已保存个人资料 · {draft.Saved}", $"Profile saved · {draft.Saved}"), InfoBarSeverity.Success);
    }
}
