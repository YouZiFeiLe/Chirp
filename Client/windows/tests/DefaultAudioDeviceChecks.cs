using Chirp;

internal static class DefaultAudioDeviceChecks
{
    internal static async Task Run()
    {
        var timeout = TimeSpan.FromSeconds(10);
        var stopping = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var subscribed = new TaskCompletionSource<ApartmentState>(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource<Task>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var finishCallback = new ManualResetEventSlim();
        var ui = new Thread(() =>
        {
            try
            {
                started.SetResult(DefaultAudioDevices.WatchAsync(() =>
                {
                    subscribed.TrySetResult(Thread.CurrentThread.GetApartmentState());
                    if (!finishCallback.Wait(timeout)) throw new TimeoutException("Default audio callback did not finish");
                }, stopping.Task));
            }
            catch (Exception ex) { started.SetException(ex); }
        }) { IsBackground = true };
        ui.SetApartmentState(ApartmentState.STA);
        ui.Start();

        var monitor = await started.Task.WaitAsync(timeout);
        try
        {
            if (await Task.WhenAny(subscribed.Task, monitor).WaitAsync(timeout) == monitor)
            {
                await monitor;
                throw new InvalidOperationException("Default audio monitor ended before subscribing");
            }
            if (await subscribed.Task != ApartmentState.MTA)
                throw new InvalidOperationException("Default audio devices were subscribed on the UI apartment");
        }
        finally
        {
            stopping.TrySetResult();
            finishCallback.Set();
            await monitor.WaitAsync(timeout);
        }

        await DefaultAudioDevices.WatchAsync(() => throw new InvalidOperationException("Subscribed after shutdown"),
            Task.CompletedTask).WaitAsync(timeout);
        Console.WriteLine("PASS default audio subscriptions on MTA, shutdown during setup and before startup");
    }
}
