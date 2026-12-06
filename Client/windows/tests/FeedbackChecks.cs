using System.Text.Json.Nodes;
using Chirp;

internal static class FeedbackChecks
{
    private static void Check(bool ok, string reason)
    {
        if (!ok) throw new InvalidOperationException(reason);
    }

    public static void Run()
    {
        CheckJoinProgress();
        var s = new FeedbackState();
        var directory = JsonNode.Parse("""{"server_time":1000,"maintenance":{"active":true,"deadline_at":1004}}""")!;
        s.Directory(directory, 100);
        Check(s.Now(5100) == 1005 && s.Maintenance, "A planned time cannot reopen the server");
        directory["server_time"] = 1010L;
        directory["maintenance"]!["active"] = false;
        s.Directory(directory, 5200);
        Check(!s.Maintenance && s.Now(6200) == 1011, "Fresh directory clock ignored");
        s.BlockNewWork();
        Check(s.Maintenance, "Explicit maintenance rejection must block new work");

        var reply = JsonNode.Parse("""
        {"login":"a","sampledAt":6200,"report":{"server_time":1011,"credential_expires_at":2811,
          "device_expires_at":605811,"admission":{"room_id":"r","entry_id":"e","admission_expires_at":1100}}}
        """)!;
        Check(!s.Update(reply, "b") && s.Update(reply, "a"), "Wrong login accepted");
        Check(s.CurrentAdmission("a", "a.e", "r", 6200) != null, "Missing current admission");
        Check(s.CurrentAdmission("a", "a.e", "other", 6200) == null &&
              s.CurrentAdmission("a", "a.next", "r", 6200) == null &&
              s.CurrentAdmission("a", "a.e", "r", 42000) == null, "Stale or unrelated admission displayed");
        reply["sampledAt"] = 6100L;
        Check(!s.Update(reply, "a"), "Older sample accepted");
        s.InvalidateAdmission();
        Check(s.CurrentAdmission("a", "a.e", "r", 6200) == null, "Admission survived departure");

        Check(s.Reminders(6200) == (true, true), "Early reminders");
        s.Reminders(6200, true);
        Check(s.Reminders(7200) == (false, false), "Repeated dismissed reminders");
        Check(s.Reminders(1506200) == (true, false), "Five-minute escalation");
        s.Reminders(1506200, true);
        Check(s.Reminders(518406200) == (false, true), "One-day escalation");
        Check(s.Reminders(604806200) == (false, false), "Expired reminders must disappear");
        reply["sampledAt"] = 7200L;
        reply["report"]!["credential_expires_at"] = 1111L;
        Check(s.Update(reply, "a") && s.Reminders(7200).Login, "New expiry must not inherit a dismissal");

        Check(Delivery.Read(JsonNode.Parse("""{"version":1,"expires":100}""")) == null, "Missing counts became zeros");
        var report = Delivery.Read(JsonNode.Parse("""{"version":3,"state":"delivered","expires":100,"pending":0,"received":1,"skipped":1,"copy":"cleanup_pending"}"""))!;
        Check(report.Terminal && report.Skipped == 1, "End of delivery can include skipped recipients");
        Check(report.MergeCatalog(report with { Copy = "" }) == report, "Same catalog erased a detail observation");
        Check(report.MergeCatalog(report with { Version = 2, State = "completed" }) == report, "Delivery regressed");
        Check(report.MergeCatalog(report with { Version = 4, Copy = "" }).Copy == "", "Stale copy status survived a newer record");
        Console.WriteLine("Windows feedback, expiry, admission and delivery checks passed.");
    }

    private static void CheckJoinProgress()
    {
        var join = new JoinProgress("current", "target", "Room");
        var update = JsonNode.Parse("""{"key":"old","room":"target","phase":"fallback","until":5000}""")!;
        Check(!join.Update(update), "A previous attempt cannot prompt");
        update["key"] = "current";
        update["room"] = "other";
        Check(!join.Update(update), "A different room cannot prompt");
        update["room"] = "target";
        update["phase"] = "waiting";
        update["position"] = 2L;
        Check(join.Update(update) && join.Position == 2 && join.SecondsLeft(3999) == 2 &&
              !join.Expired(4999) && join.Expired(5000), "Queue position and deadline");
        foreach (var phase in new[] { "full", "checking", "preparing", "confirming", "joining" })
        {
            update["phase"] = phase;
            Check(join.Update(update) && join.Phase == phase && !join.Approve(4000, false), "Unexpected decision during " + phase);
        }
        update["phase"] = "fallback";
        Check(join.Update(update) && join.CanApprove(4999, false), "Missing ordinary join decision");
        Check(!join.Approve(5000, false) && !join.Approve(4000, true), "Expired or blocked decision accepted");
        Check(join.Approve(4000, false) && !join.Approve(4000, false) && !join.Update(update), "Repeated decision accepted");
        update["phase"] = "joining";
        Check(join.Update(update) && join.Phase == "joining", "Confirmation hid subsequent voice progress");
        join.Cancel();
        update["phase"] = "fallback";
        Check(!join.Update(update) && !join.Approve(4000, false) && join.Cancelling, "Cancelled request revived");
        Console.WriteLine("PASS scoped room progress, cancellation and single-use ordinary join confirmation");
    }
}
