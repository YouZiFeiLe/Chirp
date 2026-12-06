package cn.youzifeile.chirp.ui

import android.Manifest
import android.content.pm.PackageManager
import android.os.SystemClock
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.CallController
import cn.youzifeile.chirp.media.CallState
import cn.youzifeile.chirp.media.memberAudioStatus
import java.io.IOException
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.delay

internal data class ServiceFeedback(
    val blocked: Boolean = false,
    val loginExpires: Long = 0,
    val time: ServerSample? = null,
    val diagnostics: PersonalDiagnostics? = null,
    val unavailable: Boolean = false,
    val dismissed: Set<String>? = null,
    val dialog: Boolean = false,
)

internal val MainState.maintenanceBlocked get() = feedback.blocked || directory?.maintenance?.active == true

internal fun MainState.reminderKey(reminder: ExpiryReminder): String? {
    val identity = when (reminder.kind) {
        ExpiryKind.Login -> profileSession
        ExpiryKind.Device -> accountDevice?.leaf
    } ?: return null
    return reminder.fingerprint(connection?.origin?.toString() ?: return null, identity)
}

internal val LocalServerSample = compositionLocalOf<ServerSample?> { null }

@Composable
private fun elapsed(): Long {
    val owner = LocalLifecycleOwner.current
    val now by produceState(SystemClock.elapsedRealtime(), owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) { value = SystemClock.elapsedRealtime(); delay(1000) }
        }
    }
    return now
}

private fun date(seconds: Long) = DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.MEDIUM).format(Date(seconds * 1000))

@Composable
private fun duration(seconds: Long): String {
    val s = seconds.coerceAtLeast(0)
    val clock = "%02d:%02d:%02d".format(s / 3600 % 24, s / 60 % 60, s % 60)
    return if (s < 86400) clock else stringResource(R.string.feedback_days, s / 86400, clock)
}

@Composable
internal fun joinProgressLabel(progress: JoinProgress?, default: Int): String {
    val deadline = when (progress) {
        is JoinProgress.Waiting -> progress.expiresAt
        is JoinProgress.Full -> progress.expiresAt
        null -> return stringResource(default)
        else -> return stringResource(R.string.room_coordinating_keys)
    }
    val message = when (progress) {
        is JoinProgress.Waiting -> stringResource(R.string.feedback_waiting, progress.position)
        is JoinProgress.Full -> stringResource(R.string.feedback_queue_full, progress.retrySeconds)
    }
    val now = LocalServerSample.current?.now(elapsed()) ?: return message
    return message + " · " + stringResource(R.string.feedback_reservation, duration(deadline - now))
}

@Composable
internal fun FeedbackNotices(state: MainState, model: MainViewModel, showWaiting: Boolean) {
    val now = state.feedback.time?.now(elapsed())
    val notice = if (now == null || state.feedback.dismissed == null) null else listOfNotNull(
        state.feedback.loginExpires.takeIf { it > 0 }?.let { ExpiryKind.Login.reminder(it, now) },
        state.accountDevice?.deadline?.let { ExpiryKind.Device.reminder(it, now) },
    ).filter { state.reminderKey(it) !in state.feedback.dismissed }.minByOrNull { it.deadline }
    val joining = showWaiting && state.preparingRoom != null
    if (!state.maintenanceBlocked && notice == null && !joining) return
    Surface(color = MaterialTheme.colorScheme.secondaryContainer) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().heightIn(max = 144.dp)
            .verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (joining) Row(verticalAlignment = Alignment.CenterVertically) {
                Text(joinProgressLabel(state.joinProgress, R.string.joining_voice), Modifier.weight(1f))
                TextButton(model::cancelJoin) { Text(stringResource(R.string.cancel)) }
            }
            if (state.maintenanceBlocked) {
                val end = state.directory?.maintenance?.takeIf { it.active }?.deadlineAt
                val whenText = when {
                    end == null || now == null -> ""
                    end <= now -> stringResource(R.string.feedback_overdue)
                    else -> stringResource(R.string.feedback_planned, date(end), duration(end - now))
                }
                Text(listOf(stringResource(R.string.feedback_maintenance), whenText).filter(String::isNotEmpty).joinToString(" "),
                    style = MaterialTheme.typography.bodyMedium)
            }
            if (notice != null && now != null) Row(verticalAlignment = Alignment.CenterVertically) {
                val login = notice.kind == ExpiryKind.Login
                val label = if (notice.deadline <= now) {
                    stringResource(if (login) R.string.feedback_login_expired else R.string.feedback_device_expired)
                } else stringResource(if (login) R.string.feedback_login_warning else R.string.feedback_device_warning,
                    duration(notice.deadline - now))
                Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                TextButton({ model.showDiagnostics(true) }) { Text(stringResource(R.string.feedback_details)) }
                TextButton({ model.dismissReminder(notice) }) { Text(stringResource(R.string.feedback_dismiss)) }
            }
        }
    }
}

