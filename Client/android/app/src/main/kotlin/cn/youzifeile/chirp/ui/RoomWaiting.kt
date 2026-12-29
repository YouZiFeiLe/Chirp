@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*

@Composable
internal fun WaitingSummary(count: Int, manage: (() -> Unit)?) {
    val label = stringResource(R.string.someone_joining, count)
    val tone = LocalChirpTones.current.blue
    Surface(
        Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = tone.container,
        contentColor = tone.ink,
        border = if (LocalChirpPalette.current.highContrast) BorderStroke(1.dp, tone.border) else null,
    ) {
        Column(
            Modifier.fillMaxWidth().then(if (manage != null) Modifier.clickable(role = Role.Button, onClick = manage) else Modifier)
                .padding(horizontal = 14.dp, vertical = 10.dp).heightIn(min = 42.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Glyph(R.drawable.ic_clock, Modifier.size(20.dp), tint = tone.ink)
                Text(label, Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.titleSmall)
                if (manage != null) {
                    Text(stringResource(R.string.manage_waiting), style = MaterialTheme.typography.labelLarge)
                    Glyph(R.drawable.ic_chevron, Modifier.size(16.dp))
                }
            }
            Text(stringResource(R.string.waiting_private), Modifier.padding(start = 28.dp), style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
internal fun WaitingSheet(state: MainState, call: CallState, model: MainViewModel, close: () -> Unit) {
    val account = state.signed?.takeIf { it.admin } ?: return
    val room = call.room ?: return
    val entry = call.entryID ?: return
    if (!call.admitted || call.phase == CallPhase.Leaving) return
    val sheet = rememberBottomSheetState(initialValue = SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded))
    ModalBottomSheet(
        onDismissRequest = close,
        sheetState = sheet,
        sheetMaxWidth = 560.dp,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.manage_waiting), Modifier.weight(1f).semantics { heading() },
                style = MaterialTheme.typography.titleLarge)
            IconButton(close) { Glyph(R.drawable.ic_close, label = stringResource(R.string.close)) }
        }
        LazyColumn(contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(call.waiting, key = { it.id }) { request ->
                val peer = request.applicant
                val target = AdminAction.Kick(room.id, peer.entry, RoomPerson(peer.entry, peer.account, account.name(peer.account)),
                    AdminAction.Kick.WaitingTarget(entry, peer.device))
                val remaining = secondsUntil(request.expires)
                SettingsCard {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        UserAvatar(state, peer.account, size = 42)
                        Column(Modifier.weight(1f)) {
                            Text(account.name(peer.account), style = MaterialTheme.typography.titleMedium)
                            Detail(if (remaining > 0L) stringResource(R.string.waiting_time, clockDuration(remaining))
                                else stringResource(R.string.waiting_elapsed))
                        }
                    }
                    CopyValue(stringResource(R.string.device_id), peer.device)
                    TextButton({
                        close()
                        model.prepareAdmin(target)
                    }, enabled = remaining > 0 && !state.blocking && state.currentTarget(target, call, android.os.SystemClock.elapsedRealtime())) {
                        Text(stringResource(R.string.remove_waiting), color = MaterialTheme.colorScheme.error)
                    }
                }
            }
        }
    }
}

@Composable
internal fun WaitingCard(request: WaitingRequest, call: CallState) {
    if (call.entryID != request.id || call.admitted) return
    val remaining = secondsUntil(request.expires)
    SettingsCard(containerColor = MaterialTheme.colorScheme.surfaceContainerLow) {
        val status = when (request.status) {
            WaitingStatus.checking -> when {
                request.pairs.isEmpty() -> R.string.waiting_first_member
                request.pairs.any { it.memberResult == TrustResult.unavailable || it.waitingResult == TrustResult.unavailable } ->
                    R.string.waiting_for_authorization
                request.pairs.all { it.waitingResult == TrustResult.eligible } &&
                    request.pairs.any { it.memberResult == null } -> R.string.waiting_for_room
                else -> R.string.checking_eligibility
            }
            WaitingStatus.queued -> R.string.waiting_queued
            WaitingStatus.preparing -> R.string.waiting_preparing
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (remaining > 0L) CircularProgressIndicator(Modifier.size(21.dp), strokeWidth = 2.5.dp,
                trackColor = MaterialTheme.colorScheme.primary.copy(alpha = .2f))
            Text(stringResource(if (remaining > 0L) status else R.string.your_request),
                Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleLarge,
                fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold)
            GullIllustration(GullPose.Mail, size = 72.dp)
        }
        if (remaining > 0L) {
            if (call.retrying == request.id) Detail(stringResource(R.string.reports_retry))
            else if (status == R.string.waiting_for_authorization) Detail(stringResource(R.string.waiting_authorization_help))
        }
        if (remaining > 0L) Note(R.drawable.ic_lock, stringResource(R.string.waiting_isolation))
        if (request.expiring || remaining == 0L) {
            // Announce the boundary once. Keep the ticking clock readable on demand.
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val warning = if (remaining == 0L) R.string.place_elapsed else R.string.place_expiry
                val ink = if (remaining <= 30L) MaterialTheme.colorScheme.error else LocalChirpTones.current.amber.ink
                Text(stringResource(warning), Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                    color = ink, style = MaterialTheme.typography.bodyMedium)
                if (remaining > 0L) Text(stringResource(R.string.request_time_left, clockDuration(remaining)),
                    color = ink,
                    style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"))
            }
        } else {
            Note(R.drawable.ic_clock, stringResource(R.string.waiting_time, clockDuration(remaining)))
        }
    }
}
