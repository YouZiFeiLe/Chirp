using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Security.Credentials.UI;

namespace Chirp;

public sealed partial class MainPage
{
    private bool deletingAccount;
    private string? pendingDeletionOutcome;

    private Grid DeleteAccountRow(string id)
    {
        var title = T("删除账号", "Delete account");
        var hint = T("永久删除本站账号及关联数据", "Permanently delete this account and its data");
        var button = Identify(DestructiveButton(title, ConfirmAccountDeletion, "\uE74D"), id);
        AutomationProperties.SetHelpText(button, hint);
        button.HorizontalAlignment = HorizontalAlignment.Right;
        return Line(Caption(title, hint), Illustration(Gull.Delete, SettingArtSize), button);
    }

    private static async Task VerifyWindowsUser(nint hwnd, string prompt)
    {
        try
        {
            var result = await UserConsentVerifierInterop.RequestVerificationForWindowAsync(hwnd, prompt);
            if (result == UserConsentVerificationResult.Canceled) throw new OperationCanceledException();
            if (result != UserConsentVerificationResult.Verified) throw new IOException("DELETION_VERIFICATION_REQUIRED");
        }
        catch (Exception e) when (e is COMException or InvalidCastException or NotSupportedException)
        {
            throw new IOException("DELETION_VERIFICATION_REQUIRED", e);
        }
    }

    private async Task ConfirmAccountDeletion()
    {
        if (!Online || prompting || deletingAccount || me == null) return;
        var owner = sessionNumber;
        var session = state.Str("loginSession");
        var scope = state.Str("scope");
        var server = (state?["site"]).Str("origin");
        var account = CurrentUser;
        var device = me.Str("id");
        var fingerprint = me.Str("fingerprint");
        void CheckTarget()
        {
            RequireSession(owner);
            if (exchange != null || joining != null) throw new IOException("BUSY");
            if (!Online || session == "" || state.Str("loginSession") != session || state.Str("scope") != scope ||
                (state?["site"]).Str("origin") != server || CurrentUser != account ||
                me.Str("id") != device || me.Str("fingerprint") != fingerprint)
                throw new IOException("IDENTITY_CHANGED");
        }

        CheckTarget();
        var title = T("删除这个账号？", "Delete this account?");
        var identity = Caption(MemberName(lobby?["profile"] ?? me), server, 18);
        var details = Stack(Line(identity, Illustration(Gull.Delete, 56)),
            CodeField(T("账号编号", "Account ID"), account),
            Text(T("站点会删除你的账号、头像、设备登记、申请记录、同步数据和上传的附件。所有设备都会退出，其他站点的账号不受影响。",
                "This server will delete your account, avatar, device registrations, applications, synced data and uploaded files. All devices will be signed out. Accounts on other servers are unaffected.")),
            Secondary(T("为防止旧身份被重新使用，站点会保留账号编号、设备编号和公钥的摘要。",
                "To prevent reuse, the server keeps hashes of account IDs, device IDs and public keys.")));
        details.Spacing = 8;
        if (call != null)
            details.Children.Add(Advisory(T("删除账号会结束当前通话", "Deleting your account ends this call"), LeaveWarning()));
        details.Children.Add(Inset(Line(Caption(T("账号删除成功后，再清理离线备份", "Remove offline backups after deletion succeeds"),
            T("请自行删除 .chirpkey、密码文件及云盘副本。已另存的文件和他人持有的副本会保留。",
                "Remove your .chirpkey, password file and cloud copies yourself. Files saved elsewhere and copies held by others will remain."), 15),
            Illustration(Gull.Backup, 48))));
        var label = T("我明白，即使有备份也无法恢复这个账号。", "I understand that even a backup cannot restore this account.");
        var acknowledge = Acknowledgement("AcknowledgeDeleteAccount", label);
        var consent = new Border { Child = acknowledge, Style = Design("ChirpAcknowledgement") };
        details.Children.Add(consent);
        var box = Identify(Dialogs.Box(XamlRoot, title, details, T("取消", "Cancel"),
            T("永久删除账号", "Delete permanently"), defaultPrimary: false, minWidth: 432, danger: true, compactPadding: true), "ConfirmDeleteAccount");
        box.IsPrimaryButtonEnabled = false;
        box.FocusCloseOnOpen();
        void UpdateConsent(object sender, RoutedEventArgs args)
        {
            box.IsPrimaryButtonEnabled = acknowledge.IsChecked == true;
            consent.Style = Design(box.IsPrimaryButtonEnabled ? "ChirpReviewed" : "ChirpAcknowledgement");
        }
        acknowledge.Checked += UpdateConsent;
        acknowledge.Unchecked += UpdateConsent;
        if (await Dialogs.Show(box) != ContentDialogResult.Primary || acknowledge.IsChecked != true) return;
        CheckTarget();
        await WithHello("deleteAccount", async secret =>
        {
            CheckTarget();
            deletingAccount = true;
            UpdateShield();
            try
            {
                // Like sign-out, deletion ends the session. Keep the receipt if
                // Windows locks while the server is committing, but never restore
                // UI state from a previous session after the lock.
                var client = protocol ?? throw new IOException("PROTOCOL_STOPPED");
                var next = await client.Send("deleteAccount", new
                {
                    action = "delete-my-site-account", confirmed = true, session, scope, account, device, fingerprint, secret
                });
                if (closed || stopped) return;
                pendingDeletionOutcome = next.Str("accountDeletion");
                if (pendingDeletionOutcome is "deleted" or "localCleanupIncomplete")
                    applicationReceipts.ForgetAccount(scope, account);
                pendingCallback = "";
                if (owner == sessionNumber) AcceptState(next);
            }
            finally { deletingAccount = false; }
        });
    }

    private void ShowDeletionResult()
    {
        if (pendingDeletionOutcome is not { } outcome) return;
        pendingDeletionOutcome = null;
        var message = outcome switch
        {
            "deleted" => T("本站账号和本机身份已删除。请手动删除 .chirpkey、密码文件及云盘副本。",
                "Your account on this server and its identity on this PC were deleted. Remove your .chirpkey, password file and cloud copies manually."),
            "localCleanupIncomplete" => T("本站账号已删除，但本机清理未完成。请检查本机数据，并手动删除 .chirpkey、密码文件及云盘副本。",
                "Your server account was deleted, but cleanup on this PC was incomplete. Check your local data and remove your .chirpkey, password file and cloud copies manually."),
            _ => T("无法确认删除结果。本机身份和备份已保留，自动登录已关闭。请先向站点管理员核对账号状态。",
                "Deletion could not be confirmed. Your local identity and backups were kept. Automatic sign-in is off. Check your account status with the server administrator first.")
        };
        Notice(message, outcome == "deleted" ? InfoBarSeverity.Success : InfoBarSeverity.Warning, keepOpen: true);
    }
}
