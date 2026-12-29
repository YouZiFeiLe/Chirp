@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package cn.youzifeile.chirp.ui

import android.os.SystemClock
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.AdminAction
import cn.youzifeile.chirp.media.*

@Composable
internal fun MemberPanel(
    state: MainState, call: CallState, author: RoomAuthor, scope: MessageScope?, unpublished: Boolean,
    model: MainViewModel, rows: List<VerificationRow>, verify: (VerificationChoice) -> Unit, close: () -> Unit,
) {
    val s = state.signed ?: return
    val owner = if (scope == null) call.entryID else scope.recipients.singleOrNull { it.own }?.entry
    val live = call.admitted && call.currentRemote(owner, author) &&
        (scope == null || (scope.audience.sid == call.audience?.sid && scope.audience.session == call.audience.session))
    val row = rows.singleOrNull { it.author.sameDevice(author) }
    val mutual = live && author.identity == RoomIdentity.Verified && row?.status == PairStatus.Complete
    val hash = author.fingerprint?.takeIf { scope == null }
    // Keep a new invitation visible even for an already verified device. Only
    // a voluntary repeat belongs with the less frequent identity actions.
    val repeat = row?.takeIf {
        mutual && it.folded && hash != null && it.choice != null && state.comparison == null
    }
    val content: @Composable ColumnScope.() -> Unit = {
        if (scope != null) SectionHeading(stringResource(if (unpublished) R.string.not_shared else R.string.message_author))
        if (author.confirmed) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                RoomAvatar(state, author, if (scope == null) 60 else 48)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    author.Summary(mutual)
                    if (scope == null && author.own && author.entry == call.entryID) {
                        val status = if (!call.live) call.status() else
                            listOfNotNull(call.microphoneStatus(), call.roomOutput(model.calls.audio)).joinToString(" · ")
                        Detail(status)
                    }
                }
            }
        } else {
            val tone = LocalChirpTones.current.blue
            Surface(shape = MaterialTheme.shapes.large, color = tone.container) {
                Note(R.drawable.ic_clock, stringResource(R.string.identity_pending_note),
                    Modifier.fillMaxWidth().padding(16.dp), color = tone.ink)
            }
        }
        if (scope != null) {
            author.IdentityDisclosure()
            SettingsDisclosure(R.drawable.ic_group,
                stringResource(if (unpublished) R.string.planned_recipients else R.string.message_recipients,
                    scope.recipients.size), null, tone = ChirpTone.Blue) {
                if (!unpublished) Detail(stringResource(R.string.message_scope_help))
                RecipientDetails(scope.recipients)
            }
        }
        if (live) {
            val repeatInChat = scope != null && mutual && row.folded
            if (scope != null) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(Modifier.weight(1f)) { SectionHeading(stringResource(R.string.current_playback)) }
                    if (repeatInChat) VerificationAction(row, state, verify)
                }
            }
            if (row != null && repeat == null && !repeatInChat) {
                FlowRow(Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween, itemVerticalAlignment = Alignment.CenterVertically) {
                    when (row.action) {
                        CheckAction.Review -> Detail(stringResource(if (mutual) R.string.sas_repeat_request else R.string.sas_invite_received))
                        CheckAction.Resume -> Detail(stringResource(R.string.sas_in_progress))
                        else -> if (!mutual) row.status?.let { Detail(it.label()) }
                    }
                    VerificationAction(row, state, verify)
                }
            }
            if (call.held) {
                val tone = LocalChirpTones.current.amber
                Surface(shape = MaterialTheme.shapes.large, color = tone.container) {
                    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Glyph(R.drawable.ic_speaker_off, Modifier.size(18.dp), tint = tone.ink)
                            Text(stringResource(R.string.local_voice), Modifier.weight(1f),
                                style = MaterialTheme.typography.titleSmall, color = tone.ink)
                            Text(stringResource(R.string.held_call), style = MaterialTheme.typography.labelLarge, color = tone.ink)
                        }
                        Text(stringResource(if (call.resumingAudio) R.string.resume_in_progress_hint else R.string.member_resume_hint),
                            style = MaterialTheme.typography.bodyMedium, color = tone.ink)
                    }
                }
            }
            SettingsCard { MemberPlayback(call, author, model.calls) }
        }
        val showVoice = live && !call.held
        if (showVoice || hash != null) {
            val details = remember(author.entry) { BringIntoViewRequester() }
            val voiceOpen = rememberSaveable(author.entry) { mutableStateOf(false) }
            val identityOpen = rememberSaveable(author.entry) { mutableStateOf(false) }
            // Include breathing room in the scroll request. The preceding playback
            // controls should not be clipped between the sheet title and the expanded card.
            val inset = when {
                scope != null -> 0.dp
                identityOpen.value -> 12.dp
                showVoice && voiceOpen.value -> 24.dp
                else -> 0.dp
            }
            Column(Modifier.fillMaxWidth().bringIntoViewRequester(details).padding(bottom = inset)) {
                SettingsGroup {
                    if (showVoice) VoiceDetails(call, author, model.calls, details, voiceOpen)
                    if (hash != null) {
                        if (showVoice) SettingsDivider()
                        val prefix = if (repeat != null) R.string.verify_fingerprint_prefix else R.string.fingerprint_prefix
                        SettingsDisclosure(R.drawable.ic_fingerprint, stringResource(R.string.member_identity),
                            stringResource(prefix, hash.take(12)), tone = ChirpTone.Blue, expandedState = identityOpen,
                            onExpanded = { details.bringIntoView() }) {
                            if (repeat != null) VerificationAction(repeat, state, verify)
                            author.Identifiers()
                        }
                    }
                }
            }
        }
        val place = s.lobby.rooms.singleOrNull { it.id == call.room?.id }
        val person = place?.members?.singleOrNull { it.entry == author.entry && it.account == author.account }
        if (s.admin && live && scope == null && place != null && person != null) TextButton({
            model.prepareAdmin(AdminAction.Kick(place.id, author.entry, person))
            close()
        }, enabled = !state.blocking) {
            Text(stringResource(R.string.kick_member, author.title()), color = MaterialTheme.colorScheme.error)
        }
    }
    if (scope == null) RoomDetailSheet(stringResource(R.string.member_details), close,
        subject = if (author.confirmed) author.title() else null, body = content)
    else ReadOnlyDialog(stringResource(R.string.message_details), close, body = content)
}

