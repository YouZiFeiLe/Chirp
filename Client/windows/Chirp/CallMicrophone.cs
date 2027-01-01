using System.Text.Json.Nodes;

namespace Chirp;

// Only carry a restriction. A previously open microphone follows the
// normal *explicit* join path, including fresh admission and device checks.
// There is no stored unmute command, capture token, password or auto-join.
internal sealed record RejoinMute(string Scope, string Account, string Device, string Room)
{
    internal static RejoinMute? Remember(JsonNode? state, int login, JsonNode? call, CallMicrophone? mic, string reason)
    {
        if (reason is not ("GROUP_LEASE_EXPIRED" or "CONNECTION_LOST" or "ROOM_STREAM_OVERFLOW" or
            "BUSY" or "INTERNAL" or "REQUEST_FAILED" or
            "ROOM_UNAVAILABLE" or "MEDIA_CONNECTION_FAILED" or "MEDIA_NEGOTIATION_TIMEOUT") ||
            mic == null || !mic.Matches(login, call)) return null;
        if (mic.On && !call.Bool("interrupted") && !call.Bool("exhausted") &&
            call?["muted"] != null && !call.Bool("muted")) return null;
        var me = state?["me"];
        var choice = new RejoinMute(state.Str("scope"), me.Str("account"), me.Str("id"), call.Str("room"));
        return choice is { Scope.Length: > 0, Account.Length: > 0, Device.Length: > 0, Room.Length: > 0 } ? choice : null;
    }

    internal bool AppliesTo(JsonNode? state) => Scope == state.Str("scope") &&
        (state?["me"] is { } me ? Account == me.Str("account") && Device == me.Str("id") : state.Bool("reconnecting"));

    internal bool Matches(JsonNode? state, string room) =>
        state?["me"] != null && AppliesTo(state) && Room == room;

    internal static bool OpenOnJoin(JsonNode? state, string room, RejoinMute? muted, bool suspended) =>
        !suspended && muted?.Matches(state, room) != true;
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
