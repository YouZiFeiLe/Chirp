using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

internal sealed record TrustChoice(string Name, string Identifiers);

public sealed partial class MainPage
{
    private StackPanel TrustUsage(long used, long limit)
    {
        var full = limit > 0 && used >= limit;
        var title = full ? T("信任记录空间已满", "Trust storage is full") : T("信任记录已用空间", "Trust storage used");
        var amount = $"{Bytes(used)} / {Bytes(limit)}";
        var meter = new ProgressBar
        {
            Maximum = Math.Max(1, limit), Value = Math.Clamp(used, 0, Math.Max(1, limit)),
            Height = 8, VerticalAlignment = VerticalAlignment.Center
        };
        Label(meter, $"{title} · {amount}");
        var content = Stack(Line(Text(title, 15, full ? "ChirpAmberText" : "ChirpHeading"), trailing: Secondary(amount)), meter);
        content.Spacing = 6;
        return content;
    }

    private async Task ManageTrust()
    {
        var owner = sessionNumber;
        var usage = await Rpc("trustUsage");
        RequireSession(owner);
        var title = T("管理未核验设备", "Manage unverified devices");
        var used = usage.Num("used");
        var limit = usage.Num("limit");
        var rows = usage.Rows("devices").ToArray();
        var summary = TrustUsage(used, limit);
        if (rows.Length == 0)
        {
            await Read(title, Stack(
                EmptyState(Gull.Privacy, T("没有可清理的设备", "No devices to clear"),
                    T("空间不足时，可展开好友并缩短备注。", "If you need more space, open a friend in the list and shorten their label.")),
                Inset(summary)));
            return;
        }
        var panel = Stack(Inset(summary),
            Text(T("勾选要清理的记录。这里只列出未核验且当前未使用的设备，昵称仅供参考。",
                "Select records to clear. Only idle, unverified devices are listed. Nicknames are for reference.")));
        var list = Identify(ListBoxView(title), "ForgetDeviceList");
        list.SelectionMode = ListViewSelectionMode.Multiple;
        list.ItemContainerStyle = Design("ChirpDeviceChoice");
        list.MaxHeight = 256;
        // Keep the list virtualized. Use the original rows only when preparing the preview.
        list.ItemTemplate = (DataTemplate)Resources["TrustChoice"];
        list.ItemsSource = rows.Select(row => new TrustChoice(MemberName(row),
            T($"设备 {Short(row.Str("device"), 10)}   ·   指纹 {Short(row.Str("fingerprint"), 14)}",
                $"Device {Short(row.Str("device"), 10)}   ·   Fingerprint {Short(row.Str("fingerprint"), 14)}"))).ToArray();
        panel.Children.Add(list);
        var review = T("请先选择设备", "Select devices first");
        var box = Dialogs.Box(XamlRoot, title, panel, T("取消", "Cancel"), review, false);
        box.IsPrimaryButtonEnabled = false;
        list.SelectionChanged += (_, _) =>
        {
            int count = list.SelectedItems.Count;
            box.IsPrimaryButtonEnabled = count > 0;
            box.PrimaryButtonText = count == 0 ? review : T($"核对所选的 {count} 台", $"Review selected ({count})");
        };
        if (await Dialogs.Show(box) != ContentDialogResult.Primary) return;
        RequireSession(owner);
        var selected = list.SelectedRanges.SelectMany(range => Enumerable.Range(range.FirstIndex, (int)range.Length))
            .Select(i => rows[i]).ToArray();
        if (selected.Length == 0) return;
        var devices = selected.Select(row => new { device = row.Str("device"), fingerprint = row.Str("fingerprint") }).ToArray();
        var preview = await Rpc("previewForget", new { devices });
        RequireSession(owner);
        var released = preview.Num("releasedBytes");
        var roots = preview.Rows("forgottenRoots").Select(node => node.ToString()).ToHashSet();
        var confirm = Stack(
            Line(Heading(T($"预计释放 {Bytes(released)}", $"Free up {Bytes(released)}"), 18), Tile("\uE74D")),
            Text(T("清理会同步到你的其他设备。下次遇到时，会重新建立信任。",
                "This change syncs to your other devices. Next time, these devices will be trusted as if you were meeting for the first time.")));
        if (roots.Count > 0)
            confirm.Children.Add(Advisory(T($"{roots.Count} 个账号会失去最后一条记录", $"Last record for {roots.Count} account(s)"),
                T("以后将无法用这条记录检查对方的账号身份是否有变化。",
                    "You’ll no longer be able to use these records to detect changes to the accounts’ identities.")));
        foreach (var row in selected)
        {
            var last = roots.Contains(row.Str("account"));
            var hint = last ? T("最后一条记录", "Last record") : T("保留账号记录", "Account record kept");
            var device = T("设备指纹 ", "Fingerprint ") + Short(row.Str("fingerprint"), 16);
            var header = Line(Caption(MemberName(row), device), trailing: Pill(hint, last ? Tone.Amber : Tone.Mint));
            header.Padding = new Thickness(0, 10, 0, 10);
            confirm.Children.Add(Disclosure(header, TrustIdentifiers(row), $"{MemberName(row)} · {device} · {hint}"));
        }
        var confirmation = Dialogs.Box(XamlRoot, T($"清理所选的 {devices.Length} 台设备记录？", $"Clear records for {devices.Length} selected devices?"),
            confirm, T("取消", "Cancel"), T("确认清理", "Clear records"), false, danger: true, compactPadding: true);
        if (await Dialogs.Show(confirmation) != ContentDialogResult.Primary) return;
        RequireSession(owner);
        await Rpc("forgetSeen", new { token = preview.Str("token"), confirmed = true });
        RequireSession(owner);
        Notice(T("已清理所选设备的记录。", "Selected records cleared."), InfoBarSeverity.Success);
    }
}
