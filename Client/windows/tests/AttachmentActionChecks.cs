using System.Text.Json.Nodes;
using Chirp;

internal static class AttachmentActionChecks
{
    internal static async Task Run()
    {
        static void Check(bool pass, string reason) { if (!pass) throw new InvalidOperationException(reason); }
        var incoming = new AttachmentStatus("photo", false);
        var active = incoming.Apply(JsonNode.Parse("""{"number":1,"running":true,"operation":"download","state":"completed","network":"constrained"}""")!);
        Check(active.CanPause && !active.CanCancel && !active.CanRetry && !active.CanOpen && active.Network == "constrained", "incoming download actions");
        var paused = active.Apply(JsonNode.Parse("""{"number":2,"retryable":true,"error":"ATTACHMENT_PAUSED"}""")!);
        Check(paused.CanRetry && !paused.CanPause && !paused.CanCancel && !paused.CanOpen, "paused download actions");
        var failed = active.Apply(JsonNode.Parse("""{"number":3,"error":"ATTACHMENT_INTEGRITY"}""")!);
        Check(!failed.CanOpen && !failed.CanRetry, "integrity check failure cannot resume");
        var delivered = active.Apply(JsonNode.Parse("""{"number":4,"state":"delivered","cached":true,"done":true}""")!);
        Check(delivered.CanOpen && !delivered.CanCancel && delivered.Complete, "delivered cached copy can export");
        var exporting = delivered.Apply(JsonNode.Parse("""{"number":5,"state":"delivered","cached":true,"done":true,"running":true,"operation":"export"}""")!);
        Check(!exporting.CanPause && !exporting.CanCancel, "saving a local copy exposed remote transfer actions");
        Check(ReferenceEquals(delivered, delivered.Apply(JsonNode.Parse("""{"number":2,"running":true}""")!)), "late progress after completion");
        var cancelling = incoming.Apply(JsonNode.Parse("""{"number":5,"mine":true,"cancelling":true,"state":"reserved"}""")!);
        Check(cancelling.CanCancel && !cancelling.CanRetry && !cancelling.CanOpen, "unconfirmed outgoing cancellation");
        var expired = delivered.Apply(JsonNode.Parse("""{"number":6,"state":"expired","terminal":true}""")!);
        Check(!expired.CanOpen && !expired.CanCancel && !expired.CanRetry, "expired descriptor has no actions");

        var timeline = new ChatTimeline();
        Check(timeline.BeginUpload("video"), "first progress opens an outgoing file row");
        var videoRow = timeline.Messages.Single();
        timeline.Receive("other", "later text", null);
        var photo = new JsonObject { ["id"] = "photo", ["name"] = "same-name.mp4" };
        timeline.Receive("other", "", photo);
        var video = new JsonObject { ["id"] = "video", ["name"] = "same-name.mp4" };
        timeline.Receive("you", "", video, mine: true);
        for (var progress = 0; progress <= 100; progress++) Check(!timeline.BeginUpload("video"), "progress appended a row");
        timeline.Receive("you", "", video, mine: true);
        Check(timeline.Messages.Count == 3 && timeline.LatestSequence == 3 && ReferenceEquals(videoRow, timeline.Messages[0]) &&
            videoRow.File == video && timeline.Messages[1].Text == "later text" && timeline.Messages[2].File == photo,
            "a late announcement must keep the original attachment position and identity");
        for (var i = 0; i < 1000; i++) timeline.Receive("other", "later", null);
        var sequence = timeline.LatestSequence;
        timeline.Receive("you", "", video, mine: true);
        Check(!timeline.BeginUpload("video") && timeline.LatestSequence == sequence, "late file events revived a trimmed message");
        timeline.RemoveFiles();
        Check(timeline.BeginUpload("video"), "a fresh attachment scope can reuse a file ID");
        timeline.RemoveFiles();
        Check(timeline.Messages.All(row => row.FileId.Length == 0), "clearing the cache retained an unannounced upload");
        Console.WriteLine("PASS attachment row identity, interleaved messages, trimming and scope reset");

        using var cancel = new CancellationTokenSource(); cancel.Cancel();
        try { await Images.Thumbnail("cancelled.jpg", cancel.Token); throw new InvalidOperationException("cancelled selection opened a file"); }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { }
        var largeImage = Path.Combine(Path.GetTempPath(), Guid.NewGuid() + ".jpg");
        try
        {
            using (var stream = File.Create(largeImage)) stream.SetLength((20L << 20) + 1);
            Check(await Images.Thumbnail(largeImage) is null, "a large image should transfer without decoding a preview");
        }
        finally { File.Delete(largeImage); }
        Console.WriteLine("PASS attachment preparation cancellation, transfer permissions, cached export and stale progress");
    }
}
