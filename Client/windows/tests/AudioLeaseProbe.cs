namespace Chirp;

internal sealed partial class AudioService
{
    internal bool CanPlay(string identity, string id)
    {
        lock (sync) return identity != "" && identity == entry && id != "" && id == group &&
            installed is { } current && mixer.Time < current.Receive;
    }
}
