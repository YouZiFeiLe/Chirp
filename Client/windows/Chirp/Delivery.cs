using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Chirp;

public sealed partial class MainPage
{
    private Dictionary<string, Delivery> deliveries = new();
    private ContentDialog? deliveryBox;
    private string deliveryId = "";
    private Action? drawDelivery;

    private void ResetDeliveries()
    {
        deliveries.Clear();
        deliveryBox?.Hide();
        deliveryBox = null;
        drawDelivery = null;
        deliveryId = "";
    }

    private void ApplyDeliveries(JsonNode? data)
    {
        if (!AttachmentCurrent(data)) return;
        var next = new Dictionary<string, Delivery>();
        if (data?["reports"] is JsonObject reports)
            foreach (var (id, raw) in reports)
                if (Delivery.Read(raw) is { } report)
                    next[id] = deliveries.TryGetValue(id, out var last) ? last.MergeCatalog(report) : report;
        var previous = deliveries;
        deliveries = next;
        foreach (var id in previous.Keys.Except(next.Keys))
            if (attachmentViews.TryGetValue(id, out var view)) view.DeliveryPanel.Visibility = Visibility.Collapsed;
        RefreshDeliveryViews();
    }

    private void RefreshDeliveryViews()
    {
        foreach (var id in deliveries.Keys)
            if (attachmentViews.TryGetValue(id, out var view)) UpdateDeliveryView(id, view);
        if (deliveryBox is null) return;
        if (!deliveries.ContainsKey(deliveryId)) deliveryBox.Hide();
        else drawDelivery?.Invoke();
    }

    private string DeliverySummary(Delivery d)
    {
        var counts = T($"待确认 {d.Pending} · 已确认 {d.Received} · 跳过 {d.Skipped}",
            $"Pending {d.Pending} · Received {d.Received} · Skipped {d.Skipped}");
        var now = feedbackState.Now(AudioService.Now);
        var status = d.State switch
        {
            "delivered" => T("本轮分发结束", "Delivery ended"),
            "expired" => T("投递已过期", "Delivery expired"),
            "cancelled" => T("投递已取消", "Delivery cancelled"),
            _ when now <= 0 => "",
            _ when now >= d.Expires => T("已到有效期，等待同步", "Expiry reached, awaiting update"),
            _ => T($"有效期还剩 {TimeLeft(d.Expires - now)}", $"Expires in {TimeLeft(d.Expires - now)}")
        };
        return status.Length == 0 ? counts : counts + "\n" + status;
    }

    private void UpdateDeliveryView(string id, AttachmentView view)
    {
        var panel = view.DeliveryPanel;
        if (!view.Message.Mine || !AttachmentCurrent(ownEntry, attachmentRevision) || !deliveries.TryGetValue(id, out var d))
        {
            panel.Visibility = Visibility.Collapsed;
            return;
        }
        if (panel.Children.Count == 0)
        {
            panel.Children.Add(view.DeliveryLine);
            panel.Children.Add(CompactFileButton(T("投递详情", "Delivery details"), "\uE946", () => ShowDelivery(id)));
        }
        var summary = DeliverySummary(d);
        if (view.DeliveryLine.Text != summary) view.DeliveryLine.Text = summary;
        panel.Visibility = Visibility.Visible;
    }

    private async Task ShowDelivery(string id)
    {
        var entry = ownEntry;
        var revision = attachmentRevision;
        if (deliveryBox is not null || !AttachmentCurrent(entry, revision) || !deliveries.ContainsKey(id)) return;
        var summary = Text("");
        var copy = Text("");
        var body = Stack(summary, copy,
            Secondary(T("确认表示接收端已验证附件并写入本机。对方可能尚未阅读，也可能已删除。跳过包括离线、失去接收资格或结束时仍未确认。", "A receipt confirms verification and a local write. The file may be unread or no longer saved. Skipped includes offline, ineligible and unconfirmed recipients at the end.")),
            Secondary(T("服务器暂存状态只反映查询时的结果，其他设备和备份可能仍有副本。", "Staging status describes the server at the time of the check. Copies may remain on devices or in backups.")));
        var box = Dialogs.Box(XamlRoot, T("投递详情", "Delivery details"), body, T("关闭", "Close"));
        deliveries[id] = deliveries[id] with { Copy = "" };
        deliveryBox = box;
        deliveryId = id;
        bool reading = false, failed = false;
        long next = 0;
        bool Current() => !closed && deliveryBox == box && AttachmentCurrent(entry, revision) && deliveries.ContainsKey(id);
        async Task Read()
        {
            reading = true;
            var visibility = directoryVisibility;
            try
            {
                var reply = await FileAction("deliveryDetail", id);
                if (!Current() || visibility != directoryVisibility || !AttachmentCurrent(reply) || reply.Str("id") != id) return;
                if (Delivery.Read(reply?["report"]) is not { } d) deliveries.Remove(id);
                else if (d.Version >= deliveries[id].Version) { deliveries[id] = d; failed = false; }
            }
            catch (Exception ex)
            {
                if (!Current() || visibility != directoryVisibility) return;
                if (ex.Message is "ATTACHMENT_UNAVAILABLE" or "UNAUTHORIZED" or "FORBIDDEN" or "ADMISSION_EXPIRED")
                    deliveries.Remove(id);
                else failed = true;
            }
            finally
            {
                reading = false;
                next = visibility == directoryVisibility ? AudioService.Now + 5000 : 0;
                if (deliveryBox == box) RefreshDeliveryViews();
            }
        }
        void Draw()
        {
            if (!Current()) return;
            var d = deliveries[id];
            summary.Text = DeliverySummary(d);
            copy.Text = !d.Terminal ? "" : failed ? T("暂时无法确认服务器暂存状态。", "Server staging status is unavailable.") : d.Copy switch
            {
                "removed" => T("查询时服务器暂存目录已移除。", "The staging directory was gone at the last check."),
                "cleanup_pending" => T("查询时服务器暂存目录仍在，等待清理。", "The staging directory was still present. Cleanup pending."),
                "unknown" => T("服务器暂存状态未知。", "Server staging status is unknown."),
                _ => T("正在查询服务器暂存状态…", "Checking server staging…")
            };
            if (directoryActive && !reading && AudioService.Now >= next && (next == 0 || failed || d.Copy != "removed")) _ = Read();
        }
        drawDelivery = Draw;
        try
        {
            var shown = box.ShowAsync();
            Draw();
            await shown;
        }
        finally
        {
            if (deliveryBox == box) { deliveryBox = null; drawDelivery = null; deliveryId = ""; }
        }
    }
}
