using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Streams;
using FileAttributes = System.IO.FileAttributes;

namespace Chirp;

// Keep the same file locked from thumbnail creation until the engine has opened it.
internal sealed class AttachmentSource : IDisposable
{
    internal string FilePath { get; }
    internal IRandomAccessStream Stream { get; }

    private AttachmentSource(FileStream file)
    {
        FilePath = file.Name;
        Stream = file.AsRandomAccessStream();
    }

    public void Dispose() => Stream.Dispose();

    internal async Task<(string Mime, byte[]? Thumbnail)> Prepare(bool imageOnly)
    {
        var size = Stream.Size;
        if (size > (imageOnly ? Images.MaxPreviewBytes : 100UL << 20)) throw new IOException("FILE_TOO_LARGE");
        if (size <= Images.MaxPreviewBytes && Images.MimeType(FilePath) is { } mime)
        {
            try { return (mime, await Images.Thumbnail(Stream)); }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                // Only an explicit file selection can fall back to a generic attachment.
                if (imageOnly) throw new IOException("ATTACHMENT_INVALID", e);
            }
        }
        if (imageOnly) throw new IOException("ATTACHMENT_INVALID");
        return ("application/octet-stream", null);
    }

    internal static AttachmentSource Open(string path)
    {
        if (!Path.IsPathFullyQualified(path) || path.Length <= 3 || !char.IsAsciiLetter(path[0]) ||
            path[1] != ':' || path[2] != '\\' || path.AsSpan(2).Contains(':') ||
            (File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
            throw new IOException("ATTACHMENT_INVALID");
        return new(File.OpenRead(path));
    }

    // A copied text selection can include a bitmap preview. Keep it in the editor.
    internal static bool IsImageOrFile(DataPackageView content) =>
        !content.Contains(StandardDataFormats.Text) &&
        (content.Contains(StandardDataFormats.Bitmap) || content.Contains(StandardDataFormats.StorageItems));

    internal static async Task<AttachmentSource?> Paste(DataPackageView content, string folder)
    {
        if (content.Contains(StandardDataFormats.StorageItems))
        {
            var items = await content.GetStorageItemsAsync();
            return items is [StorageFile file] && Images.MimeType(file.Path) != null ? Open(file.Path) : null;
        }

        // Only a bitmap needs a temporary copy. Windows removes it when both
        // the editor and the encryption worker have released their handles.
        var reference = await content.GetBitmapAsync();
        using var input = await reference.OpenReadAsync();
        var path = Path.Combine(folder, $"Chirp-{Guid.NewGuid().ToString("N")[..12]}.png");
        var output = new FileStream(path, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.Read, 4096,
            FileOptions.Asynchronous | FileOptions.DeleteOnClose);
        try
        {
            File.SetAttributes(path, FileAttributes.Temporary);
            var source = new AttachmentSource(output);
            await Images.WritePng(input, source.Stream);
            return source;
        }
        catch
        {
            output.Dispose();
            throw;
        }
    }
}
