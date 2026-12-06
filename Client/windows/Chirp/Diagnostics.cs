using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Windows.Devices.Enumeration;

namespace Chirp;

public sealed partial class MainPage
{
    private long nextDiagnostics;
    private int diagnosticGeneration;
    private bool readingDiagnostics, diagnosticsAgain, diagnosticsUnavailable;
    private Action? drawDiagnostics;

    private void InvalidateDiagnostics()
    {
        diagnosticGeneration++;
        feedbackState.InvalidateAdmission();
        diagnosticsUnavailable = true;
        readingDiagnostics = diagnosticsAgain = false;
        nextDiagnostics = 0;
    }

    private void RefreshDiagnostics()
    {
        if (closed || member is null || !directoryActive) return;
        if (readingDiagnostics) { diagnosticsAgain = true; return; }
        readingDiagnostics = true;
        nextDiagnostics = long.MaxValue;
        _ = ReadDiagnostics(diagnosticGeneration, onlineLogin, ownEntry);
    }

    private async Task ReadDiagnostics(int generation, string login, string entry)
    {
        bool Current() => generation == diagnosticGeneration && !closed && member is not null &&
            directoryActive && login == onlineLogin && entry == ownEntry;
        try
        {
            var reply = await Rpc("diagnostics");
            if (Current()) diagnosticsUnavailable = !feedbackState.Update(reply, login);
        }
        catch (Exception)
        {
            // The engine still handles authoritative sign-out. A failed observation
            // cannot change the local media lease or the login deadline.
            if (Current()) diagnosticsUnavailable = true;
        }
        finally
        {
            if (Current())
            {
                if (diagnosticsUnavailable) feedbackState.InvalidateAdmission();
                readingDiagnostics = false;
                nextDiagnostics = AudioService.Now + (drawDiagnostics is null ? 15000 : 5000);
                RenderFeedback();
                DrawDiagnostics();
                if (diagnosticsAgain) { diagnosticsAgain = false; RefreshDiagnostics(); }
            }
        }
    }

    private void DrawDiagnostics() => drawDiagnostics?.Invoke();
    private string UnknownValue => T("未知", "Unknown");

    private static DeviceAccessStatus MicrophoneAccess()
    {
        try { return DeviceAccessInformation.CreateFromDeviceClass(DeviceClass.AudioCapture).CurrentStatus; }
        catch (Exception) { return DeviceAccessStatus.Unspecified; }
    }

    private string EndpointName(bool capture)
    {
        if (routeSuspended) return UnknownValue;
        try
        {
            var id = AudioService.ActiveId(capture, capture ? audio.InputId : audio.OutputId);
            return AudioService.Endpoints(capture).FirstOrDefault(d => d.Id == id)?.Name ?? UnknownValue;
        }
        catch (Exception) { return UnknownValue; }
    }

    private async void DiagnosticsClick(object sender, RoutedEventArgs args) => await Run(async () =>
    {
        if (member is null || drawDiagnostics is not null) return;
        var panel = new DiagnosticsPanel(this);
        var box = Dialogs.Box(XamlRoot, T("连接与音频诊断", "Connection and audio diagnostics"),
            panel.View, T("关闭", "Close"), minWidth: 0);
        AutomationProperties.SetAutomationId(box, "ConnectionDiagnostics");
        drawDiagnostics = panel.Update;
        SizeChanged += panel.Resize;
        try
        {
            panel.Fit();
            panel.Update();
            RefreshDiagnostics();
            await box.ShowAsync();
        }
        finally
        {
            SizeChanged -= panel.Resize;
            drawDiagnostics = null;
        }
    });
}