@Composable
internal fun FeedbackDialogs(state: MainState, call: CallState, model: MainViewModel) {
    if (state.joinProgress == JoinProgress.ConfirmFallback) {
        ChirpDialog(onDismissRequest = model::cancelJoin, title = { Text(stringResource(R.string.feedback_fallback)) },
            text = { Text(stringResource(R.string.feedback_fallback_help)) },
            confirmButton = { Button(model::acceptFallback, enabled = !state.maintenanceBlocked) {
                Text(stringResource(R.string.feedback_continue))
            } },
            dismissButton = { TextButton(model::cancelJoin) { Text(stringResource(R.string.cancel)) } })
    } else if (state.feedback.dialog) {
        val close = { model.showDiagnostics(false) }
        ChirpDialog(onDismissRequest = close, title = { Text(stringResource(R.string.feedback_title)) },
            text = { DiagnosticContents(state, call, model.calls) },
            confirmButton = { TextButton(close) { Text(stringResource(R.string.close)) } },
            dismissButton = { TextButton(model::refreshDiagnostics) { Text(stringResource(R.string.feedback_refresh)) } })
    }
}

@Composable
private fun Fact(label: Int, value: String?) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(stringResource(label), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value ?: stringResource(R.string.feedback_unknown), style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun deadlineText(end: Long?, now: Long?): String? {
    if (end == null || end <= 0 || now == null) return null
    return date(end) + " · " + if (end <= now) stringResource(R.string.feedback_elapsed)
        else stringResource(R.string.feedback_remaining, duration(end - now))
}

@Composable
private fun DiagnosticContents(state: MainState, call: CallState, controller: CallController) {
    val elapsed = elapsed()
    val now = state.feedback.time?.now(elapsed)
    val report = state.feedback.diagnostics?.takeIf { elapsed - it.time.elapsedMS in 0..75_000 }
    val current = now?.let { report?.current(call.room?.id, call.entryID, it) }
    val context = LocalContext.current
    val audio by controller.audio.state.collectAsStateWithLifecycle()
    val granted = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (state.feedback.unavailable) Text(stringResource(R.string.feedback_unavailable))
        Fact(R.string.feedback_login, deadlineText(state.feedback.loginExpires, now))
        Fact(R.string.feedback_device, deadlineText(state.accountDevice?.deadline, now))
        Text(stringResource(R.string.feedback_expiry_help), style = MaterialTheme.typography.bodySmall)
        HorizontalDivider()
        Fact(R.string.feedback_call, call.status())
        if (state.preparingRoom != null) Text(joinProgressLabel(state.joinProgress, R.string.joining_voice))
        if (call.entryID != null) {
            Fact(R.string.feedback_admission, deadlineText(current?.expires, now))
            val group = call.information?.takeIf { it.fresh(elapsed) }
            Fact(R.string.info_round_label, group?.let { stringResource(R.string.info_round, (it.epoch + 1UL).toString()) })
            Fact(R.string.feedback_rotation, group?.countdown(elapsed)?.let { duration(it) })
            Fact(R.string.feedback_mic, stringResource(when {
                !granted -> R.string.feedback_no_permission
                call.micOn -> R.string.feedback_on
                call.micRequested -> R.string.feedback_mic_pending
                else -> R.string.feedback_off
            }))
            Fact(R.string.feedback_listening, stringResource(if (call.listening && !call.held) R.string.feedback_on else R.string.feedback_off))
            Fact(R.string.feedback_input, audio.inputs.firstOrNull { it.id == audio.input }?.name)
            Fact(R.string.audio_output, call.endpoint?.outputLabel())
            val members = call.members.associateBy { it.identity }
            val tracks = call.diagnostics.filter { it.identity in members && elapsed - it.measuredAt in 0..10_000 }
            val last = tracks.filter { it.encrypted }.mapNotNull { it.lastDecryptedAt }.filter { it <= elapsed }.maxOrNull()
            Fact(R.string.feedback_audio, last?.let { stringResource(R.string.feedback_ago, duration((elapsed - it) / 1000)) })
            val unknown = stringResource(R.string.feedback_unknown)
            for (track in tracks) {
                val member = members.getValue(track.identity)
                val status = memberAudioStatus(member.present, listOf(track))
                Text(member.name + " · " + stringResource(status.label()), style = MaterialTheme.typography.labelLarge)
                Text(stringResource(R.string.feedback_track, track.lost?.toString() ?: unknown, track.received?.toString() ?: unknown,
                    track.jitterMS?.toLong()?.toString() ?: unknown, track.roundTripMS?.toLong()?.toString() ?: unknown))
            }
            Text(stringResource(R.string.feedback_audio_help), style = MaterialTheme.typography.bodySmall)
            HorizontalDivider()
            Fact(R.string.feedback_stream, current?.let { stringResource(when (it.stream) {
                AttachmentConnection.Connected -> R.string.feedback_connected
                AttachmentConnection.Grace -> R.string.feedback_grace
                AttachmentConnection.Disconnected -> R.string.feedback_disconnected
                AttachmentConnection.Unavailable -> R.string.feedback_stream_unavailable
                AttachmentConnection.Unknown -> R.string.feedback_unknown
            }) })
            Fact(R.string.feedback_files, current?.let { stringResource(R.string.feedback_counts, it.uploads, it.paused, it.pending) })
            Fact(R.string.feedback_policy, stringResource(when (call.attachmentPolicy) {
                AttachmentPolicy.Normal -> R.string.feedback_normal
                AttachmentPolicy.Constrained -> R.string.feedback_constrained
                AttachmentPolicy.Paused -> R.string.feedback_paused
            }))
        }
        Text(stringResource(R.string.feedback_local), style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
private fun counts(d: DeliverySummary) = stringResource(R.string.delivery_counts, d.received, d.total, d.pending, d.skipped)

@Composable
internal fun DeliveryStatus(id: String, cacheRevision: Long, summary: DeliveryReport, controller: CallController) {
    var open by remember(id, cacheRevision) { mutableStateOf(false) }
    TextButton({ open = true }) { Text(counts(summary.counts)) }
    if (!open) return
    val owner = LocalLifecycleOwner.current
    var detail by remember(id, cacheRevision, summary) { mutableStateOf<DeliveryReport?>(null) }
    LaunchedEffect(owner, id, cacheRevision, summary) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            detail = null
            // The catalog observes delivery revisions. Only an open terminal
            // detail needs to poll for independent filesystem cleanup.
            while (true) {
                val next = try { controller.delivery(id, summary.revision, cacheRevision) } catch (e: IOException) {
                    detail = null
                    if (e is ChirpException && !e.temporaryAttachmentError()) break
                    delay(10_000)
                    continue
                }
                detail = next
                if (next == null || !next.terminal || next.copyState == ServerCopy.Removed) break
                delay(5_000)
            }
        }
    }
    val shown = detail ?: summary
    val now = LocalServerSample.current?.now(elapsed())
    ChirpDialog(onDismissRequest = { open = false }, title = { Text(stringResource(R.string.delivery_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(counts(shown.counts))
                Text(stringResource(R.string.delivery_help))
                if (!shown.terminal) Fact(R.string.delivery_deadline, deadlineText(shown.expiresAt, now))
                else Fact(R.string.delivery_copy, stringResource(when (detail?.copyState) {
                    ServerCopy.Pending -> R.string.delivery_pending
                    ServerCopy.Removed -> R.string.delivery_removed
                    else -> R.string.feedback_unknown
                }))
            }
        }, confirmButton = { TextButton({ open = false }) { Text(stringResource(R.string.close)) } })
}
