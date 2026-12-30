@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package cn.youzifeile.chirp.ui

import android.os.SystemClock
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.media.*
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.delay

@Composable
internal fun CallInformation(call: CallState, close: () -> Unit) {
    RoomDetailSheet(stringResource(R.string.key_details), close) { KeyStatusPanel(call) }
}

@Composable
internal fun RoomDetailSheet(
    title: String, close: () -> Unit, subject: String? = null, body: @Composable ColumnScope.() -> Unit,
) {
    val sheet = rememberBottomSheetState(initialValue = SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded))
    ModalBottomSheet(
        onDismissRequest = close,
        sheetState = sheet,
        sheetMaxWidth = 560.dp,
        containerColor = MaterialTheme.colorScheme.surface,
        scrimColor = roomSheetScrim(),
    ) {
        val scroll = rememberScrollState()
        val threshold = with(LocalDensity.current) { 40.dp.roundToPx() }
        val showSubject by remember(scroll, threshold) { derivedStateOf { scroll.value >= threshold } }
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                if (subject != null && showSubject) Text(subject,
                    maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.titleSmall)
            }
            IconButton(close) { Glyph(R.drawable.ic_close, label = stringResource(R.string.close)) }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)
            .dialogScroll(MaterialTheme.colorScheme.surface, scroll)
            .padding(top = 12.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp), content = body)
    }
}

@Composable
private fun rotationTime(sample: Rotation?): Long {
    var now by remember(sample) { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(sample) {
        if (sample == null) return@LaunchedEffect
        while (now < sample.expires) {
            delay((sample.expires - now).coerceIn(1, 250))
            now = SystemClock.elapsedRealtime()
        }
    }
    return now
}

private val CallState.visibleSchedule get() = keys?.takeIf {
    if (it.previous) switchingKeys else dataReady && !recoveringVoice &&
        (!held || it.mode == ScheduleMode.Confirmed)
}

@Composable
internal fun RotationRing(call: CallState) {
    val schedule = call.visibleSchedule ?: return
    val now = rotationTime(schedule.sample)
    val fraction = schedule.ringFraction(now, call.members.size) ?: return
    CircularProgressIndicator({ fraction }, Modifier.size(36.dp).clearAndSetSemantics {},
        strokeWidth = 2.dp, trackColor = LocalChirpPalette.current.hairline)
}

@Composable
internal fun KeyStatusPanel(call: CallState) {
    val schedule = call.visibleSchedule
    val sample = schedule?.sample
    val now = rotationTime(sample)
    if (schedule == null || sample == null || sample.remainingSeconds(now, call.members.size) == null) {
        val connecting = !call.chatVisible && call.phase in setOf(CallPhase.Joining, CallPhase.Securing)
        val beforeAdmission = connecting && !call.admitted
        val request = if (beforeAdmission) call.waiting.singleOrNull { it.id == call.entryID } else null
        val remaining = request?.let { secondsUntil(it.expires) }
        val protected = !connecting && call.showEncryption()
        KeyBanner(stringResource(when {
            protected -> R.string.keys_not_current
            !beforeAdmission -> R.string.keys_current
            remaining == 0L -> R.string.your_request
            request != null -> R.string.waiting_place
            else -> R.string.requesting_place
        }),
            stringResource(when {
                remaining == 0L -> R.string.waiting_elapsed
                request != null -> R.string.waiting_for_room
                beforeAdmission -> R.string.keys_waiting_to_join
                connecting -> R.string.keys_connecting
                protected -> R.string.keys_protected
                else -> R.string.keys_not_current
            })) {
            Detail(stringResource(when {
                remaining == 0L -> R.string.place_elapsed
                beforeAdmission -> R.string.keys_waiting_help
                connecting -> R.string.keys_establishing
                else -> R.string.keys_unavailable
            }))
            if (remaining != null && remaining > 0L) {
                Note(R.drawable.ic_clock, stringResource(R.string.waiting_time, clockDuration(remaining)),
                    Modifier.padding(top = 6.dp))
            }
        }
        return
    }

    val updating = sample.candidate != null || schedule.mode == ScheduleMode.UpdatingReports
    val label = stringResource(if (schedule.previous) R.string.keys_previous else R.string.keys_current)
    val headline = when {
        schedule.previous -> stringResource(R.string.switching_keys)
        call.showEncryption() -> stringResource(R.string.keys_protected)
        else -> call.status()
    }
    KeyBanner(label + " · " + stringResource(R.string.key_round, sample.number), headline) {
        if (schedule.previous) Detail(stringResource(R.string.rechecking_room))
        if (updating) {
            KeyReports(schedule)
            val automatic = if (schedule.progress == KeyProgress.Waiting) R.string.keys_automatic_switch else R.string.keys_automatic
            Note(R.drawable.ic_info, stringResource(automatic), Modifier.padding(top = 6.dp))
            if (!schedule.previous) HorizontalDivider(Modifier.padding(vertical = 8.dp),
                thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
        }
        if (schedule.previous) return@KeyBanner
        val seconds = schedule.countdown(now)
        // Reports can arrive before the deadline, and confirmation can finish after it.
        val fraction = if (seconds == 0L) 0f else schedule.ringFraction(now, call.members.size)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            if (seconds != null && fraction != null) {
                val time = stringResource(R.string.key_seconds, seconds)
                val estimate = if (seconds == 0L) time else stringResource(R.string.keys_estimate, seconds)
                Box(Modifier.size(88.dp).clearAndSetSemantics { contentDescription = estimate },
                    contentAlignment = Alignment.Center) {
                    CircularProgressIndicator({ fraction }, Modifier.fillMaxSize(), strokeWidth = 5.dp,
                        trackColor = MaterialTheme.colorScheme.primaryContainer)
                    Text(time, Modifier.padding(10.dp),
                        color = MaterialTheme.colorScheme.primary, maxLines = 1,
                        autoSize = TextAutoSize.StepBased(10.sp, 22.sp),
                        style = MaterialTheme.typography.titleLarge.copy(fontFeatureSettings = "tnum"),
                        fontWeight = FontWeight.SemiBold)
                }
            } else SettingIcon(R.drawable.ic_key, tone = ChirpTone.Blue)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(when {
                    seconds == 0L -> R.string.keys_waiting
                    fraction == null -> R.string.keys_schedule
                    else -> R.string.next_rotation
                }), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                val interval = (sample.interval / 1000).toInt()
                Detail(pluralStringResource(R.plurals.keys_interval, interval, interval))
            }
        }
    }
    KeyHistory(sample)
}

