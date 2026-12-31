package cn.youzifeile.chirp.ui

import android.content.ContentResolver
import android.net.Uri
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.*

@Composable
internal fun LogScreen(event: LogEvent) {
    DisposableEffect(event) {
        val log = ClientLog.current
        val generation = log?.generation ?: 0
        log?.screen(event, true, generation)
        onDispose { log?.screen(event, false, generation) }
    }
}

@Composable
internal fun LogSettingsRow(open: () -> Unit) {
    SettingRow(R.drawable.ic_info, stringResource(R.string.log_management), stringResource(R.string.log_management_detail),
        open, tone = ChirpTone.Neutral, gull = GullPose.Journal)
}

/** Only the current process can deliver the exact private snapshot that opened the picker. */
private class LogActions(private val logs: ClientLog) : ViewModel() {
    enum class Step { Idle, Preparing, Ready, Choosing, Writing, Clearing }
    var step by mutableStateOf(Step.Idle)
        private set
    val busy get() = step != Step.Idle
    var notice by mutableStateOf<Int?>(null)
        private set
    private var preparation: Job? = null
    private class Pending(val token: String, val title: String = logExportFilename())
    private var snapshot: Pending? = null

    fun toggle(enabled: Boolean) {
        notice = null
        logs.setEnabled(enabled)
    }

    fun prepare(downloads: ContentResolver? = null) {
        if (busy) return
        step = Step.Preparing
        notice = null
        preparation = viewModelScope.launch {
            try {
                val result = withContext(NonCancellable) { logs.prepareExport() }
                if (!isActive) {
                    result?.let(logs::abandonExport)
                    return@launch
                }
                if (result == null) {
                    notice = R.string.logs_empty
                    step = Step.Idle
                } else if (downloads != null) {
                    write(result, DownloadedLog(downloads))
                } else {
                    snapshot = Pending(result)
                    step = Step.Ready
                }
            } catch (e: Exception) {
                ensureActive()
                notice = R.string.logs_export_failed
                step = Step.Idle
            }
        }
    }

    fun choose(open: (String) -> Unit) {
        if (step != Step.Ready) return
        val pending = snapshot ?: return
        step = Step.Choosing
        try { open(pending.title) }
        catch (_: Exception) {
            logs.abandonExport(pending.token, failed = true)
            snapshot = null
            step = Step.Idle
            notice = R.string.logs_picker_failed
        }
    }

    fun result(resolver: ContentResolver, uri: Uri?) {
        if (step != Step.Choosing) return
        val pending = snapshot ?: return
        snapshot = null
        write(pending.token, uri?.let { PickedLogDocument(resolver, it, pending.title) })
    }

    private fun write(name: String, destination: LogDestination?) {
        step = Step.Writing
        viewModelScope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                logs.finishExport(name, destination)
                notice = when (destination) {
                    null -> null
                    is DownloadedLog -> R.string.logs_downloaded
                    else -> R.string.logs_exported
                }
            } catch (e: Exception) {
                ensureActive()
                notice = if (e is LogFilenameUnavailable && destination is PickedLogDocument)
                    R.string.logs_name_unavailable else R.string.logs_export_failed
            } finally { step = Step.Idle }
        }
    }

    fun clear() {
        if (busy) return
        step = Step.Clearing
        notice = null
        viewModelScope.launch {
            try { logs.clear(); notice = R.string.logs_cleared }
            catch (e: Exception) { ensureActive(); notice = R.string.logs_clear_failed }
            finally { step = Step.Idle }
        }
    }

    fun leave() {
        preparation?.cancel()
        preparation = null
        snapshot?.let { logs.abandonExport(it.token) }
        snapshot = null
        notice = null
        if (step != Step.Writing && step != Step.Clearing) step = Step.Idle
    }

    override fun onCleared() = leave()
}

@Composable
internal fun LogSettings(activity: ComponentActivity, logs: ClientLog = (activity.application as ChirpApplication).logs, back: () -> Unit) {
    LogScreen(LogEvent.logSettings)
    val enabled by logs.enabled.collectAsStateWithLifecycle()
    val actions = viewModel { LogActions(logs) }
    var confirm by remember { mutableStateOf(false) }
    val resolver = activity.applicationContext.contentResolver
    val create = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(LOG_EXPORT_MIME)) { uri ->
        actions.result(resolver, uri)
    }
    DisposableEffect(activity, actions) {
        onDispose { if (!activity.isChangingConfigurations) actions.leave() }
    }
    LaunchedEffect(actions.step) {
        if (actions.step == LogActions.Step.Ready) actions.choose { create.launch(it) }
    }
    SettingsPage(stringResource(R.string.log_management), back) {
        SettingsGroup {
            SettingSwitchRow(stringResource(R.string.log_recording), enabled, actions::toggle,
                supporting = stringResource(R.string.log_retention), enabled = !actions.busy, gull = GullPose.Journal)
            SettingsDivider()
            Detail(stringResource(R.string.log_privacy), Modifier.padding(horizontal = 16.dp, vertical = 14.dp))
        }
        val message = actions.notice
        val feedback = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 14.dp)
            .semantics { liveRegion = LiveRegionMode.Polite }
        SettingsGroup {
            SettingRow(R.drawable.ic_share, stringResource(R.string.export_logs), stringResource(R.string.log_export_detail),
                enabled = !actions.busy, onClick = { actions.prepare() })
            when (message) {
                R.string.logs_exported, R.string.logs_downloaded -> Note(R.drawable.ic_check, stringResource(message), feedback,
                    color = LocalChirpTones.current.mint.ink)
                R.string.logs_empty -> Column(feedback, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Note(R.drawable.ic_info, stringResource(message), color = MaterialTheme.colorScheme.primary)
                    Detail(stringResource(if (enabled) R.string.log_repeat_problem else R.string.log_empty_help))
                }
                R.string.logs_name_unavailable, R.string.logs_picker_failed -> {
                    Notice(stringResource(message), feedback, isError = true)
                    SettingRow(R.drawable.ic_download_file, stringResource(R.string.logs_save_downloads),
                        enabled = !actions.busy, onClick = { actions.prepare(resolver) })
                }
                R.string.logs_export_failed ->
                    Notice(stringResource(message), feedback, isError = true)
            }
            SettingsDivider()
            SettingRow(R.drawable.ic_delete, stringResource(R.string.clear_logs), onClick = { confirm = true },
                enabled = !actions.busy, destructive = true)
            when (message) {
                R.string.logs_cleared -> Note(R.drawable.ic_check, stringResource(message), feedback,
                    color = LocalChirpTones.current.mint.ink)
                R.string.logs_clear_failed -> Notice(stringResource(message), feedback, isError = true)
                else -> Unit
            }
        }
        if (actions.busy) LinearProgressIndicator(Modifier.fillMaxWidth().clip(androidx.compose.foundation.shape.CircleShape))
    }
    if (confirm) ConfirmDestructiveAction(R.string.clear_logs, stringResource(R.string.clear_logs_confirm), R.string.clear_logs,
        close = { confirm = false }, action = actions::clear, enabled = !actions.busy)
}
