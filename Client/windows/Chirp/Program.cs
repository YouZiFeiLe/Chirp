#if CHIRP_UNPACKAGED
namespace Chirp;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args is [var action, var storage] && action is "--clear-windows-hello" or "--clear-windows-hello-interactive")
        {
            // The uninstaller passes the same per-user data path as the UI.
            // Only its hash is used to address the Chirp key in Passport.
            if (!Path.IsPathFullyQualified(storage)) return 1;
            try
            {
                new WindowsHelloLoginKey(storage).Delete(action == "--clear-windows-hello-interactive" ? (nint)0 : null);
                return 0;
            }
            catch (Exception e) { return e.HResult != 0 ? e.HResult : 1; }
        }

        using var running = new Mutex(false, @"Local\cn.youzifeile.Chirp.Desktop.Running");
        if (Mutex.TryOpenExisting(@"Local\cn.youzifeile.Chirp.Desktop.Uninstalling", out var uninstalling))
        {
            uninstalling.Dispose();
            return 1;
        }
        XamlGeneratedProgram.XamlGeneratedMain();
        return 0;
    }
}
#endif
