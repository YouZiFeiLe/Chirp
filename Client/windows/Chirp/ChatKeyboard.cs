using Windows.System;
using Windows.UI.Core;

namespace Chirp;

internal enum ChatKeyAction { PassThrough, Send, SuppressRepeat, Paste }

internal static class ChatKeyboard
{
    internal static ChatKeyAction KeyDown(VirtualKey key, CorePhysicalKeyStatus status, bool composing, Func<VirtualKey, bool> down)
    {
        if (key is not (VirtualKey.Enter or VirtualKey.V or VirtualKey.Insert) || composing ||
            down(VirtualKey.Menu) || down(VirtualKey.LeftWindows) || down(VirtualKey.RightWindows))
            return ChatKeyAction.PassThrough;
        var shift = down(VirtualKey.Shift);
        var control = down(VirtualKey.Control);
        if (key == VirtualKey.V && control && !shift || key == VirtualKey.Insert && shift && !control)
            return ChatKeyAction.Paste;
        // Both Return keys report Enter. The keypad's extended bit is not a modifier.
        if (key != VirtualKey.Enter || shift || control) return ChatKeyAction.PassThrough;
        return status.WasKeyDown ? ChatKeyAction.SuppressRepeat : ChatKeyAction.Send;
    }
}