@Composable
private fun VoiceDetails(
    call: CallState, author: RoomAuthor, controller: CallController, details: BringIntoViewRequester,
    expanded: MutableState<Boolean>,
) {
    val sample = call.reception?.takeIf { !call.held && (call.live || call.audioStartDelayed) &&
        it.fresh(SystemClock.elapsedRealtime()) }
    val tracks = sample?.tracks.orEmpty().filter { it.identity == author.entry }.sortedBy { it.trackID }
    val status = memberAudioStatus(sample != null && author.entry in sample.participants, tracks)
    val verified = tracks.count { !it.muted && it.lastDecryptionMS != null && !it.decryptionFailed }
    var hadSample by remember(author.entry) { mutableStateOf(false) }
    if (sample != null) SideEffect { hadSample = true }
    val voiceState = when {
        sample == null && hadSample -> stringResource(R.string.connection_sample_expired)
        sample == null -> stringResource(R.string.no_sample)
        status == MemberAudioStatus.Waiting && verified > 0 -> stringResource(R.string.partial_reception, verified, tracks.size)
        else -> status.label()
    }
    val retry: (@Composable () -> Unit)? = if (author.entry in call.delayedAudio) {
        {
            ChirpSoftButton({ controller.retryReception(call.entryID, listOf(author)) },
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp)) {
                Text(stringResource(R.string.retry_voice))
            }
        }
    } else null
    if (tracks.isEmpty()) {
        Row(Modifier.fillMaxWidth().padding(end = if (retry != null) 12.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                SettingRow(R.drawable.ic_waveform, stringResource(R.string.local_voice), voiceState, tone = ChirpTone.Neutral)
            }
            retry?.invoke()
        }
    } else {
        val tone = when (status) {
            MemberAudioStatus.Verified -> ChirpTone.Mint
            MemberAudioStatus.Muted -> ChirpTone.Neutral
            MemberAudioStatus.NetworkLost, MemberAudioStatus.DecryptionFailed, MemberAudioStatus.SubscriptionFailed -> ChirpTone.Rose
            MemberAudioStatus.Waiting -> ChirpTone.Blue
            else -> ChirpTone.Amber
        }
        SettingsDisclosure(R.drawable.ic_waveform, stringResource(R.string.call_diagnostics), voiceState, tone = tone,
            onExpanded = { details.bringIntoView() }, action = retry, expandedState = expanded) {
            tracks.forEachIndexed { index, track ->
                TrackDetails(track, if (tracks.size > 1) index + 1 else null)
            }
        }
    }
}