@Composable
private fun KeyReports(schedule: KeySchedule) {
    val sample = schedule.sample
    val progress = schedule.progress
    val stage = when (progress) {
        KeyProgress.Preparing -> if (sample.kind == RoundKind.add) R.string.keys_adding else R.string.keys_preparing
        KeyProgress.Ready -> R.string.keys_ready
        KeyProgress.Confirming -> R.string.keys_confirming
        KeyProgress.Waiting -> R.string.keys_confirmed
        null -> R.string.keys_updating
    }
    val tones = LocalChirpTones.current
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (progress == null) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp,
                trackColor = MaterialTheme.colorScheme.primaryContainer)
            Text(stringResource(stage), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
        }
        // A joining member also reports readiness. The current roster can be
        // smaller than the next key's target. Stale samples have no live counts.
        if (progress != null) {
            KeyReport(stringResource(R.string.keys_ready_reports), sample.ready, sample.count, tones.blue)
            KeyReport(stringResource(R.string.keys_accept_reports), sample.accepted, sample.count, tones.mint)
        }
    }
}

@Composable
private fun KeyReport(label: String, count: Int, total: Int, tone: ToneSwatch) {
    Column(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            Text(stringResource(R.string.keys_report_count, count, total),
                style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"), color = tone.ink)
        }
        val bar = Modifier.fillMaxWidth().height(5.dp).clearAndSetSemantics {}
        LinearProgressIndicator(progress = { count.toFloat() / total }, modifier = bar,
            color = tone.ink, trackColor = tone.container, gapSize = 0.dp, drawStopIndicator = {})
    }
}

@Composable
private fun KeyHistory(sample: Rotation) {
    val reason = stringResource(when (sample.reason) {
        "initial_connection" -> R.string.first_connection
        "members_changed" -> R.string.member_change
        "scheduled_rotation" -> R.string.scheduled_rotation
        "recovery" -> R.string.key_recovery
        else -> R.string.unknown
    })
    SettingsCard {
        if (sample.number > 1) {
            KeyEvent(R.drawable.ic_refresh, ChirpTone.Iris, stringResource(R.string.keys_last), sample.switched, reason)
            HorizontalDivider(Modifier.padding(vertical = 2.dp), thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
        }
        KeyEvent(R.drawable.ic_link, ChirpTone.Mint, stringResource(R.string.keys_joined), sample.established,
            reason.takeIf { sample.number == 1L })
    }
}

@Composable
private fun KeyEvent(icon: Int, tone: ChirpTone, title: String, epochMS: Long, reason: String?) {
    val locale = LocalConfiguration.current.locales[0]
    val time = remember(epochMS, locale) {
        DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.MEDIUM, locale).format(Date(epochMS))
    }
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        SettingIcon(icon, tone = tone)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall)
            Detail(time)
        }
        if (reason != null) StatusPill(reason, tone)
    }
}

@Composable
private fun KeyBanner(label: String, title: String, detail: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(22.dp)
    Surface(
        Modifier.fillMaxWidth().chirpShadow(shape),
        shape = shape,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = LocalChirpPalette.current.cardBorder,
    ) {
        Column {
            TideKeyBanner {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Glyph(R.drawable.ic_key, Modifier.size(16.dp))
                    Text(label, style = MaterialTheme.typography.labelLarge)
                }
                Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            }
            Column(Modifier.padding(horizontal = 20.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp), content = detail)
        }
    }
}
