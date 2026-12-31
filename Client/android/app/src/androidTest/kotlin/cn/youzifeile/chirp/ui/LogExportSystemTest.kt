package cn.youzifeile.chirp.ui

import android.content.Context
import android.content.pm.ApplicationInfo
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.data.ChirpLogStore
import cn.youzifeile.chirp.data.ClientLog
import cn.youzifeile.chirp.data.LOG_EXPORT_MIME
import java.io.File
import java.util.UUID
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Explicit opt-in on a blank emulator. Uses the actual system picker and Downloads collection. */
class LogExportSystemTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val resolver = context.contentResolver

    private suspend fun createDocument(title: String, checkFile: suspend (PickedLogDocument) -> Unit) {
        val result = LinkedBlockingQueue<Uri>()
        ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
            scenario.onActivity { activity ->
                activity.activityResultRegistry.register("create-test-log",
                    ActivityResultContracts.CreateDocument(LOG_EXPORT_MIME)) { it?.let(result::offer) }.launch(title)
            }
            val automation = instrumentation.uiAutomation
            val end = SystemClock.elapsedRealtime() + 10_000
            while (true) {
                check(SystemClock.elapsedRealtime() < end) { "System save button not found" }
                val root = automation.rootInActiveWindow
                val pkg = root?.packageName?.toString()
                if (root != null && pkg in listOf("com.google.android.documentsui", "com.android.documentsui") &&
                    root.findAccessibilityNodeInfosByText(title.substringBeforeLast('.')).any { it.isEditable }) {
                    val button = listOf("android:id/button1", "$pkg:id/button_save", "$pkg:id/save")
                        .firstNotNullOfOrNull { view ->
                            root.findAccessibilityNodeInfosByViewId(view).singleOrNull { it.isEnabled && it.isVisibleToUser }
                        }
                    if (button != null) {
                        check(button.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                        break
                    }
                }
                SystemClock.sleep(100)
            }
            // The picker grants the calling activity temporary access to the URI.
            val suggested = title.substringBeforeLast('.') + ".chirplog"
            val doc = PickedLogDocument(resolver, checkNotNull(result.poll(10, TimeUnit.SECONDS)), suggested)
            try { checkFile(doc) } finally { DocumentsContract.deleteDocument(resolver, doc.target) }
        }
    }

    private fun verify(uri: Uri) {
        val filename = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)!!.use {
            check(it.moveToFirst())
            it.getString(0)
        }
        check(filename.endsWith(".chirplog") && !filename.contains(".bin")) { "Unexpected final extension" }
        val file = File.createTempFile("readback-", ".chirplog", context.cacheDir)
        try {
            checkNotNull(resolver.openInputStream(uri)).use { input -> file.outputStream().use { input.copyTo(it) } }
            SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                assertEquals("ok", DatabaseUtils.stringForQuery(db, "PRAGMA integrity_check", null))
                assertEquals(1L, DatabaseUtils.longForQuery(db,
                    "SELECT count(*) FROM settings WHERE event='recordingEnabled'", null))
            }
        } finally { file.delete() }
    }

    @Test fun systemPickerAndLocalDownloadsKeepTheExtensionAndDatabase() = runBlocking {
        assumeTrue(InstrumentationRegistry.getArguments().getString("chirpLogDocuments") == "1")
        check(Build.HARDWARE in setOf("ranchu", "goldfish"))
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        val id = "log-test-${UUID.randomUUID()}"
        val directory = File(context.noBackupFilesDir, id)
        val logs = ClientLog(ChirpLogStore(directory), context.getSharedPreferences(id, Context.MODE_PRIVATE), emptySet())
        try {
            logs.start()
            logs.setEnabled(true)
            val title = "$id.chirplog"
            createDocument(title) { doc ->
                logs.finishExport(checkNotNull(logs.prepareExport()), doc)
                verify(doc.target)
            }
            // Simulate a picker replacing the extension, exercising the real
            // DocumentsProvider rename and any new URI grant it returns.
            createDocument("$id.bin") { doc ->
                logs.finishExport(checkNotNull(logs.prepareExport()), doc)
                verify(doc.target)
            }
            val copies = List(3) { DownloadedLog(resolver, title) }
            try {
                for (copy in copies) logs.finishExport(checkNotNull(logs.prepareExport()), copy)
                assertEquals(copies.size, copies.map { it.target }.distinct().size)
                for (copy in copies) verify(checkNotNull(copy.target))
            } finally {
                copies.forEach { it.abort() }
            }
        } finally {
            logs.clear()
            logs.close()
            directory.delete()
            context.deleteSharedPreferences(id)
        }
        Unit
    }
}
