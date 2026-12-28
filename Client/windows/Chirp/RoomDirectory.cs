using System.Text.Json.Nodes;

namespace Chirp;

internal readonly record struct RoomCapacity(int Joined, long Waiting, long Total, bool HoldsPlace)
{
    internal long Occupied => Joined + Waiting;
    internal long Available => Math.Max(0, Total - Occupied);
    internal bool CanRequest => HoldsPlace || Available > 0;
    internal static RoomCapacity From(JsonNode room) =>
        new(room.List("members").Count, room.Num("waiting"), room.Num("capacity"), room.Bool("hasPlace"));
}

internal sealed record RoomResult(JsonNode Room, string[] Members, RoomCapacity Capacity)
{
    internal string Id => Room.Str("room");
    internal static RoomResult[] From(JsonArray rooms) => rooms.OfType<JsonNode>()
        .Select(room => new RoomResult(room, room.Rows("members").Select(m => m.Str("name")).ToArray(),
            RoomCapacity.From(room))).ToArray();

    internal static string Select(RoomResult[] rows, string selected, string active) =>
        (rows.FirstOrDefault(x => x.Id == selected) ?? rows.FirstOrDefault(x => x.Id == active) ??
         rows.FirstOrDefault(x => x.Room.Bool("default")) ?? rows.FirstOrDefault())?.Id ?? "";
}
