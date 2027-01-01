@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.icu.text.ListFormatter
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.material3.adaptive.HingeInfo
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*

internal val ExitStatus.label: Int get() = when (this) {
    ExitStatus.Confirming -> R.string.confirming_exit
    ExitStatus.Confirmed -> R.string.exit_confirmed
    ExitStatus.Unknown -> R.string.exit_unconfirmed
}

@Composable
internal fun CallState.status(): String {
    val label = departure?.status?.label ?: phaseLabel
    if (label == R.string.waiting_place) {
        val request = waiting.singleOrNull { it.id == entryID }
        if (request != null && secondsUntil(request.expires) == 0L) return stringResource(R.string.waiting_elapsed)
    }
    return stringResource(label)
}

/** Use the actual state, even when there is no microphone button (chat and the return strip). */
@Composable
internal fun CallState.microphoneStatus() = stringResource(when {
    systemMuted -> R.string.mic_muted_system
    micOn -> R.string.microphone_on
    micRequested -> R.string.mic_starting
    else -> R.string.microphone_off
})

@Composable
internal fun RoomScreen(
    activity: ComponentActivity, state: MainState, call: CallState, model: MainViewModel, chat: Boolean,
    navigate: (Page) -> Unit, back: () -> Unit, comparing: Boolean = false,
    snackbars: SnackbarHostState? = null,
    editComparison: (Comparison, String, Boolean) -> Unit = model::editComparison,
    reviewVerification: (VerificationChoice?) -> Unit = model::reviewVerification,
    hinges: List<HingeInfo> = displayHinges(),
) {
    val activeRoom = call.room ?: return
    val room = state.signed?.lobby?.rooms?.firstOrNull { it.id == activeRoom.id } ?: activeRoom
    LogScreen(LogEvent.room)
    if (call.phase == CallPhase.Leaving) {
        LeavingRoom(room, call, back)
        return
    }
    val entry = call.entryID ?: return
    var member by remember(entry) { mutableStateOf<RoomAuthor?>(null) }
    var history by remember(entry) { mutableStateOf<Pair<MessageScope, Boolean>?>(null) }
    var detail by remember(entry) { mutableStateOf(false) }
    var leave by remember(entry) { mutableStateOf(false) }
    val onClose = {
        if (call.admitted || call.chatVisible) leave = true
        else model.leave(entry, confirmed = false)
    }
    var showWaiting by remember(entry) { mutableStateOf(false) }
    var showSecurity by remember(entry) { mutableStateOf(false) }
    val ownRequest = call.waiting.singleOrNull { it.id == entry }
    val choices = state.roomChoices(call).takeUnless { call.security.level == SecurityLevel.Unsafe }.orEmpty()
    val review = state.roomReview?.takeIf { it in choices }
    val verification = state.comparison?.takeIf {
        val binding = it.room?.target
        call.admitted && binding != null && binding.login === state.signed?.verificationLogin && binding.site == state.site &&
            binding.room == room.id && binding.localEntry == entry &&
            (call.audience == null || binding.session == call.audience.session)
    }
    // Prefer unseen invitations, but keep postponed ones reachable while they are still pending.
    val incoming = choices.firstOrNull { it.invitation != null && it.invitation.id !in state.reviewedInvitations }
        ?: choices.firstOrNull { it.invitation != null }
    val rows = call.security.verificationRows(call.members.map { it.author }, choices, verification?.room)
    val focus = LocalFocusManager.current
    val verify: (VerificationChoice) -> Unit = { choice ->
        focus.clearFocus()
        member = null
        history = null
        showSecurity = false
        if (verification?.room?.target == choice.target) {
            // When a details sheet covers a check which is already open, just close the sheet.
            if (verification.minimized) editComparison(verification, verification.note, false)
        } else reviewVerification(choice)
    }
    val checking = verification?.minimized == false || review != null
    fun hideCheck() {
        focus.clearFocus()
        if (review != null) reviewVerification(null)
        if (verification != null && !verification.minimized) editComparison(verification, verification.note, true)
    }
    BackHandler(checking, ::hideCheck)
    val memberWaiting = call.admitted && call.waiting.isNotEmpty() && ownRequest == null
    val manageWaiting = memberWaiting && state.signed?.admin == true
    LaunchedEffect(manageWaiting) { if (!manageWaiting) showWaiting = false }
    var collapsed by rememberSaveable(entry) { mutableStateOf(false) }
    val selected = member
    val target = call.members.singleOrNull {
        selected != null && it.person.entry == selected.entry && it.person.account == selected.account &&
            it.person.device == selected.device && (!it.author.confirmed || it.author.sameDevice(selected))
    }
    LaunchedEffect(target == null) { if (target == null) member = null }
    val documents = rememberRoomDocuments(model, call)
    val mic = {
        if (call.wantsMic) model.calls.mute(entry)
        else model.calls.openMicrophone(entry, call.microphoneRevision)
    }
    val obscured = comparing || detail || target != null || history != null || leave || showWaiting || showSecurity || checking
    val inChat = chat && call.chatVisible
    Box(Modifier.fillMaxSize().safeDrawingPadding()) {
        AdaptivePair(showDetail = inChat, fraction = .48f, minSplitHeight = 0.dp, hinges = hinges,
            allowSplit = call.chatVisible && (!collapsed || chat),
            frame = { split, foldWidth, panes ->
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val compact = maxHeight < 450.dp || WindowInsets.isImeVisible
                    val chatOnly = inChat && !split
                    val bar = if (foldWidth == null) Modifier.fillMaxWidth() else Modifier.width(foldWidth)
                    Column(Modifier.fillMaxSize()) {
                        Column(bar) {
                            RoomHeader(room, call, model.calls.audio, compact, chatOnly, back = {
                                when {
                                    checking -> hideCheck()
                                    split -> navigate(Page.Home)
                                    else -> back()
                                }
                            }, details = { detail = true }) {
                                if (verification != null && !verification.minimized && WindowInsets.isImeVisible) {
                                    TextButton(::hideCheck) {
                                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                            Text(stringResource(R.string.minimize_verification))
                                            ComparisonClock(verification)
                                        }
                                    }
                                } else if (verification?.minimized == true) {
                                    val choice = checkNotNull(verification.room)
                                    FilledTonalButton(
                                        { verify(choice) },
                                        Modifier.semantics { stateDescription = choice.author.deviceName() },
                                        shape = MaterialTheme.shapes.medium,
                                        contentPadding = PaddingValues(start = 8.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
                                        colors = ButtonDefaults.filledTonalButtonColors(
                                            containerColor = LocalChirpTones.current.blue.container,
                                            contentColor = LocalChirpTones.current.blue.ink,
                                        ),
                                    ) {
                                        RoomAvatar(state, choice.author, 24, padded = false)
                                        Spacer(Modifier.width(6.dp))
                                        Text(stringResource(R.string.sas_resume), style = MaterialTheme.typography.labelLarge)
                                    }
                                } else if (incoming != null && state.comparison == null && review == null) {
                                    InvitationNotice(incoming, !state.blocking,
                                        Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                                        showSender = true,
                                        postponed = incoming.invitation?.id?.let { it in state.reviewedInvitations } == true) { verify(incoming) }
                                }
                            }
                            if (call.admitted) SecurityBar(call.security) { showSecurity = true }
                            if (chatOnly && memberWaiting && !compact) Note(R.drawable.ic_clock,
                                stringResource(R.string.waiting_private_chat, call.waiting.size), Modifier.padding(horizontal = 18.dp, vertical = 4.dp))
                            if (chatOnly) MicrophoneNotice(call, Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
                        }
                        // Keep the transcript, draft and split panes mounted behind the check.
                        // Only the middle of the room is covered. The safety bar stays live.
                        Box(Modifier.weight(1f).fillMaxWidth()) {
                            val covered = if (checking) Modifier.blur(12.dp).focusProperties { canFocus = false }
                                .clearAndSetSemantics { hideFromAccessibility() } else Modifier
                            Box(Modifier.fillMaxSize().then(covered)) { panes() }
                            if (checking) VerificationOverlay(hinges, ::hideCheck) {
                                if (verification != null && !verification.minimized) key(verification.id) {
                                    RoomComparison(verification, choices.any { it.target == verification.room?.target },
                                        state, model, call.micOn && !call.systemMuted, editComparison)
                                } else if (review != null) key(review.target, review.invitation?.id) {
                                    ReviewVerification(review, state, model, ::hideCheck)
                                }
                            }
                        }
                        if (snackbars != null && (!call.chatVisible || !split && !inChat || checking)) {
                            SnackbarHost(snackbars) { data -> Snackbar(data, shape = RoundedCornerShape(16.dp)) }
                        }
                        if (!chatOnly) Box(bar) {
                            CallDeck(call, model.calls, mic, compact, split, onClose) {
                                hideCheck()
                                collapsed = split
                                navigate(if (split) Page.Call else Page.Chat)
                            }
                        }
                    }
                }
            }, leading = {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val inset = 16.dp
                    val gap = 10.dp
                    val available = maxWidth - inset * 2
                    val largeText = LocalDensity.current.fontScale > 1.35f
                    val minSeat = if (largeText) 184.dp else 138.dp
                    val columns = ((available + gap) / (minSeat + gap)).toInt().coerceIn(1, 3)
                    // A solo member and the last row keep the same slots as a full grid.
                    val seatWidth = ((available - gap * (columns - 1)) / columns)
                        .coerceIn(0.dp, if (largeText) 248.dp else 208.dp)
                    val seatRows = remember(call.members, columns) { call.members.chunked(columns) }
                    LazyColumn(Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(inset, 8.dp, inset, 18.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (memberWaiting) item("waiting") {
                            WaitingSummary(call.waiting.size, if (manageWaiting) ({ showWaiting = true }) else null)
                        }
                        if (!call.held && call.showWarning && ownRequest == null) item("status") {
                            if (!call.admitted && !call.chatVisible && call.members.isEmpty() && !call.recoveringVoice) {
                                Box(Modifier.fillParentMaxHeight(.78f), contentAlignment = Alignment.Center) {
                                    SettingsCard {
                                        ItemHeading(stringResource(R.string.joining_short), null, GullPose.Mail)
                                        ActivityTrack()
                                        Note(R.drawable.ic_lock, stringResource(R.string.securing_help))
                                    }
                                }
                            } else CallHelp(call)
                        }
                        if (call.switchingKeys && !call.wantsMic && ownRequest == null) item("updating") {
                            Note(R.drawable.ic_lock, stringResource(R.string.room_update_help),
                                Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
                        }
                        if (state.maintenance.active) item("maintenance") { MaintenanceNotice(state.maintenance) }
                        if (call.systemMuted) item("systemMuted") { Notice(stringResource(R.string.system_muted), icon = R.drawable.ic_mic_off) }
                        if (call.audioStartDelayed && !call.held) item("audioStart") {
                            val delayed = call.delayedAudio
                            val affected = call.members.filter { it.person.entry in delayed }.map { it.author }
                            val names = affected.map { it.deviceName() }
                            val locale = LocalConfiguration.current.locales[0]
                            val note = if (names.isEmpty()) stringResource(R.string.voice_start_help)
                            else stringResource(R.string.voice_start_members, ListFormatter.getInstance(locale).format(names))
                            Banner(stringResource(R.string.voice_start_delayed), note, R.drawable.ic_headphones) {
                                if (names.isNotEmpty()) Button({ model.calls.retryReception(entry, affected) }) { Text(stringResource(R.string.retry_voice)) }
                            }
                        }
                        if (ownRequest != null) item("own-request") {
                            Box(Modifier.fillParentMaxHeight(.78f), contentAlignment = Alignment.Center) {
                                WaitingCard(ownRequest, call)
                            }
                        }
                        if (ownRequest == null && call.members.isNotEmpty()) item("members") {
                            SectionHeading(stringResource(R.string.room_members), trailing = call.members.size.toString())
                        }
                        if (ownRequest == null) {
                            items(seatRows, key = { row -> "row-${row.joinToString("-") { it.person.entry }}" }) { row ->
                                Row(
                                    Modifier.fillMaxWidth().height(IntrinsicSize.Max),
                                    horizontalArrangement = Arrangement.spacedBy(gap),
                                ) {
                                    for (person in row) {
                                        VoiceSeatCard(person, call, state,
                                            Modifier.width(seatWidth).heightIn(min = seatWidth).fillMaxHeight()) {
                                            member = person.author
                                        }
                                    }
                                }
                            }
                            if (call.live && call.members.singleOrNull()?.author?.own == true && !memberWaiting) {
                                item("solo") {
                                    Column(Modifier.fillMaxWidth().padding(top = 24.dp, start = 28.dp, end = 28.dp),
                                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                        GullIllustration(GullPose.Music, size = 100.dp)
                                        Text(stringResource(R.string.solo_room_hint), style = MaterialTheme.typography.bodyMedium,
                                            textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                }
                            }
                        }
                    }
                }
            }, detail = {
                ChatPanel(state, call, model, documents, obscured, snackbars.takeUnless { checking }) { scope, unpublished ->
                    history = scope to unpublished
                }
            })
    }
    if (manageWaiting && showWaiting) WaitingSheet(state, call, model) { showWaiting = false }
    if (showSecurity && call.admitted) SecuritySheet(call, state, rows, verify, onClose) { showSecurity = false }
    if (detail) CallInformation(call) { detail = false }
    val snapshot = history
    val author = snapshot?.first?.author ?: target?.author
    if (author != null) MemberPanel(state, call, author, snapshot?.first, snapshot?.second == true, model, rows, verify) {
        member = null
        history = null
    }
    SendPickedFiles(activity.contentResolver, call, state.canUseChat(call, obscured),
        model.calls::discardSelection, model.calls::sendFiles)
    if (leave) Decision(stringResource(R.string.leave_room), stringResource(R.string.leave_now), { leave = false }, {
        leave = false
        model.leave(entry, confirmed = true)
    }, danger = true, icon = R.drawable.ic_call_end) { Text(stringResource(R.string.leave_effect)) }
}

/** No member, chat or audio actions survive withdrawal. Back never interrupts the receipt. */
@Composable
private fun LeavingRoom(room: LobbyRoom, call: CallState, back: () -> Unit) {
    val palette = LocalChirpPalette.current
    val shape = RoundedCornerShape(24.dp)
    val exit = call.departure
    var slow by remember(call.entryID) { mutableStateOf(false) }
    LaunchedEffect(call.entryID) {
        kotlinx.coroutines.delay(1_000)
        slow = true
    }
    Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Surface(
            modifier = Modifier.chirpShadow(shape, elevation = 4.dp),
            shape = shape,
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            border = palette.cardBorder,
        ) {
            Column {
                CoastalRoomBanner(coastSceneFor(room.id), minHeight = 136.dp) {
                    Glyph(R.drawable.ic_waveform)
                    Text(room.title(), style = MaterialTheme.typography.headlineSmall, maxLines = 2,
                        overflow = TextOverflow.Ellipsis)
                }
                Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    when (exit?.status) {
                        ExitStatus.Unknown -> Glyph(R.drawable.ic_notice, Modifier.size(24.dp), tint = LocalChirpTones.current.amber.ink)
                        ExitStatus.Confirmed -> Glyph(R.drawable.ic_check, Modifier.size(24.dp), tint = LocalChirpTones.current.mint.ink)
                        else -> CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 3.dp,
                            trackColor = MaterialTheme.colorScheme.surfaceContainerHighest)
                    }
                    Column(Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(exit?.reason?.let { errorMessage(it) } ?: call.status(),
                            style = MaterialTheme.typography.titleMedium)
                        if (exit?.reason != null) Detail(call.status())
                        if (exit == null || exit.status == ExitStatus.Confirming)
                            Detail(stringResource(R.string.leave_in_background))
                    }
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        TextButton(back) {
            Text(stringResource(R.string.return_to_directory),
                fontWeight = if (slow && exit != null) FontWeight.Bold else null)
        }
    }
}

@Composable
internal fun CallState.roomOutput(audio: AudioControl): String? {
    if (!live || routeChanging) return null
    // A new meter reading shouldn't recompose the header and profile.
    val reading = audio.state.collectAsStateWithLifecycle()
    val observed by remember(reading) { derivedStateOf { reading.value.actualOutput } }
    val current = reportedEndpoint(observed)
    return when {
        current?.type == androidx.core.telecom.CallEndpointCompat.TYPE_SPEAKER ||
            current == null && observed?.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER ->
            stringResource(R.string.on_loudspeaker)
        else -> outputName(observed)
    }
}

@Composable
private fun RoomHeader(
    room: LobbyRoom, call: CallState, audio: AudioControl, compact: Boolean, chatOnly: Boolean, back: () -> Unit, details: () -> Unit,
    notice: @Composable () -> Unit,
) {
    val focus = LocalFocusManager.current
    val tones = LocalChirpTones.current
    val output = call.roomOutput(audio)
    val dotColor = when {
        call.held && call.resumingAudio -> tones.blue.ink
        call.held -> tones.amber.ink
        call.audioStartDelayed -> MaterialTheme.colorScheme.primary
        call.live -> tones.mint.ink
        else -> MaterialTheme.colorScheme.primary
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = if (compact) 0.dp else 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        IconButton(back) { Glyph(R.drawable.ic_back, label = stringResource(R.string.back)) }
        if (!compact && !WindowInsets.isImeVisible) {
            RoomThumbnail(coastSceneFor(room.id), size = 38.dp)
            Spacer(Modifier.width(10.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(room.title(), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (chatOnly && call.held) {
                    Glyph(R.drawable.ic_speaker_off, Modifier.size(16.dp), tint = dotColor)
                } else if (chatOnly && call.live) {
                    val enabled = call.micOn && !call.systemMuted
                    val starting = call.micRequested && !call.micOn && !call.systemMuted
                    Glyph(when {
                        enabled -> R.drawable.ic_mic
                        starting -> R.drawable.ic_clock
                        else -> R.drawable.ic_mic_off
                    },
                        Modifier.size(16.dp), label = if (enabled) stringResource(R.string.microphone_on) else null,
                        tint = when {
                            enabled -> tones.mint.ink
                            starting -> tones.blue.ink
                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                        })
                } else {
                    Box(Modifier.size(7.dp).clip(CircleShape).background(dotColor))
                }
                BoxWithConstraints {
                    val status = when {
                        call.held && call.resumingAudio -> stringResource(R.string.resuming_audio)
                        chatOnly && call.held -> stringResource(R.string.chat_listening_paused)
                        !call.live -> call.status()
                        call.audioStartDelayed -> stringResource(R.string.waiting_voice_short) + " · " + call.microphoneStatus()
                        !chatOnly && call.keys?.sample?.candidate != null ->
                            stringResource(R.string.encryption_updating) + " · " + call.microphoneStatus()
                        !chatOnly && output != null && maxWidth > 168.dp -> call.microphoneStatus() + " · " + output
                        maxWidth > 168.dp -> call.status() + " · " + call.microphoneStatus()
                        call.systemMuted || call.micRequested && !call.micOn -> call.microphoneStatus()
                        else -> stringResource(R.string.short_call_live) + " · " +
                            stringResource(if (call.micOn) R.string.short_mic_on else R.string.short_mic_off)
                    }
                    Text(status, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        style = MaterialTheme.typography.labelMedium,
                        color = when {
                            call.held && call.resumingAudio -> tones.blue.ink
                            call.held -> tones.amber.ink
                            chatOnly && call.live && call.micOn && !call.systemMuted -> tones.mint.ink
                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                        },
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        Box(Modifier.widthIn(max = 132.dp)) { notice() }
        // The password IME may still be animating out when the waiting view arrives.
        if (call.chatVisible && WindowInsets.isImeVisible) IconButton({ focus.clearFocus() }) {
            Glyph(R.drawable.ic_keyboard_down, label = stringResource(R.string.hide_keyboard))
        } else {
            IconButton(details) {
                Box(Modifier.size(36.dp).background(tones.blue.container, CircleShape), contentAlignment = Alignment.Center) {
                    RotationRing(call)
                    Glyph(R.drawable.ic_key, Modifier.size(22.dp), tint = tones.blue.ink, label = stringResource(R.string.key_details))
                }
            }
        }
    }
}

@Composable
private fun CallHelp(call: CallState) {
    if (call.recoveringVoice) {
        Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium)
            .background(LocalChirpTones.current.blue.container).padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val ink = LocalChirpTones.current.blue.ink
            CircularProgressIndicator(Modifier.size(18.dp), color = ink, strokeWidth = 2.dp,
                trackColor = ink.copy(alpha = .22f))
            Text(stringResource(R.string.reconnecting_voice_help), style = MaterialTheme.typography.bodyMedium, color = ink)
        }
        return
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        ActivityTrack()
        Detail(stringResource(when {
            call.chatVisible -> R.string.paused_for_keys
            call.connectingMedia -> R.string.voice_connecting_hint
            else -> R.string.securing_help
        }))
    }
}

@Composable
private fun MicrophoneNotice(call: CallState, modifier: Modifier) {
    val risk = call.microphoneNotice ?: if (call.micRetry && !call.wantsMic && call.canToggleMic)
        R.string.mic_retry else return
    Text(stringResource(risk), modifier.semantics { liveRegion = LiveRegionMode.Polite },
        style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.error)
}

@Composable
private fun CallDeck(
    call: CallState, control: CallController, mic: () -> Unit, compact: Boolean, split: Boolean,
    leave: () -> Unit, toggleChat: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val dockShape = RoundedCornerShape(28.dp)
    Box(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = if (compact) 4.dp else 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            modifier = Modifier
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .chirpShadow(dockShape, elevation = 8.dp),
            color = palette.dockFill,
            shape = dockShape,
            border = palette.dockBorder,
        ) {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = if (compact) 5.dp else 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (!call.chatVisible && (!call.admitted || !call.wantsMic && !call.held)) {
                    val expired = !call.admitted && call.waiting.singleOrNull { it.id == call.entryID }
                        ?.let { secondsUntil(it.expires) == 0L } == true
                    Button(
                        leave,
                        Modifier.fillMaxWidth().heightIn(min = 50.dp),
                        shape = RoundedCornerShape(20.dp),
                        colors = if (expired) ButtonDefaults.buttonColors() else ButtonDefaults.buttonColors(
                            containerColor = palette.softDangerFill,
                            contentColor = palette.softDangerInk,
                        ),
                    ) {
                        Glyph(when {
                            expired -> R.drawable.ic_back
                            call.admitted -> R.drawable.ic_call_end
                            else -> R.drawable.ic_close
                        })
                        Spacer(Modifier.width(10.dp))
                        Text(stringResource(when {
                            expired -> R.string.back_to_room_preview
                            call.admitted -> R.string.leave_action
                            else -> R.string.cancel_request
                        }))
                    }
                    return@Column
                }
                val wanted = call.wantsMic
                val pending = wanted && !call.micOn
                val audio by control.audio.state.collectAsStateWithLifecycle()
                MicrophoneNotice(call, Modifier.padding(start = 8.dp, end = 8.dp, top = 2.dp, bottom = 4.dp))
                if (call.held) {
                    val resume = stringResource(R.string.resume_audio)
                    Row(Modifier.fillMaxWidth().padding(start = 8.dp, end = 4.dp, bottom = 8.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(stringResource(if (call.resumingAudio) R.string.resume_in_progress_hint else R.string.resume_explain), Modifier.weight(1f),
                            style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
                        Button({
                            if (control.admission?.entry == call.entryID) control.resume()
                        }, Modifier.heightIn(min = 48.dp).semantics { contentDescription = resume },
                            enabled = !call.resumingAudio, shape = MaterialTheme.shapes.medium,
                            colors = ButtonDefaults.buttonColors(disabledContainerColor = colors.primaryContainer,
                                disabledContentColor = colors.onPrimaryContainer),
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                            if (call.resumingAudio) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp,
                                color = colors.onPrimaryContainer, trackColor = colors.onPrimaryContainer.copy(alpha = .2f))
                            else Glyph(R.drawable.ic_headphones, Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(if (call.resumingAudio) stringResource(R.string.resuming_audio) else resume)
                        }
                    }
                }
                val small = compact || LocalDensity.current.fontScale > 1.15f
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    // Replacing the button also cancels an in-flight gesture if the system mutes first.
                    key(wanted) {
                        DeckAction(
                            if (wanted) R.drawable.ic_mic else R.drawable.ic_mic_off,
                            if (pending) R.string.cancel_microphone else if (wanted) R.string.call_close_mic else R.string.call_open_mic,
                            if (pending) R.string.cancel_microphone else if (wanted) R.string.mute else R.string.unmute,
                            enabled = call.canToggleMic && (wanted || !audio.changingPreset),
                            fill = if (wanted) colors.primary else colors.surfaceContainer,
                            inkOverride = if (wanted) colors.onPrimary else colors.onSurface,
                            busy = call.micChanging, compact = small, onClick = mic,
                            state = stringResource(when {
                                call.systemMuted -> R.string.system_muted
                                call.micOn && audio.activation -> if (audio.reading.open) R.string.audio_activation_open else R.string.audio_activation_wait
                                call.micOn -> R.string.microphone_on
                                wanted -> R.string.mic_starting
                                else -> R.string.microphone_off
                            }),
                        )
                    }
                    RoomAudioOutputButton(call, audio.changingPreset, observed = audio.actualOutput, compact = small, clearFailure = {
                        val latest = control.state.value
                        if (latest.entryID == call.entryID && latest.failure?.code == "AUDIO_ROUTE_UNAVAILABLE") control.clearError()
                    }) { target, quickFrom ->
                        if (control.admission?.entry == call.entryID) control.route(target, quickFrom)
                    }
                    DeckAction(
                        R.drawable.ic_chat,
                        if (split) R.string.call_hide else R.string.call_chat,
                        if (split) R.string.hide_chat else R.string.room_chat,
                        enabled = call.chatVisible, compact = small,
                        badge = if (split) 0 else call.chat.unread, onClick = toggleChat,
                    )
                    DeckAction(
                        R.drawable.ic_call_end, R.string.leave_now, R.string.leave_action,
                        enabled = true, compact = small,
                        fill = palette.softDangerFill, inkOverride = palette.softDangerInk, onClick = leave,
                    )
                }
            }
        }
    }
}

@Composable
internal fun RowScope.DeckAction(
    icon: Int, caption: Int, action: Int, enabled: Boolean, badge: Int = 0, compact: Boolean = false,
    fill: Color = Color.Transparent,
    inkOverride: Color? = null,
    state: String? = null, busy: Boolean = false, longClickLabel: String? = null,
    onLongClick: (() -> Unit)? = null, onClick: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    val description = stringResource(action)
    val shape = RoundedCornerShape(20.dp)
    val disabledFill = if (fill == Color.Transparent) Color.Transparent else colors.surfaceContainer.copy(alpha = .55f)
    val animatedFill by animateColorAsState(
        targetValue = if (enabled || busy) fill else disabledFill,
        animationSpec = tween(180),
        label = "Deck action fill",
    )
    val resolvedInk = if (enabled || busy) {
        inkOverride ?: if (fill == Color.Transparent) colors.onSurface else contentColorFor(fill)
    } else colors.onSurface.copy(alpha = .38f)
    Surface(
        Modifier
            .weight(1f)
            .heightIn(min = if (compact) 48.dp else 56.dp)
            .clip(shape)
            .combinedClickable(
                enabled = enabled,
                role = Role.Button,
                onLongClickLabel = longClickLabel,
                onLongClick = onLongClick,
                onClick = { view.chirpHaptic(); onClick() },
            )
            .semantics {
                contentDescription = description
                if (state != null) stateDescription = state
            },
        shape = shape,
        color = animatedFill,
        contentColor = resolvedInk,
    ) {
        Column(
            Modifier.padding(horizontal = 4.dp, vertical = if (compact) 4.dp else 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(if (compact) 0.dp else 4.dp, Alignment.CenterVertically),
        ) {
            BadgedBox(badge = {
                if (badge > 0) Badge(Modifier.offset(x = 2.dp, y = (-2).dp)
                    .border(1.dp, MaterialTheme.colorScheme.surfaceContainerLow, CircleShape)) {
                    Text(if (badge > 99) "99+" else badge.toString())
                }
            }) {
                if (busy) {
                    // A pending microphone can still be muted. Keep the action
                    // visible even on a primary-colored button and between frames.
                    Box(Modifier.size(22.dp), contentAlignment = Alignment.Center) {
                        val ink = LocalContentColor.current
                        CircularProgressIndicator(Modifier.fillMaxSize(), color = ink, strokeWidth = 2.dp,
                            trackColor = ink.copy(alpha = .24f))
                        Glyph(icon, Modifier.size(13.dp))
                    }
                } else Glyph(icon, Modifier.size(22.dp))
            }
            val cancelling = action == R.string.cancel_microphone
            if (!compact || cancelling || action == R.string.mute || action == R.string.unmute) {
                Text(
                    stringResource(caption),
                    Modifier.clearAndSetSemantics {},
                    maxLines = if (cancelling) 2 else 1,
                    textAlign = TextAlign.Center,
                    overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

@Composable
private fun VoiceSeatCard(
    member: MemberView,
    call: CallState,
    state: MainState,
    modifier: Modifier,
    open: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val palette = LocalChirpPalette.current
    val person = member.person
    val author = member.author
    val mine = author.own
    val feedback = if (mine) call.reportedAudio(call.micOn) else member.audio
    val delayed = person.entry in call.delayedAudio
    val localStatus = if (!mine) null else when {
        call.held && call.resumingAudio -> R.string.seat_resuming
        call.held -> R.string.held_call
        call.recoveringVoice -> R.string.reconnecting_voice_short
        !call.live && call.wantsMic && !call.systemMuted -> R.string.mic_wait_short
        call.switchingKeys -> R.string.seat_updating
        !call.live -> R.string.voice_pending_start
        call.systemMuted -> R.string.mic_muted_system
        call.micRequested && !call.micOn -> R.string.mic_start_short
        call.audioStartDelayed && !call.micOn -> R.string.waiting_voice_short
        else -> null
    }
    val receiving = !call.audioStartDelayed || call.delayedAudio.isNotEmpty() && !delayed
    val speaking = author.confirmed && call.live && (if (mine) feedback?.microphone == true else receiving) &&
        person.entry in call.speaking
    val title = author.title()
    val level = call.volumes[person.entry] ?: 1f
    val locallyMuted = author.remote && level == 0f
    val highlightSpeaker = speaking && !locallyMuted
    val duplicate = author.confirmed && call.members.any {
        it.author.entry != author.entry && it.author.shortName() == author.shortName()
    }
    val cardShape = RoundedCornerShape(20.dp)
    val speakingFill = lerp(colors.surfaceContainerLow, tones.mint.container, if (palette.dark) .52f else .60f)
    val cardFill by animateColorAsState(
        targetValue = if (highlightSpeaker) speakingFill else colors.surfaceContainerLow,
        animationSpec = tween(220),
        label = "Seat fill",
    )
    val speakingBorderColor by animateColorAsState(
        targetValue = if (highlightSpeaker) tones.mint.ink.copy(alpha = .68f) else Color.Transparent,
        animationSpec = tween(220),
        label = "Seat border",
    )
    val cardBorder = when {
        highlightSpeaker -> BorderStroke(1.dp, speakingBorderColor)
        else -> palette.cardBorder
    }
    val volume = when {
        !author.remote || level == 1f -> null
        level == 0f -> stringResource(R.string.member_muted)
        else -> stringResource(R.string.member_volume, (level * 100f + .5f).toInt())
    }
    Surface(
        onClick = open,
        modifier = modifier.chirpShadow(cardShape, elevation = if (highlightSpeaker && !palette.dark) 3.dp else palette.cardElevation),
        shape = cardShape,
        color = cardFill,
        border = cardBorder,
    ) {
        Column(Modifier.padding(horizontal = 12.dp, vertical = 14.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)) {
            Box(Modifier.fillMaxWidth()) {
                if (author.confirmed) PlatformBadge(author.platform, Modifier.align(Alignment.TopStart), subtle = true)
                Glyph(R.drawable.ic_info, Modifier.align(Alignment.TopEnd).size(17.dp), label = stringResource(R.string.member_details),
                    tint = colors.onSurfaceVariant.copy(alpha = .72f))
                Box(Modifier.align(Alignment.TopCenter).padding(top = 12.dp)) {
                    SeatPortrait(state, author, highlightSpeaker, cardFill)
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(4.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                Text(title, style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (author.identity == RoomIdentity.Unverified || author.identity == RoomIdentity.NewDevice) {
                    StatusPill(stringResource(R.string.room_unverified), ChirpTone.Amber)
                }
            }
            if (duplicate) author.fingerprint?.let {
                Text(stringResource(R.string.fingerprint_prefix, it.take(12)),
                    style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant, textAlign = TextAlign.Center)
            }
            SeatAudioIcons(feedback, speaking, locallyMuted, call.recoveringVoice, localStatus)
            if (volume != null) StatusPill(volume, if (level == 0f) ChirpTone.Rose else ChirpTone.Blue,
                icon = if (level == 0f) R.drawable.ic_speaker_off else null, maxLines = 2)
            if (delayed) Text(stringResource(R.string.voice_delayed), style = MaterialTheme.typography.labelSmall,
                color = colors.error, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun SeatPortrait(state: MainState, author: RoomAuthor, speaking: Boolean, ringCutout: Color) {
    if (!author.confirmed) {
        Box(Modifier.padding(5.dp).size(60.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainer),
            contentAlignment = Alignment.Center) { Glyph(R.drawable.ic_account) }
        return
    }
    Box {
        RoomAvatar(state, author, 60, speaking)
        if (author.remote) {
            val swatch = LocalChirpTones.current[author.statusTone()]
            Surface(Modifier.align(Alignment.BottomEnd), shape = CircleShape, color = swatch.container,
                border = BorderStroke(2.dp, ringCutout), contentColor = swatch.ink) {
                Glyph(if (author.identity == RoomIdentity.Verified) R.drawable.ic_shield else R.drawable.ic_notice,
                    Modifier.padding(5.dp).size(15.dp), label = author.statusLabel())
            }
        }
    }
}

@Composable
private fun SeatAudioIcons(
    feedback: RoomAudioStatus?, speaking: Boolean, locallyMuted: Boolean, reconnecting: Boolean, localStatus: Int?,
) {
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        if (localStatus != null) {
            val muted = localStatus == R.string.mic_muted_system
            val inactive = localStatus == R.string.held_call
            val tint = if (muted || inactive) tones.amber.ink else tones.blue.ink
            Glyph(when {
                muted -> R.drawable.ic_mic_off
                inactive -> R.drawable.ic_speaker_off
                else -> R.drawable.ic_clock
            }, Modifier.size(17.dp), tint = tint)
            Text(stringResource(localStatus), style = MaterialTheme.typography.labelMedium, color = tint)
        } else if (reconnecting && feedback == null) {
            Glyph(R.drawable.ic_headphones, Modifier.size(17.dp), tint = tones.blue.ink)
            Text(stringResource(R.string.reconnecting_voice_short), style = MaterialTheme.typography.labelMedium, color = tones.blue.ink)
        } else if (feedback != null) {
            // This is the device's own listening status. Muting it locally doesn't change that status.
            Glyph(if (feedback.listening) R.drawable.ic_speaker else R.drawable.ic_speaker_off,
                Modifier.size(19.dp), label = stringResource(if (feedback.listening) R.string.listening_on else R.string.listening_paused),
                tint = if (feedback.listening) colors.onSurfaceVariant else tones.amber.ink)
            Glyph(if (feedback.microphone) R.drawable.ic_mic else R.drawable.ic_mic_off,
                Modifier.size(19.dp), label = stringResource(if (feedback.microphone) R.string.microphone_on else R.string.microphone_off),
                tint = if (feedback.microphone) tones.mint.ink else colors.onSurfaceVariant)
        } else {
            Glyph(R.drawable.ic_clock, Modifier.size(17.dp), label = stringResource(R.string.audio_unknown),
                tint = colors.onSurfaceVariant)
            Text(stringResource(R.string.audio_pending_short), style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
        }
        if (speaking) {
            val label = stringResource(R.string.voice_activity)
            SpeechSignal(if (locallyMuted) colors.onSurfaceVariant else tones.mint.ink,
                Modifier.size(18.dp).semantics { contentDescription = label })
        }
    }
}
