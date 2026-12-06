using System.Text.Json.Nodes;

namespace Chirp;

internal sealed class JoinProgress(string key, string room, string name)
{
    internal string Key { get; } = key;
    internal string Room { get; } = room;
    internal string Name { get; } = name;
    internal string Phase { get; private set; } = "";
    internal long Position { get; private set; }
    private long until;
    private bool approved;
    internal bool Cancelling => Phase == "cancelling";

    internal bool Update(JsonNode? data)
    {
        if (Cancelling || data.Str("key") != Key || data.Str("room") != Room) return false;
        var phase = data.Str("phase");
        if (approved && phase == "fallback") return false;
        Phase = phase;
        Position = data.Num("position");
        until = data.Num("until");
        return true;
    }

    internal long SecondsLeft(long now) => (Math.Max(0, until - now) + 999) / 1000;
    internal bool Expired(long now) => until > 0 && now >= until;
    internal bool CanApprove(long now, bool maintenance) => Phase == "fallback" && !maintenance && now < until;

    internal bool Approve(long now, bool maintenance)
    {
        if (!CanApprove(now, maintenance)) return false;
        approved = true;
        Phase = "confirming";
        until = 0;
        return true;
    }

    internal void Cancel() => Phase = "cancelling";
}

// All ages use the same monotonic clock as the protocol process. Nothing in
// this display model grants a lease or changes the login expiry enforced by it.
internal sealed class FeedbackState
{
    private long serverTime, sampled;
    internal long LoginExpiry { get; private set; }
    internal long DeviceExpiry { get; private set; }
    internal long Deadline { get; private set; }
    internal bool Maintenance { get; private set; }
    internal JsonNode? Admission { get; private set; }
    internal long Observed { get; private set; }
    private (long Expiry, int Level) dismissedLogin, dismissedDevice;

    internal long Now(long tick) => serverTime == 0 ? 0 : serverTime + Math.Max(0, tick - sampled) / 1000;
    private void Sample(long time, long tick)
    {
        if (time <= 0 || tick < sampled) return;
        serverTime = time;
        sampled = tick;
    }

    internal void Directory(JsonNode? state, long tick)
    {
        Sample(state.Num("server_time"), tick);
        var window = state?["maintenance"];
        Maintenance = window.Bool("active");
        Deadline = window.Num("deadline_at");
    }

    internal void BlockNewWork() => Maintenance = true;

    internal bool Update(JsonNode? reply, string login)
    {
        if (login.Length == 0 || reply.Str("login") != login || reply?["report"] is not JsonObject report) return false;
        var tick = reply.Num("sampledAt");
        if (tick < Observed) return false;
        Observed = tick;
        Sample(report.Num("server_time"), tick);
        LoginExpiry = report.Num("credential_expires_at");
        DeviceExpiry = report.Num("device_expires_at");
        Admission = report["admission"];
        return true;
    }

    internal void InvalidateAdmission() => Admission = null;

    internal JsonNode? CurrentAdmission(string login, string entry, string room, long tick) =>
        Admission is { } a && tick >= Observed && tick - Observed <= 35000 &&
        a.Num("admission_expires_at") > Now(tick) && a.Str("room_id") == room &&
        login.Length > 0 && login + "." + a.Str("entry_id") == entry ? a : null;

    private static int Level(long remaining, int early, int urgent) =>
        remaining <= 0 || remaining > early ? 0 : remaining <= urgent ? 2 : 1;

    internal (bool Login, bool Device) Reminders(long tick, bool dismiss = false)
    {
        var now = Now(tick);
        var login = Level(LoginExpiry - now, 1800, 300);
        var device = Level(DeviceExpiry - now, 7 * 86400, 86400);
        if (dismiss)
        {
            dismissedLogin = (LoginExpiry, login);
            dismissedDevice = (DeviceExpiry, device);
        }
        return (login > (dismissedLogin.Expiry == LoginExpiry ? dismissedLogin.Level : 0),
                device > (dismissedDevice.Expiry == DeviceExpiry ? dismissedDevice.Level : 0));
    }
}

internal sealed record Delivery(long Version, string State, long Expires, long Pending, long Received, long Skipped, string Copy)
{
    internal bool Terminal => State is "delivered" or "cancelled" or "expired";
    internal static Delivery? Read(JsonNode? data)
    {
        if (data is null || data.Num("version") <= 0 || data.Num("expires") <= 0 ||
            data["pending"] is null || data["received"] is null || data["skipped"] is null ||
            data.Num("pending") < 0 || data.Num("received") < 0 || data.Num("skipped") < 0) return null;
        return new(data.Num("version"), data.Str("state"), data.Num("expires"), data.Num("pending"),
            data.Num("received"), data.Num("skipped"), data.Str("copy"));
    }

    internal Delivery MergeCatalog(Delivery newer) =>
        newer.Version < Version || newer == (this with { Copy = "" }) ? this : newer;
}
