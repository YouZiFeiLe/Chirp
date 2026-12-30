using System.Net.Http;
using System.Text.Json;

namespace Chirp;

internal sealed class ReleaseChecker(HttpClient client, TimeSpan retryDelay)
{
    internal const string DownloadPage = "https://getchirp.youzifeile.com/";
    internal static readonly ReleaseChecker Windows = new(new HttpClient(new HttpClientHandler
    {
        AllowAutoRedirect = false, UseCookies = false
    })
    {
        Timeout = TimeSpan.FromSeconds(6), MaxResponseContentBufferSize = 64 * 1024
    }, TimeSpan.FromSeconds(2));

    // The UI starts one check at launch. A click while it is running shares
    // the same request and retry budget, even if settings have been reopened.
    private Task<Version?>? pending;
    internal Task<Version?> CheckAsync(bool automatic, CancellationToken stop)
    {
        if (pending is { IsCompleted: false }) return pending;
        return pending = Task.Run(() => FetchAsync(automatic, stop));
    }

    private async Task<Version?> FetchAsync(bool automatic, CancellationToken stop)
    {
        int attempts = automatic ? 3 : 1;
        for (int attempt = 0; attempt < attempts && !stop.IsCancellationRequested; attempt++)
        {
            try
            {
                if (attempt > 0) await Task.Delay(retryDelay * attempt, stop);
                var body = await client.GetByteArrayAsync(DownloadPage + "api/releases", stop);
                using var json = JsonDocument.Parse(body);
                var root = json.RootElement;
                if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("windows", out var windows) &&
                    windows.ValueKind == JsonValueKind.Object && windows.TryGetProperty("version", out var value) &&
                    value.ValueKind == JsonValueKind.String && value.GetString() is { } text &&
                    text.All(c => char.IsAsciiDigit(c) || c == '.') &&
                    Version.TryParse(text, out var version) && version.Revision >= 0)
                    return version;
            }
            catch (Exception e) when (e is HttpRequestException or OperationCanceledException or IOException
                or JsonException or InvalidOperationException) { }
        }
        return null;
    }
}
