using System.Text.Json.Nodes;

namespace Chirp;

// A manual re-entry only carries a restriction. The short automatic return
// also requires the engine's offer and a confirmed, retired capture below.
internal sealed record RejoinMute(string Scope, string Account, string Device, string Room)
{
    internal static RejoinMute? For(JsonNode? state, string room)
    {
        var me = state?["me"];
        var choice = new RejoinMute(state.Str("scope"), me.Str("account"), me.Str("id"), room);
        return choice is { Scope.Length: > 0, Account.Length: > 0, Device.Length: > 0, Room.Length: > 0 } ? choice : null;
    }

    internal static RejoinMute? Remember(JsonNode? state, int login, JsonNode? call, CallMicrophone? mic, string reason)
    {
        if (reason is not ("GROUP_LEASE_EXPIRED" or "CONNECTION_LOST" or "ROOM_STREAM_OVERFLOW" or
            "BUSY" or "INTERNAL" or "REQUEST_FAILED" or
            "ROOM_UNAVAILABLE" or "MEDIA_CONNECTION_FAILED" or "MEDIA_NEGOTIATION_TIMEOUT") ||
            mic == null || !mic.Matches(login, call)) return null;
        if (mic.On && !call.Bool("interrupted") && !call.Bool("exhausted") &&
            call?["muted"] != null && !call.Bool("muted")) return null;
        return For(state, call.Str("room"));
    }

    internal bool AppliesTo(JsonNode? state) => Scope == state.Str("scope") &&
        (state?["me"] is { } me ? Account == me.Str("account") && Device == me.Str("id") : state.Bool("reconnecting"));

    internal bool Matches(JsonNode? state, string room) =>
        state?["me"] != null && AppliesTo(state) && Room == room;

    internal static bool OpenOnJoin(JsonNode? state, string room, RejoinMute? muted, bool suspended) =>
        !suspended && muted?.Matches(state, room) != true;
}

// The protocol process owns retries, password and deadlines. This one
// dispatcher-owned choice can only become more restrictive while pending.
internal sealed class RoomReturn(string id, RejoinMute owner, long until, bool open)
{
    internal string Id => id;
    internal RejoinMute Owner => owner;
    internal long Until => until;
    internal bool Open { get; private set; } = open;
    internal void Mute() => Open = false;
    internal bool Matches(JsonNode? state, JsonNode? offer, long now) =>
        id.Length == 32 && offer.Str("id") == id && owner.AppliesTo(state) && owner.Room == offer.Str("room") &&
        offer.Num("number") is >= 1 and <= 3 && offer.Num("until") == until &&
        now < until && until - now <= 60_000 && offer.Num("next") > 0 && offer.Num("next") < until;
}

// Owned by the UI dispatcher. Only a matched enter receipt constructs one.
// A successful command and an unmuted snapshot can arrive in either order.
internal sealed class CallMicrophone(int login, string room, string entry, bool open)
{
    private enum Phase { Muted, Waiting, Requesting, Acknowledged, On }
    private Phase phase = open ? Phase.Waiting : Phase.Muted;
    private string session = "", requestedGroup = "";
    private bool unmuted;

    internal string Entry => entry;
    internal bool Wanted => phase != Phase.Muted;
    internal bool Waiting => phase == Phase.Waiting;
    internal bool Opening => phase is Phase.Requesting or Phase.Acknowledged;
    internal bool On => phase == Phase.On;
    internal long Epoch { get; private set; }
    internal bool Started { get; set; }
    internal bool Matches(int owner, JsonNode? call) =>
        login == owner && call.Str("room") == room && call.Str("entry") == entry;
    internal bool Bound(int owner, JsonNode? call) => Matches(owner, call) && session != "" &&
        call?["security"].Str("session") == session && call["security"].Str("entry") == entry;

    internal bool Observe(int owner, JsonNode? call)
    {
        if (!Matches(owner, call) || call.Bool("interrupted")) return false;
        if (!call.Bool("formal")) return session == "";
        var security = call?["security"];
        var current = security.Str("session");
        if (current == "" || security.Str("entry") != entry || session != "" && session != current) return false;
        session = current;
        if (!Opening && !On) return true;
        if (Opening && requestedGroup != call.Str("group")) return false;
        if (call.Bool("muted") || call?["muted"] == null) return !unmuted;
        unmuted = true;
        if (phase == Phase.Acknowledged) phase = Phase.On;
        return true;
    }

    internal void Request(string group, long epoch)
    {
        Epoch = epoch;
        Started = false;
        requestedGroup = group;
        unmuted = false;
        phase = Phase.Requesting;
    }

    internal void Acknowledge()
    {
        if (phase == Phase.Requesting) phase = unmuted ? Phase.On : Phase.Acknowledged;
    }

    internal void Mute()
    {
        Epoch = -1;
        phase = Phase.Muted;
        unmuted = false;
    }
}
