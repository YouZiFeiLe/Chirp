using Windows.Media.Devices;

namespace Chirp;

internal static class DefaultAudioDevices
{
    // MediaDevice is an MTA WinRT class. Activating it on the UI thread from
    // Loaded can pump COM messages and reenter the first XAML layout.
    internal static Task WatchAsync(Action changed, Task stopping) => Task.Run(async () =>
    {
        if (stopping.IsCompleted) return;
        void InputChanged(object sender, DefaultAudioCaptureDeviceChangedEventArgs args) => changed();
        void OutputChanged(object sender, DefaultAudioRenderDeviceChangedEventArgs args) => changed();

        MediaDevice.DefaultAudioCaptureDeviceChanged += InputChanged;
        try
        {
            if (stopping.IsCompleted) return;
            MediaDevice.DefaultAudioRenderDeviceChanged += OutputChanged;
            try
            {
                // Pick up any default change that happened while we were subscribing.
                if (!stopping.IsCompleted) changed();
                await stopping.ConfigureAwait(false);
            }
            finally { MediaDevice.DefaultAudioRenderDeviceChanged -= OutputChanged; }
        }
        finally { MediaDevice.DefaultAudioCaptureDeviceChanged -= InputChanged; }
    });
}
