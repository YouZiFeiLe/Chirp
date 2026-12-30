using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    private async Task<string?> RegistrationName(string title)
    {
        var nickname = Identify(new TextBox { Header = T("昵称", "Display name"), PlaceholderText = T("例如，小满", "For example, Alex"), MaxLength = 160 }, "RegisterName");
        var hint = Secondary("");
        var name = Stack(nickname, hint);
        name.Spacing = 5;
        var form = Stack(Secondary((state?["site"]).Str("origin")), name,
            Line(Text(T("下一步，Chirp 会把恢复文件和一份明文密码保存到「文档」。请分开保管，再提交申请。",
                "Chirp will save your recovery file and a plain-text password in Documents. Store them separately, then submit your request.")), Illustration(Gull.Backup, 64)));
        var input = Dialogs.Box(XamlRoot, title, form, T("取消", "Cancel"), T("生成离线备份", "Create offline backup"));
        void Check()
        {
            input.IsPrimaryButtonEnabled = DesktopText.ValidName(nickname.Text.Trim());
            var invalid = !input.IsPrimaryButtonEnabled && nickname.Text.Length != 0;
            hint.Text = invalid ? T("请输入 1～80 个字符的单行昵称。", "Use 1–80 characters on one line.") :
                T("这台服务器上的其他成员会看到这个昵称。", "Other members on this server can see this name.");
            hint.Style = Design(invalid ? "ChirpDanger" : "ChirpSecondary");
        }
        nickname.TextChanged += (_, _) => Check();
        Check();
        return await Dialogs.Show(input) == ContentDialogResult.Primary ? nickname.Text.Trim() : null;
    }

    private async Task<byte[]?> RecoveryPassword(string title)
    {
        var password = new PasswordBox { Header = T("恢复密码", "Recovery password"), MaxLength = 1024,
            PlaceholderText = T("输入备份中保存的原密码", "Enter the password from your backup") };
        Identify(password, "RecoveryPassword");
        var advice = Secondary(T("请保留密码开头和结尾的空格。下一步选择配套的 .chirpkey 文件。", "Keep any spaces at either end. Next, choose the matching .chirpkey file."));
        var entry = Stack(password, advice);
        entry.Spacing = 5;
        var status = Secondary("");
        var form = Stack(Secondary((state?["site"]).Str("origin")),
            Line(Text(T("其他设备还在登录？建议先试试配对。恢复需要管理员批准，丢失的设备仍会保留。", "Pair from a signed-in device if possible. Recovery requires approval and leaves lost devices registered.")), Illustration(Gull.Key, 64)),
            entry, status);
        var input = Dialogs.Box(XamlRoot, title, form, T("取消", "Cancel"), T("选择恢复文件", "Open file"));
        input.IsPrimaryButtonEnabled = false;
        status.Visibility = Visibility.Collapsed;
        password.PasswordChanged += (_, _) =>
        {
            int bytes;
            try { bytes = StrictUtf8.GetByteCount(password.Password); }
            catch (EncoderFallbackException) { bytes = 0; }
            input.IsPrimaryButtonEnabled = bytes is >= 16 and <= 1024;
            status.Text = bytes > 1024 ? T("密码过长，请检查是否多复制了内容。", "Password too long. Check for extra text.") :
                T("密码太短，请输入完整的恢复密码。", "Enter the full recovery password.");
            status.Style = Design("ChirpDanger");
            status.Visibility = Visible(!input.IsPrimaryButtonEnabled && password.Password.Length != 0);
        };
        try
        {
            return await Dialogs.Show(input) == ContentDialogResult.Primary ? StrictUtf8.GetBytes(password.Password) : null;
        }
        finally { password.Password = ""; }
    }

    private StackPanel RegistrationDetails(RegistrationBackup files, JsonNode draft)
    {
        static Grid FileRow(string label, string path, string glyph, Tone tone)
        {
            var filename = Secondary(Path.GetFileName(path));
            filename.IsTextSelectionEnabled = true;
            filename.FlowDirection = FlowDirection.LeftToRight;
            var info = Stack(Text(label, 14, "ChirpHeading"), filename);
            info.Spacing = 3;
            return Line(info, Tile(glyph, tone));
        }

        var open = ActionButton(T("打开文件夹", "Open folder"), async () =>
        {
            if (!await Windows.System.Launcher.LaunchFolderPathAsync(files.Folder))
                throw new IOException("DOCUMENTS_OPEN_FAILED");
        }, glyph: "\uE8B7");
        var check = Glyph("\uE930", 15);
        check.Style = Design("ChirpMintIcon");
        var status = Line(Secondary(T("已保存到「文档」并通过校验", "Saved and verified in Documents")), check);
        status.ColumnSpacing = 6;
        var header = Stack(Heading(T("账号备份已就绪", "Your offline backup is ready"), 17), status);
        header.Spacing = 4;
        var saved = Inset(WithActions(header, Identify(open, "OpenRegistrationFolder"), 375), Rule(),
            FileRow(T("恢复文件", "Recovery file"), files.KeyPath, "\uE72E", Tone.Blue),
            FileRow(T("恢复密码（明文）", "Recovery password (plain text)"), files.PasswordPath, "\uE8A5", Tone.Iris));
        saved.Padding = new Thickness(16, 14, 16, 14);
        saved.CornerRadius = new CornerRadius(14);

        var caution = Glyph("\uE7BA", 20);
        caution.Style = Design("ChirpAmberIcon");
        caution.VerticalAlignment = VerticalAlignment.Top;
        caution.Margin = new Thickness(0, 2, 0, 0);
        var warning = Stack(Identify(Text(T("请分开保管这两份文件", "Keep both files safe"), 16, "ChirpAmberText"), "BackupWarning"),
            Text(T("恢复账号时两份文件缺一不可。请尽快把它们移到不同的安全位置，切勿发给他人。",
                "You need both to recover your account. Move them to separate, safe locations soon. Never share them.")));
        warning.Spacing = 5;
        return Stack(Line(NameHeading(MemberName(draft), 17), Portrait(draft, 36), Secondary((state?["site"]).Str("origin"))), saved, new Border
        {
            Style = Design("ChirpWaiting"), Padding = new Thickness(16, 14, 16, 14),
            CornerRadius = new CornerRadius(14), Child = Line(warning, caution)
        });
    }

    private async Task<bool> ConfirmRegistration(string title, StackPanel details, bool replacePending)
    {
        const int delay = 5;
        var submit = replacePending ? T("替换并提交注册", "Replace and submit") : T("提交注册申请", "Submit registration");
        string Countdown(int seconds) => T($"{seconds} 秒后可提交", $"Submit in {seconds}s");
        var box = Dialogs.Box(XamlRoot, title, details, T("取消", "Cancel"), Countdown(delay), !replacePending, danger: replacePending, compactPadding: true);
        box.IsPrimaryButtonEnabled = false;
        var elapsed = new Stopwatch();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
        int remaining = delay;
        box.Opened += (_, _) =>
        {
            elapsed.Start();
            timer.Start();
        };
        timer.Tick += (_, _) =>
        {
            var next = Math.Max(0, delay - (int)elapsed.Elapsed.TotalSeconds);
            if (remaining == next) return;
            remaining = next;
            box.PrimaryButtonText = remaining == 0 ? submit : Countdown(remaining);
            if (remaining != 0) return;
            timer.Stop();
            box.IsPrimaryButtonEnabled = true;
        };
        box.PrimaryButtonClick += (_, args) => args.Cancel = remaining != 0;
        try { return await Dialogs.Show(box) == ContentDialogResult.Primary; }
        finally { timer.Stop(); }
    }

    private Border PendingImpact() =>
        Advisory(T("将删除本机暂存的身份", "The pending identity will be deleted"),
            T("提交后，这台电脑将无法再用原来的暂存身份登录。服务器仍保留设备登记。要保留原身份，请取消。",
                "This PC will no longer be able to sign in with the previous pending identity. The device will stay registered. Cancel to keep that identity."), true);

    private StackPanel PendingWarning(string fingerprint) => Stack(
        PendingImpact(),
        DetailSection(T("查看暂存身份的指纹", "Check the previous fingerprint"), "\uE946",
            CodeField(T("暂存设备完整指纹", "Staged device fingerprint"), fingerprint), "PendingFingerprint"));

    private async Task<bool> DiscardDraft(bool exported)
    {
        FrameworkElement body = exported
            ? Advisory(T("刚生成的两份文件将不能用于恢复", "These backup files won’t work"),
                T("申请尚未提交。退出后文件仍会保留，请自行删除，下次注册时重新生成。", "The request hasn’t been sent. Both files will stay on this PC. Delete them and create new ones when you register again."))
            : Text(T("尚未提交申请。退出后需要重新开始。", "Nothing has been submitted. You'll need to start again."));
        var box = Dialogs.Box(XamlRoot, T("退出本次申请？", "Leave this request?"), body,
            T("继续申请", "Continue"), T("退出申请", "Discard"), false, danger: true);
        return await Dialogs.Show(box) == ContentDialogResult.Primary;
    }

    private async Task<bool> ConfirmRecovery(string title, JsonNode draft, string replace, string pending)
    {
        var identity = Line(NameHeading(AccountTitle(draft), 18), Portrait(draft, 44),
            Pill(T("恢复文件已校验", "Backup verified"), Tone.Mint));
        var numbers = Stack(CodeField(T("要恢复的账号编号", "Account to recover"), draft.Str("account")),
            CodeField(T("新设备编号", "New device ID"), draft.Str("device") == "" ? draft.Str("id") : draft.Str("device")));
        var form = Stack(identity, Secondary((state?["site"]).Str("origin")),
            Text(T("提交后，请与管理员核对申请编号和设备指纹。获批后回到这台电脑登录。切勿提供恢复文件或密码。",
                "After submitting, check the request ID and device fingerprint with the administrator. Sign in here after approval. Never share your file or password.")),
            CodeField(T("申请编号", "Request ID"), draft.Str("request")),
            CodeField(T("新设备指纹", "New device fingerprint"), draft.Str("fingerprint")));
        if (replace != "")
        {
            form.Children.Insert(0, Advisory(T("登录后将替换本机原身份", "Sign-in will replace the local identity"),
                T("申请获批并登录前，原身份仍可使用。", "The original identity remains available until your request is approved and you sign in.")));
            numbers.Children.Insert(0, CodeField(T("原设备指纹", "Previous device fingerprint"), replace));
        }
        if (pending != "")
        {
            form.Children.Insert(0, PendingImpact());
            numbers.Children.Insert(0, CodeField(T("将移除的暂存设备指纹", "Fingerprint of the device to remove"), pending));
        }
        var more = pending != "" || replace != "" ? T("原身份与新设备编号", "Previous identity and new device ID") :
            T("账号与设备编号", "Account and device IDs");
        var host = Stack();
        host.Children.Add(ComparisonView(host, form, numbers, more, "RecoveryIdentifiers"));
        var submit = pending == "" ? T("提交恢复申请", "Submit request") :
            T("替换暂存身份并提交", "Replace and submit");
        var box = Dialogs.Box(XamlRoot, title, host, T("取消", "Cancel"), submit, defaultPrimary: false,
            minWidth: 448, danger: pending != "", compactPadding: true);
        box.Resources["ContentDialogMaxWidth"] = ComparisonMaxWidth;
        return await Dialogs.Show(box) == ContentDialogResult.Primary;
    }

    private async Task Enroll(bool recover)
    {
        int owner = sessionNumber;
        string title = recover ? T("恢复账号", "Recover account") : T("注册账号", "Register");
        var name = recover ? "" : await RegistrationName(title);
        if (name == null) return;
        var secret = recover ? await RecoveryPassword(title) : RegistrationBackup.GeneratePassword();
        if (secret == null) return;
        byte[]? backup = null;
        RegistrationBackup? files = null;
        bool prepared = false;
        try
        {
            RequireSession(owner);
            if (recover)
            {
                backup = await ReadBackup(owner);
                if (backup is null) return;
            }
            var draft = await Rpc("prepareIdentity", new
            {
                action = recover ? "recover" : "register", name, secret, data = backup
            }) ?? throw new IOException("IDENTITY_STORE_UNAVAILABLE");
            prepared = true;
            if (!recover)
            {
                backup = draft.Data();
                draft.AsObject().Remove("data");
                var folder = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments, Environment.SpecialFolderOption.Create);
                files = new RegistrationBackup(folder, draft.Str("name"), DateTime.Today);
                await files.SaveAndVerify(backup, secret, (data, password) =>
                {
                    RequireSession(owner);
                    return Rpc("readBack", new { request = draft.Str("request"), secret = password, data });
                });
            }
            CryptographicOperations.ZeroMemory(secret);
            CryptographicOperations.ZeroMemory(backup);
            var replace = draft.Str("replace");
            var replacePending = draft.Str("replacePending");
            while (true)
            {
                RequireSession(owner);
                bool confirmed;
                if (files == null) confirmed = await ConfirmRecovery(title, draft, replace, replacePending);
                else
                {
                    var details = RegistrationDetails(files, draft);
                    if (replace != "")
                    {
                        var end = replace[Math.Max(0, replace.Length - 6)..];
                        details.Children.Insert(0, DetailSection(
                            T($"登录新账号将替换本机原身份（指纹尾号 {end}）", $"Signing in with the new account replaces the local identity (fingerprint ending in {end})"),
                            "\uE7BA", CodeField(T("原设备指纹", "Previous device fingerprint"), replace), "PreviousDevice"));
                    }
                    if (replacePending != "") details.Children.Insert(0, PendingWarning(replacePending));
                    confirmed = await ConfirmRegistration(title, details, replacePending != "");
                }
                if (confirmed) break;
                if (await DiscardDraft(!recover)) return;
            }
            RequireSession(owner);
            await LocalPresence();
            JsonNode? receipt;
            try { receipt = await Rpc("submitIdentity", new { request = draft.Str("request"), replace, replacePending }); }
            catch (ProtocolException e) when (e.Transient)
            {
                throw new IOException("APPLICATION_UNCONFIRMED", e);
            }
            catch (ProtocolException e) when (!recover && e.Message is "RESERVED_NICKNAME" or "INVALID")
            {
                await ReloadAccess();
                var row = state.Rows("accounts").FirstOrDefault(r => r.Bool("correctable") && r.Str("request") == draft.Str("request") &&
                    r.Str("fingerprint") == draft.Str("fingerprint"));
                if (row == null) throw;
                prepared = false;
                await SubmitMissingApplication(row);
                return;
            }
            prepared = false;
            if (receipt != null) await ShowReceipt(receipt);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(secret);
            if (backup != null) CryptographicOperations.ZeroMemory(backup);
            if (sessionNumber == owner && !locking && !closed && !stopped)
            {
                if (prepared) await Rpc("cancelIdentity");
                // The request may be durably staged even if submitting timed out.
                await ReloadAccess();
            }
        }
    }
    private async Task<byte[]?> ReadBackup(int owner)
    {
        var path = await Dialogs.Open(Owner, RegistrationBackup.KeyExtension);
        RequireSession(owner);
        if (path == null) return null;
        if (!Path.GetExtension(path).Equals(RegistrationBackup.KeyExtension, StringComparison.OrdinalIgnoreCase))
            throw new IOException("RECOVERY_INVALID");
        try
        {
            var data = await Dialogs.ReadLimited(path, 4096);
            RequireSession(owner);
            if (data.Length == 0) throw new IOException("RECOVERY_INVALID");
            return data;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new IOException("RECOVERY_INVALID", e); }
    }
}
