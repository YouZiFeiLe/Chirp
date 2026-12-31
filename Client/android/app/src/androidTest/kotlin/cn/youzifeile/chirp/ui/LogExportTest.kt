package cn.youzifeile.chirp.ui

import android.content.Context
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.data.ChirpLogStore
import cn.youzifeile.chirp.data.ClientLog
import cn.youzifeile.chirp.media.FixtureDocument
import java.io.File
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class LogExportTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val id = "export-${UUID.randomUUID()}"
    private val directory = File(context.noBackupFilesDir, id)
    private val logs = ClientLog(ChirpLogStore(directory), context.getSharedPreferences(id, Context.MODE_PRIVATE), emptySet())
    private val title = "Android_2026-12-30_162402Z.chirplog"
    private val output = File(context.cacheDir, id)

    // The SAF document ID is deliberately unrelated to the display name. No
    // exported provider, storage access or real picker is needed for these cases.
    private class Picker(file: File) : FixtureDocument(file) {
        val initial = DocumentsContract.buildDocumentUri("example.test", "opaque")
        val replacement = DocumentsContract.buildDocumentUri("example.test", "renamed")
        var rename: ((String) -> Uri)? = null
        var deletedUri: Uri? = null
        val deleted get() = deletedUri != null
        val writes = mutableListOf<Uri>()

        override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
            // DocumentsContract's public methods use the following provider protocol.
            return when (method) {
                "android:renameDocument" -> {
                    val requested = checkNotNull(extras?.getString(OpenableColumns.DISPLAY_NAME))
                    val result = rename?.invoke(requested) ?: throw UnsupportedOperationException()
                    Bundle().apply { putParcelable("uri", result) }
                }
                "android:deleteDocument" -> {
                    deletedUri = checkNotNull(extras?.getParcelable("uri", Uri::class.java))
                    file.delete()
                    Bundle()
                }
                else -> error("Unexpected call")
            }
        }

        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
            writes += uri
            return super.openFile(uri, mode)
        }
    }

    @Before fun start() {
        logs.start()
        logs.setEnabled(true)
    }

    @After fun clean() {
        runBlocking { logs.clear() }
        logs.close()
        directory.delete()
        output.delete()
        context.deleteSharedPreferences(id)
    }

    private fun save(provider: Picker, uri: Uri = provider.initial) = runBlocking {
        logs.finishExport(checkNotNull(logs.prepareExport()), PickedLogDocument(provider.resolver, uri, title))
    }

    private fun checkDatabase() {
        SQLiteDatabase.openDatabase(output.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            assertEquals("ok", DatabaseUtils.stringForQuery(db, "PRAGMA integrity_check", null))
            assertEquals(1L, DatabaseUtils.longForQuery(db, "SELECT count(*) FROM settings WHERE event='recordingEnabled'", null))
        }
    }

    @Test fun pickerSuffixIsRepairedAndOnlyTheReturnedUriReceivesTheSnapshot() {
        for (bad in listOf(title.removeSuffix(".chirplog") + ".bin", "$title.bin", "我的记录", "my.log.CHIRPLOG")) {
            val doc = Picker(output).apply {
                name = bad
                size = 0
                rename = { corrected -> name = corrected; replacement }
            }
            save(doc)
            assertEquals(listOf(doc.replacement), doc.writes)
            assertEquals(when (bad) {
                "我的记录" -> "我的记录.chirplog"
                "my.log.CHIRPLOG" -> "my.log.chirplog"
                else -> title
            }, doc.name)
            checkDatabase()
            output.delete()
        }
    }

    @Test fun invalidOrHiddenNameCannotFallBackToTheUriOrTheSuggestedTitle() {
        for (bad in listOf("", "../other.bin", ".bin")) {
            val doc = Picker(output).apply { name = bad }
            assertThrows(LogFilenameUnavailable::class.java) { save(doc, Uri.parse("content://example.test/$title")) }
            assertTrue(doc.writes.isEmpty())
            assertFalse(doc.deleted)
        }
        val doc = Picker(output).apply { name = title }
        assertThrows(LogFilenameUnavailable::class.java) { save(doc, Uri.fromFile(output)) }
        assertTrue(doc.writes.isEmpty())
    }

    @Test fun refusedOrIgnoredRenameFailsBeforeWritingAndCleansTheEmptyGeneratedPlaceholder() {
        for (ignored in listOf(false, true)) {
            val doc = Picker(output).apply {
                name = "$title.bin"
                size = 0
                if (ignored) rename = { initial }
            }
            assertThrows(LogFilenameUnavailable::class.java) { save(doc) }
            assertTrue(doc.writes.isEmpty())
            assertTrue(doc.deleted)
        }
    }

    @Test fun providerCanChangeTheSuffixWhenItClosesTheStream() {
        val doc = Picker(output).apply {
            name = title
            onQuery = { if (opens == 1 && file.length() > 0 && name == title) {
                name = "$title.bin"
                onQuery = {}
            } }
            rename = { corrected -> name = corrected; initial }
        }
        save(doc)
        assertEquals(listOf(doc.initial), doc.writes)
        assertEquals(title, doc.name)
        checkDatabase()
    }

    @Test fun aRenameCannotRedirectTheLogToAnotherProvider() {
        val doc = Picker(output).apply {
            name = "custom.bin"
            size = 0
            rename = { corrected ->
                name = corrected
                DocumentsContract.buildDocumentUri("other.test", "redirected")
            }
        }
        assertThrows(LogFilenameUnavailable::class.java) { save(doc) }
        assertFalse(doc.deleted)
        assertTrue(doc.writes.isEmpty())
    }

    @Test fun lateRenameThatMovesTheFileButKeepsBinCleansUpAtTheNewUri() {
        val doc = Picker(output).apply {
            name = title
            size = 0
            onQuery = { if (opens > 0) name = "$title.bin" }
            rename = { replacement }
        }
        assertThrows(LogFilenameUnavailable::class.java) { save(doc) }
        assertEquals(doc.replacement, doc.deletedUri)
        assertFalse(output.exists())
    }

    @Test fun uncorrectableUserNamedDocumentIsEmptiedButNeverDeleted() {
        val doc = Picker(output).apply {
            name = "custom.chirplog"
            onQuery = { if (opens > 0) name = "custom.bin" }
        }
        assertThrows(LogFilenameUnavailable::class.java) { save(doc) }
        assertFalse(doc.deleted)
        assertTrue(output.exists())
        assertEquals(0L, output.length())
    }

    @Test fun uncorrectableChangeAfterCloseRollsBackAndCountsAsFailure() {
        val doc = Picker(output).apply {
            name = title
            size = 0
            onQuery = { if (opens > 0) name = "$title.bin" }
        }
        assertThrows(LogFilenameUnavailable::class.java) { save(doc) }
        assertTrue(doc.deleted)
        assertFalse(output.exists())
        save(Picker(output).apply { name = title })
        SQLiteDatabase.openDatabase(output.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            assertEquals(1L, DatabaseUtils.longForQuery(db,
                "SELECT count(*) FROM settings WHERE event='exportLogs' AND outcome='failed'", null))
        }
    }
}
