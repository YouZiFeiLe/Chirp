package cn.youzifeile.chirp.ui

import android.content.ContentResolver
import android.content.ContentValues
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import cn.youzifeile.chirp.data.LOG_EXPORT_MIME
import cn.youzifeile.chirp.data.LogDestination
import cn.youzifeile.chirp.data.correctedLogFilename
import cn.youzifeile.chirp.data.logExportFilename
import java.io.IOException
import java.io.OutputStream

// Keep provider messages, paths and document names out of diagnostics.
internal class LogFilenameUnavailable : IOException()

private data class DocumentName(val value: String, val size: Long?) {
    val corrected = correctedLogFilename(value) ?: throw LogFilenameUnavailable()
}

private fun ContentResolver.documentName(uri: Uri): DocumentName {
    if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrBlank()) throw LogFilenameUnavailable()
    val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
    try {
        return query(uri, columns, null, null, null)?.use { cursor ->
            if (!cursor.moveToFirst()) throw LogFilenameUnavailable()
            val display = cursor.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)
            val size = cursor.getColumnIndex(OpenableColumns.SIZE)
            DocumentName(cursor.getString(display) ?: throw LogFilenameUnavailable(),
                if (size >= 0 && !cursor.isNull(size)) cursor.getLong(size) else null)
        } ?: throw LogFilenameUnavailable()
    } catch (_: Exception) {
        throw LogFilenameUnavailable()
    }
}

private fun ContentResolver.checkLogName(uri: Uri) {
    val name = documentName(uri)
    if (name.value != name.corrected) throw LogFilenameUnavailable()
}

/** The picker title is only a suggestion. Never infer a filename from an opaque document ID. */
internal class PickedLogDocument(
    private val resolver: ContentResolver,
    selected: Uri,
    private val suggested: String,
) : LogDestination {
    var target = selected
        private set
    private var opened = false
    private var disposable = false

    private fun checkOrRename() {
        val name = resolver.documentName(target)
        if (!opened) {
            // Only a new, empty picker result matching our generated title can be discarded.
            disposable = name.size == 0L && name.corrected == suggested
        }
        if (name.value == name.corrected) return
        // A picker may return an existing document selected for replacement.
        // Do not rename or truncate an unrelated nonempty file to repair a suffix.
        if (!opened) {
            val canRename = name.size == 0L || (name.size == null && name.corrected == suggested)
            if (!canRename) throw LogFilenameUnavailable()
        }
        val renamed = try {
            DocumentsContract.renameDocument(resolver, target, name.corrected)
        } catch (_: Exception) { null }
        if (renamed == null || renamed.scheme != ContentResolver.SCHEME_CONTENT ||
            renamed.authority != target.authority) throw LogFilenameUnavailable()
        // The old URI may have been revoked by the rename. Check the replacement
        // before using it for either writing or cleanup.
        val actual = resolver.documentName(renamed)
        if (!opened && actual.size != null && actual.size != 0L) throw LogFilenameUnavailable()
        // A provider can move the same document yet append .bin again. In that
        // case abort must clean up the new URI, never an unrelated document.
        if (actual.value != actual.corrected) {
            if (actual.corrected == name.corrected && (opened || actual.size == 0L)) target = renamed
            throw LogFilenameUnavailable()
        }
        target = renamed
    }

    override fun open(): OutputStream {
        checkOrRename()
        val stream = resolver.openOutputStream(target, "wt") ?: throw IOException()
        opened = true
        return stream
    }

    override fun commit() = checkOrRename()

    override fun abort() {
        if (disposable) {
            val removed = try { DocumentsContract.deleteDocument(resolver, target) } catch (_: Exception) { false }
            if (removed) return
        }
        // If a provider rewrote the extension on close and refuses a rename,
        // remove the exported bytes without deleting a user-selected document.
        if (opened) resolver.openOutputStream(target, "wt")?.close()
    }
}

/** Explicit fallback for pickers that cannot retain custom extensions. Only our own row is modified. */
internal class DownloadedLog(
    private val resolver: ContentResolver,
    private val title: String = logExportFilename(),
) : LogDestination {
    var target: Uri? = null
        private set

    private fun checkOrRename(uri: Uri) {
        val name = resolver.documentName(uri)
        if (name.value == name.corrected) return
        val fix = ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, name.corrected) }
        if (resolver.update(uri, fix, null, null) != 1) throw LogFilenameUnavailable()
        resolver.checkLogName(uri)
    }

    override fun open(): OutputStream {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, title)
            put(MediaStore.MediaColumns.MIME_TYPE, LOG_EXPORT_MIME)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw IOException()
        target = uri
        checkOrRename(uri)
        return resolver.openOutputStream(uri, "wt") ?: throw IOException()
    }

    override fun commit() {
        val uri = checkNotNull(target)
        checkOrRename(uri)
        val publish = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
        if (resolver.update(uri, publish, null, null) != 1) throw IOException()
        // MediaStore can append " (1)" *after* an unknown extension at publication.
        checkOrRename(uri)
    }

    override fun abort() {
        target?.let { resolver.delete(it, null, null) }
    }
}