@Composable
internal fun MemberPlayback(call: CallState, author: RoomAuthor, controller: CallController) {
    val level = call.volumes[author.entry] ?: 1f
    val locale = LocalConfiguration.current.locales[0]
    val percent = remember(locale) { java.text.NumberFormat.getPercentInstance(locale) }.format(level)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(stringResource(R.string.listen_volume), Modifier.weight(1f).semantics { heading() },
            style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        if (level == 0f) {
            StatusPill(stringResource(R.string.member_muted), ChirpTone.Neutral, icon = R.drawable.ic_speaker_off)
        } else {
            Text(percent, style = MaterialTheme.typography.titleLarge.copy(fontFeatureSettings = "tnum"),
                fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
        }
    }
    val slider = rememberSliderState(value = level, steps = 39, trackRange = 0f..2f)
    slider.value = level
    Column(Modifier.fillMaxWidth()) {
        ChirpSlider(
            state = slider,
            onValueChange = { controller.setVolume(call.entryID, author, it) },
            modifier = Modifier.semantics {
                contentDescription = author.deviceName()
                // The midpoint of a 0–200% gain control is normal playback.
                stateDescription = percent
            },
        )
        Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, horizontalArrangement = Arrangement.SpaceBetween) {
            val formatter = remember(locale) { java.text.NumberFormat.getPercentInstance(locale) }
            listOf(0, 1, 2).forEach { point ->
                Text(if (point == 1) stringResource(R.string.volume_normal, formatter.format(point)) else formatter.format(point),
                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
        itemVerticalAlignment = Alignment.CenterVertically) {
        val toggled = call.toggledVolume(author.entry)
        if (level == 1f || toggled == 1f) Text(stringResource(R.string.volume_local_only),
            Modifier.weight(1f).padding(end = 8.dp),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (level != 1f && toggled != 1f) {
            TextButton({ controller.setVolume(call.entryID, author, 1f) }) {
                Text(stringResource(if (level == 0f) R.string.unmute_default else R.string.reset_volume))
            }
        }
        ChirpSoftButton({ controller.setVolume(call.entryID, author, toggled) },
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
            Glyph(if (level == 0f) R.drawable.ic_speaker else R.drawable.ic_speaker_off, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(if (level == 0f) stringResource(R.string.unmute_member, (toggled * 100f + .5f).toInt())
                else stringResource(R.string.mute_member))
        }
    }
}

@Composable
private fun MemberAudioStatus.label() = stringResource(when (this) {
    MemberAudioStatus.NoTransport -> R.string.track_no_transport
    MemberAudioStatus.NoTrack -> R.string.track_not_published
    MemberAudioStatus.Muted -> R.string.their_mic_off
    MemberAudioStatus.NetworkLost -> R.string.track_network_lost
    MemberAudioStatus.SubscriptionFailed -> R.string.track_subscription_failed
    MemberAudioStatus.Unsubscribed -> R.string.track_unsubscribed
    MemberAudioStatus.NotPlayable -> R.string.track_not_playable
    MemberAudioStatus.DecryptionFailed -> R.string.track_decrypt_failed
    MemberAudioStatus.Verified -> R.string.track_verified
    MemberAudioStatus.Waiting -> R.string.track_waiting
})

@Composable
private fun TrackDetails(value: TrackDiagnostic, index: Int?) {
    val unknown = stringResource(R.string.unknown)
    val quality = stringResource(when (value.quality) {
        "EXCELLENT" -> R.string.quality_excellent
        "GOOD" -> R.string.quality_good
        "POOR" -> R.string.quality_poor
        "LOST" -> R.string.quality_lost
        else -> R.string.unknown
    })
    val locale = LocalConfiguration.current.locales[0]
    val formatter = remember(locale) { java.text.NumberFormat.getNumberInstance(locale).apply { maximumFractionDigits = 1 } }
    fun ms(value: Double?) = value?.takeIf { it.isFinite() && it >= 0 }?.let { "${formatter.format(it)}\u00a0ms" } ?: unknown
    val ago = value.authenticatedAgeMS(SystemClock.elapsedRealtime())
    val subscription = stringResource(when {
        // The member summary already identifies a single failed subscription.
        value.subscriptionFailed && index != null -> R.string.track_subscription_failed
        value.subscribed -> R.string.subscribed
        else -> R.string.track_unsubscribed
    })
    val playback = when {
        value.muted -> if (index == null) stringResource(R.string.their_mic_off) else null
        !value.subscribed || value.subscriptionFailed -> null
        value.decryptionFailed -> stringResource(R.string.track_decrypt_failed)
        value.playable && ago == null -> null
        value.playable -> stringResource(R.string.track_playable)
        else -> stringResource(R.string.track_not_playable)
    }
    Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            if (index != null) {
                val state = memberAudioStatus(true, listOf(value))
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(stringResource(R.string.track_index, index), Modifier.weight(1f),
                        style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    when (state) {
                        MemberAudioStatus.Verified -> StatusPill(stringResource(R.string.track_ok_short), ChirpTone.Mint)
                        MemberAudioStatus.Waiting -> StatusPill(stringResource(R.string.track_wait_short), ChirpTone.Blue)
                        MemberAudioStatus.Muted -> StatusPill(stringResource(R.string.their_mic_off), ChirpTone.Neutral)
                        else -> Unit
                    }
                }
            }
            Text(stringResource(R.string.quality_now, quality), style = MaterialTheme.typography.titleSmall)
            if (!value.subscriptionFailed || index != null) Detail(listOfNotNull(subscription, playback).joinToString(" · "))
            if (ago != null) Detail(stringResource(R.string.last_verified, ago / 1_000))
            else if (!value.subscriptionFailed) Detail(stringResource(R.string.no_verified_frame))
            HorizontalDivider(Modifier.padding(vertical = 2.dp), thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
            if (value.received == null && value.lost == null && value.roundTripMS == null && value.jitterMS == null &&
                value.averageJitterBufferMS == null) {
                Detail(stringResource(R.string.no_track_stats))
            } else {
                value.received?.let { Metric(R.string.track_received, formatter.format(it)) }
                value.lost?.let { Metric(R.string.track_lost, formatter.format(it)) }
                value.roundTripMS?.let { Metric(R.string.track_rtt, ms(it)) }
                value.jitterMS?.let { Metric(R.string.track_jitter, ms(it)) }
                value.averageJitterBufferMS?.let { Metric(R.string.track_buffer, ms(it)) }
            }
        }
    }
}

@Composable
private fun Metric(label: Int, value: String) {
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(stringResource(label), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, Modifier.weight(1f), textAlign = TextAlign.End, fontWeight = FontWeight.Medium,
            style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"))
    }
}
