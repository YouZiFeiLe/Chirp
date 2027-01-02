package cn.youzifeile.chirp.media

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.SystemClock
import androidx.core.content.ContextCompat
import androidx.core.telecom.CallEndpointCompat
import cn.youzifeile.chirp.data.*
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.update

internal enum class CallPhase { Idle, Joining, Securing, Connected, Leaving }
internal data class MemberView(val person: RoomMember, val author: RoomAuthor, val audio: RoomAudioStatus?) {
    init {
        require(author.entry == person.entry && author.account == person.account && author.device == person.device &&
            (if (author.confirmed) person.admitted else audio == null))
    }
}
internal data class CallState(
    val room: LobbyRoom? = null, val phase: CallPhase = CallPhase.Idle, val entryID: String? = null,
    val members: List<MemberView> = emptyList(), val waiting: List<WaitingRequest> = emptyList(),
    val retrying: String? = null, val keys: KeySchedule? = null, val audience: RoomAudience? = null,
    val recoveringVoice: Boolean = false,
    val speaking: Set<String> = emptySet(), val micOn: Boolean = false, val micRequested: Boolean = false,
    val micChanging: Boolean = false, val systemMuted: Boolean = false, val held: Boolean = false,
    val microphoneRevision: Long = 0, val micRetry: Boolean = false,
    val permission: CallMicrophone.Permission? = null,
    val resumingAudio: Boolean = false,
    val routeChanging: Boolean = false, val endpoints: List<CallEndpointCompat> = emptyList(), val endpoint: CallEndpointCompat? = null,
    val admitted: Boolean = false, val chatVisible: Boolean = false, val connectingMedia: Boolean = false,
    val audioStartDelayed: Boolean = false,
    val chat: ChatState = ChatState(),
    val selectedFiles: List<Uri> = emptyList(), val selecting: AttachmentSelection? = null,
    val exportTarget: DocumentExport? = null, val exportingName: String? = null,
    val files: FilePanel = FilePanel(), val cacheRevision: Long = 0, val maintenance: Boolean = false,
    val volumes: Map<String, Float> = emptyMap(), val lastAudibleVolumes: Map<String, Float> = emptyMap(),
    val reception: ReceptionSample? = null, val failure: ClientFailure? = null, val leftRoom: String? = null,
    val security: RoomSecurity = RoomSecurity.Connecting,
    val verificationTargets: List<RoomVerification> = emptyList(),
    // Display expiry only. All send and receive paths still check the group itself.
    val permitUntil: Long? = null,
    val departure: Departure? = null,
) {
    val needsExitCheck get() = departure != null && (phase == CallPhase.Leaving || departure.status != ExitStatus.Confirmed)
    val mayResumeMic get() = live && micOn && micRequested && !micChanging && !systemMuted &&
        !routeChanging && !resumingAudio && permission == null && !recoveringVoice && failure == null
    val canChangeOutput get() = entryID != null && phase != CallPhase.Leaving && !held && !routeChanging && !micChanging
    val canChangePreset get() = (phase == CallPhase.Idle || phase == CallPhase.Connected) &&
        !routeChanging && !micChanging && !resumingAudio
    fun canChangeOutput(changingPreset: Boolean) = canChangeOutput && !changingPreset
    // AudioManager and Telecom can deliver their route callbacks in either order.
    // A known external device rules out a built-in shortcut. It can never be
    // converted to a Telecom endpoint by guessing its name or identifier.
    fun reportedEndpoint(observed: AudioDevice?): CallEndpointCompat? = endpoint?.takeUnless {
        observed?.builtInOutput == false && it.builtInOutput
    }

    fun alternateBuiltInOutput(observed: AudioDevice? = null): CallEndpointCompat? {
        val current = reportedEndpoint(observed) ?: return null
        if (endpoints.singleOrNull { it.identifier == current.identifier }?.type != current.type) return null
        val alternate = when (current.type) {
            CallEndpointCompat.TYPE_SPEAKER -> CallEndpointCompat.TYPE_EARPIECE
            CallEndpointCompat.TYPE_EARPIECE -> CallEndpointCompat.TYPE_SPEAKER
            else -> return null
        }
        return endpoints.singleOrNull { it.type == alternate && it.identifier != current.identifier }
            ?.takeIf { candidate -> endpoints.count { it.identifier == candidate.identifier } == 1 }
    }

    // An earlier gesture must not route a newly connected headset to the loudspeaker.
    // Only an explicit choice in the device picker may switch from an external route.
    fun resolveOutput(target: CallEndpointCompat, quickFrom: CallEndpointCompat?, observed: AudioDevice? = null): CallEndpointCompat? {
        if (quickFrom != null) {
            if (endpoint?.identifier != quickFrom.identifier || endpoint.type != quickFrom.type) return null
            val alternate = alternateBuiltInOutput(observed) ?: return null
            if (target.identifier != alternate.identifier || target.type != alternate.type) return null
        }
        return endpoints.singleOrNull { it.identifier == target.identifier }?.takeIf { it.type == target.type }
    }

    // A playout fault can suspend audio without revoking the current group permit.
    val dataReady get() = phase == CallPhase.Connected && audience != null
    val live get() = phase == CallPhase.Connected && !held
    val canSwitchRooms get() = entryID != null &&
        (phase == CallPhase.Connected || phase == CallPhase.Securing && chatVisible)
    // Drop the conversation immediately. Only an applicant who never reached
    // the live stage can return to that room's preview after withdrawal.
    fun leaving(exit: Departure? = null) = CallState(room = room, phase = CallPhase.Leaving, entryID = entryID, admitted = admitted,
        departure = exit,
        leftRoom = room?.id?.takeUnless { chatVisible })
    val switchingKeys get() = chatVisible && phase == CallPhase.Securing && !connectingMedia &&
        !held && !recoveringVoice && keys?.previous == true
    val showWarning get() = !live && !switchingKeys
    val highlightReturn get() = admitted && security.level == SecurityLevel.Limited
    fun encryptedHere(now: Long) = admitted && live && dataReady && !recoveringVoice && !connectingMedia &&
        security.level != SecurityLevel.Unsafe && now < (permitUntil ?: 0L)
    val wantsMic get() = micRequested || micOn
    val canToggleMic get() = wantsMic ||
        (live && !systemMuted && !micChanging && !routeChanging)
    fun openBlock(revision: Long) = when {
        revision != microphoneRevision -> MicBlock.staleButton
        wantsMic -> MicBlock.alreadyRequested
        held -> MicBlock.held
        systemMuted -> MicBlock.systemMuted
        routeChanging -> MicBlock.changingRoute
        !canToggleMic -> MicBlock.starting
        else -> null
    }
    fun canOpenMicrophone(revision: Long) = openBlock(revision) == null
    // Never present a partial review as a smaller audience or a solo room.
    val recipients: List<RoomAuthor>? get() {
        if (audience == null || entryID == null || members.any { !it.author.confirmed } ||
            members.singleOrNull { it.author.own }?.person?.entry != entryID) return null
        return members.filter { it.author.remote }.map { it.author }
    }
    fun currentRemote(owner: String?, author: RoomAuthor) = owner != null && owner == entryID && author.remote &&
        members.any { it.author.remote && it.author.sameDevice(author) }
    val canSendChat get() = dataReady && recipients != null && chat.canSend
    val exporting get() = exportingName != null
    val canExport get() = !exporting && exportTarget == null
    // An established conversation retains its audience during a same-roster
    // rekey. Local review and queuing can continue. Publication needs a permit.
    val canQueueTransfer get() = dataReady ||
        (chatVisible && entryID != null && phase == CallPhase.Securing && audience != null)
    val canSelectFile get() = canQueueTransfer && recipients != null && !maintenance && selecting == null
    val canSendFile get() = dataReady && !maintenance && !files.senderBusy && !recipients.isNullOrEmpty() &&
        !chat.pending && (selecting == null || selecting.entry == entryID && selecting.audience == audience)
    // During a key change there may briefly be no usable roster. Only a confirmed
    // different audience invalidates an in-flight picker or its reviewed files.
    fun reconcileSelection(): CallState {
        if (selecting == null || !maintenance && entryID == selecting.entry &&
            (audience == null || audience == selecting.audience)) return this
        return discardSelection(selecting.id, if (maintenance) "MAINTENANCE" else "RECIPIENTS_CHANGED")
    }
    fun discardSelection(id: String?, error: String? = null): CallState {
        if (id == null || selecting?.id != id) return this
        return copy(selecting = null, selectedFiles = emptyList(), failure = failure ?: error?.let(::ClientFailure))
    }
    fun picked(id: String?, uris: List<Uri>, live: RoomAudience?): CallState {
        if (selecting == null || selecting.id != id || selectedFiles.isNotEmpty()) return this
        if (uris.isEmpty()) return discardSelection(id)
        if (maintenance) return discardSelection(id, "MAINTENANCE")
        if (!canQueueTransfer || entryID != selecting.entry || audience != selecting.audience || live != audience)
            return discardSelection(id, "RECIPIENTS_CHANGED")
        if (uris.size > 16 || uris.any { it.scheme != "content" || it.authority.isNullOrBlank() })
            return discardSelection(id, "ATTACHMENT_LIMIT")
        return copy(selectedFiles = uris.distinct())
    }
    val diagnostics get() = reception?.tracks.orEmpty()
    fun interrupted() = copy(held = true, resumingAudio = false, micRequested = false, micOn = false,
        micChanging = false, microphoneRevision = microphoneRevision + 1, permission = null,
        audioStartDelayed = false, speaking = emptySet(), reception = null)
    fun withSystemMute(muted: Boolean) = if (muted == systemMuted) this else copy(
        systemMuted = muted, micRequested = micRequested && !muted, micOn = micOn && !muted,
        permission = permission.takeUnless { muted }, micChanging = micChanging && !muted,
        microphoneRevision = if (muted) microphoneRevision + 1 else microphoneRevision)
    fun captureSilenced() = if (!wantsMic || held || systemMuted) this else copy(
        micRequested = false, micOn = false, micChanging = true, microphoneRevision = microphoneRevision + 1, permission = null,
        failure = failure ?: ClientFailure(CAPTURE_SILENCED))
    fun reportedAudio(capturing: Boolean, handingOff: Boolean = false): RoomAudioStatus? {
        if (phase != CallPhase.Connected) return null
        return RoomAudioStatus.confirmed(!held, off = held || systemMuted || !micRequested,
            on = micOn && !micChanging, capturing = capturing, handingOff = handingOff)
    }
    val delayedAudio get() = if (held || !live && !audioStartDelayed) emptySet() else
        reception?.delayed.orEmpty().filterTo(mutableSetOf()) { entry ->
            volumes[entry] != 0f && members.any { it.person.entry == entry && it.author.remote }
        }
    val attachmentPolicy get() = when {
        !dataReady -> AttachmentPolicy.Paused
        diagnostics.any { it.subscribed && !it.muted && it.quality == "LOST" } -> AttachmentPolicy.Paused
        diagnostics.any { it.subscribed && !it.muted && (it.quality == "POOR" || (it.jitterMS ?: 0.0) >= 40) } -> AttachmentPolicy.Constrained
        else -> AttachmentPolicy.Normal
    }
}

internal fun RoomSwitch.stillInSource(call: CallState) =
    call.canSwitchRooms && call.entryID == source.entry && call.room?.id == source.room

internal fun CallState.withMemberVolume(identity: String, volume: Float): CallState {
    if (!volume.isFinite() || members.none { it.author.remote && it.author.entry == identity }) return this
    val level = (volume.coerceIn(0f, 2f) * 20).roundToInt() / 20f
    return copy(volumes = volumes + (identity to level), lastAudibleVolumes =
        if (level > 0f) lastAudibleVolumes + (identity to level) else lastAudibleVolumes)
}
internal fun CallState.toggledVolume(identity: String) =
    if ((volumes[identity] ?: 1f) == 0f) lastAudibleVolumes[identity] ?: 1f else 0f

// Loss of a waiting reservation does not identify the reason or imply a live call was interrupted.
internal fun ClientFailure.forRoomEntry(admitted: Boolean, source: EndSource? = null): ClientFailure = when {
    !admitted && code in setOf("GROUP_UNAVAILABLE", "GROUP_STATE_CHANGED", "DENIED") -> ClientFailure("JOIN_ENDED")
    admitted && source == EndSource.leaseExpired && code == "GROUP_LEASE_EXPIRED" -> ClientFailure("ROOM_RENEWAL_EXPIRED")
    admitted && source == EndSource.roomStream && code in setOf("CLIENT_NETWORK_FAILURE", "CLIENT_NETWORK_TIMEOUT",
        "CLIENT_NETWORK_UNAVAILABLE", "TUNNEL_INTERRUPTED") -> ClientFailure("ROOM_CONNECTION_LOST")
    else -> this
}

// The signal worker may reach Main while the failed room reader is still
// unwinding. Keep the observed room error for both departure and completion.
// Never relabel a denial, takeover, explicit exit or an unrelated media error.
internal fun ClientFailure.withRoomInterruption(admitted: Boolean, first: EndObservation): ClientFailure {
    if (!admitted || code != "MEDIA_DISCONNECTED" || first.local || first.source != EndSource.roomStream) return this
    val observed = first.code?.let(::ClientFailure)?.forRoomEntry(admitted, first.source)
    return observed?.takeIf { it.code == "ROOM_CONNECTION_LOST" } ?: this
}

internal fun ClientFailure.forMediaEntry(entered: Boolean): ClientFailure =
    if (!entered && code == "MEDIA_DISCONNECTED") ClientFailure("MEDIA_CONNECT_FAILED") else this

internal class JoinRequest(val group: GroupSession, val room: LobbyRoom, val previous: Admission?,
                           val microphone: CallMicrophone, val visit: RoomVisit?) {
    val admission get() = group.place
    // Opaque, process-local identifier for explicit service and notification intents.
    val actionId = randomBytes(16).hex()
    var releasing = false
    var forSwitch = false
    var release: Deferred<Result<ReleasedPlace>>? = null
    var error: ClientFailure? = null
    var finished = false
    var recoveryNotice: Job? = null
    var audioNotice: Job? = null
    var resumeAudio: Job? = null
    var initialOutputPending = true
    var routeDeadline: Job? = null
    var muteKnown = false
    val reception = CallReception()
    var expireSample: Job? = null
    val admitted = CompletableDeferred<Unit>()
    val completed = CompletableDeferred<Boolean>()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
}

/** Main-dispatcher owner for one Telecom call. An entry stays claimed until media and withdrawal have both drained. */
internal class CallController(private val context: Context, settings: LocalSettings) {
    private val mutable = MutableStateFlow(CallState())
    val state = mutable.asStateFlow()
    private val current get() = state.value
    private val lifetime = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var reservation: CallMicrophone? = null
    private val reserving get() = reservation != null
    private var foreground = false
    private var inputGeneration = 0L
    private var lastAudioInterruption = 0L
    private var pending: CallMicrophone? = null
    private var permissionDenied = false
    private val protection = MicrophoneProtection(context, stop = ::protect, screenOff = {
        // Screen-off can precede onStop, even while the permission dialog is open.
        backgroundMicrophones(stopped = true)
    })
    val audio = AudioControl(context, { reserving || request != null },
        inputChanged = ::protect,
        changingAudio = { current.routeChanging || current.micChanging || current.held },
        presetBlocked = { reserving || !current.canChangePreset }) { code ->
        request?.let { fail(it, ClientFailure(code)) }
    }
    val cache = AttachmentCache(context.cacheDir)
    private val sounds = RoomPresenceSounds(context)
    private val prepared = lifetime.async { sounds.prepare() }
    private val membership = MutableStateFlow(true)
    val membershipSounds = membership.asStateFlow()
    private var cues: RoomCues? = null
    var lastDisconnectPlayback: Deferred<CueResult>? = null
        private set
    init {
        lifetime.launch {
            settings.membershipSounds.catch { audio.reportError("SETTINGS_FAILED") }.collect {
                membership.value = it
                cues?.membership(it)
            }
        }
    }

    private val diagnostics = CallDiagnostics()
    @Volatile private var request: JoinRequest? = null
    private var history: RoomHistory? = null
    private val presentationOwner get() = history?.api
    private var service: CallService? = null
    private var work: Job? = null
    private var media: RoomMedia? = null
    private var chat: RoomChat? = null
    private var files: RoomAttachments? = null
    private var lastRound: String? = null
    private var lastReport: RoomAudioStatus? = null
    val admission get() = request?.admission
    fun exiting(reservation: Job?) = RoomExit(reservation, request?.completed ?: history?.last?.cleanup)
    val group get() = request?.takeUnless { it.releasing }?.group

    private fun stage(event: CallStage, failure: String? = null) =
        diagnostics.lifecycle(event, current, audio.settings.preset, failure)

    private fun logMic(call: JoinRequest, action: MicAction, block: MicBlock? = null,
        bridge: MicrophoneBridge = MicrophoneBridge.None) =
        diagnostics.microphone(call, current, foreground, service?.microphoneActive(call) == true, action, block, bridge)

    private fun granted() = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
        PackageManager.PERMISSION_GRANTED

    fun expect(choice: CallMicrophone) {
        pending?.stop()
        pending = choice
        choice.checkAccess(granted())
        if (!foreground || !protection.allows(choice) || current.held || current.systemMuted) choice.stop()
        diagnostics.pending(choice, foreground, MicAction.expect)
    }

    fun forget(choice: CallMicrophone) {
        if (pending !== choice) return
        pending = null
        choice.stop()
    }

    private fun canReturn(plan: RoomRejoin) = foreground && !plan.visit.closed &&
        plan.inputGeneration >= lastAudioInterruption && (!plan.hadPermission || granted()) &&
        protection.audioSafe && !current.held

    fun checkReturn(plan: RoomRejoin) = verify(canReturn(plan), "GROUP_STATE_CHANGED")

    fun expectReturn(plan: RoomRejoin, choice: CallMicrophone) {
        checkReturn(plan)
        if (!plan.openMicrophone(inputGeneration) || !granted()) choice.stop()
        expect(choice)
    }

    fun cancelReturn(plan: RoomRejoin) {
        if (plan.visit.returning !== plan) return
        plan.visit.close()
        if (request?.visit === plan.visit) leave()
    }

    suspend fun join(api: Gateway, local: LocalDevice, check: Preflight,
                     destination: () -> LobbyRoom, choice: CallMicrophone, trust: () -> RoomTrust) =
        join(api, local, check, destination, choice, null, trust)

    suspend fun join(api: Gateway, local: LocalDevice, check: Preflight,
                     destination: () -> LobbyRoom, choice: CallMicrophone, visit: RoomVisit?, trust: () -> RoomTrust): Admission? {
        verify(request == null && !reserving && pending === choice, "GROUP_STATE_CHANGED")
        diagnostics.pending(choice, foreground, MicAction.checked)
        val previous = history?.takeIf { it.api === api }
        verify(previous == null || previous.matches(api, local.ref), "IDENTITY_CHANGED")
        val visits = previous ?: RoomHistory(api, local.ref).also {
            history = it
            mutable.value = CallState()
        }
        verify(visits.last?.settled != false, "ROOM_RELEASE_UNKNOWN")
        val returning = visit?.returning
        if (returning != null) {
            checkReturn(returning)
            verify(!returning.prior.belongsTo(api) || visits.last === returning.prior, "GROUP_STATE_CHANGED")
        } else if (visits.mutedRoom == check.room) choice.stop()
        reservation = choice
        try {
            return reserveAndStart(visits, local, check, destination, choice, visit, trust)
        } finally {
            forget(choice)
            if (reservation === choice) {
                reservation = null
                if (request == null) audio.resumeSettingsIfIdle()
            }
        }
    }

    suspend fun confirmExit(api: Gateway, local: LocalDevice): Boolean {
        val visits = history ?: return false
        val previous = visits.last ?: return false
        if (!visits.matches(api, local.ref) || !foreground || reserving) return false
        val released = previous.confirm(api)
        return released && foreground && history === visits && visits.last === previous && request == null && !reserving
    }

    // A reserve may complete after its UI task was cancelled. Leave that exact
    // position on its original connection, without touching a replacement login.
    private suspend fun abandon(visits: RoomHistory, place: Admission) {
        val time = SystemClock::elapsedRealtime
        val end = EndObservation(EndSource.user, null, time(), true)
        val exit = RoomWithdrawal(visits.api, place, end, lifetime, time, changed = ::exitChanged)
        if (history === visits) {
            visits.last = exit
            mutable.value = CallState(departure = Departure(null, exit.status, visits.mutedRoom))
        }
        if (exit.begin().await().isFailure) invalid("RESERVATION_RELEASE_UNKNOWN")
    }

    private suspend fun reserveAndStart(visits: RoomHistory, local: LocalDevice, check: Preflight,
                                        destination: () -> LobbyRoom, choice: CallMicrophone, visit: RoomVisit?,
                                        trust: () -> RoomTrust): Admission? {
        val api = visits.api
        audio.prepareForCall()
        prepared.await()
        val room = destination()
        verify(history === visits && request == null && pending === choice && api.isOpen && check.room == room.id,
            "GROUP_STATE_CHANGED")
        val returning = visit?.returning
        val place = api.reserve(check, { visits.remember(it) && returning?.remember(it) != false }) { abandon(visits, it) }
        val next = try {
            val latest = destination()
            verify(history === visits && request == null && pending === choice && api.isOpen && latest.id == place.room,
                "GROUP_STATE_CHANGED")
            if (returning != null) {
                checkReturn(returning)
                if (!returning.openMicrophone(inputGeneration)) choice.stop()
            }
            choice.bind(api, place)
            JoinRequest(GroupSession(api, place, local, trust(), SystemClock::elapsedRealtime, lifetime,
                elapsedNanos = SystemClock::elapsedRealtimeNanos), latest, check.previous, choice, visit)
        } catch (e: Throwable) {
            withContext(NonCancellable) { abandon(visits, place) }
            throw e
        }
        pending = null
        visits.entered(place.room)
        visits.last = null
        request = next
        try {
            start(next)
        } catch (e: Exception) {
            // Once a request is owned here, finish() publishes the single
            // failure after cleanup, just as for an asynchronous service error.
            fail(next, e.clientFailure("CALL_SERVICE_UNAVAILABLE"))
            return null
        }
        return place.takeUnless { next.releasing }
    }
    private fun start(next: JoinRequest) {
        val group = next.group
        group.withdrawOnFailure = next.visit != null
        val place = next.admission
        val warning = WarningGate(next.scope, SystemClock::elapsedRealtime, { group.security.scope }) { until ->
            if (request === next && !next.releasing) {
                try { media?.warningChanged(until) }
                catch (e: Exception) { fail(next, e.clientFailure("AUDIO_ENCRYPTION_FAILED")) }
            }
        }
        val local = RoomCues(next.scope, SystemClock::elapsedRealtime, sounds, warning, sounds::chinese) {
            if (request !== next || next.releasing || media?.available != true || current.routeChanging)
                CueResult.Unavailable else sounds.outputFailure()
        }
        cues = local
        local.membership(membership.value)
        group.beforeDowngrade = warning::arm
        next.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            group.securityEvents.collect { event ->
                if (!next.releasing && request === next && group.security.scope == event.scope) local.changed(event)
            }
        }
        lastRound = null
        lastReport = null
        mutable.value = CallState(room = next.room, entryID = place.entry, phase = CallPhase.Joining,
            failure = if (next.microphone.confirmInput) ClientFailure("MICROPHONE_CONFIRM_INPUT") else null)
        diagnostics.resetTransport()
        stage(CallStage.admissionAccepted)
        val transcript = group.transcript { value ->
            if (request === next && !next.releasing) mutable.update { it.copy(chat = value) }
        }
        chat = transcript
        files = attachments(next, transcript)
        group.localAudio = {
            val transport = media
            if (request !== next || next.releasing || transport?.available != true || !group.permitted) null
            else current.reportedAudio(transport.micOn && allowed(next), transport.handingOff)
        }
        group.failed = { e -> fail(next, e.clientFailure("GROUP_UNAVAILABLE").forRoomEntry(next.admitted.isCompleted, group.ending.cause?.source)) }
        group.changed = { synchronize(next) }
        group.received = { peer, file, bytes ->
            verify(request === next && !next.releasing, "GROUP_STATE_CHANGED")
            if (file) {
                AttachmentDescriptor.open(bytes, group.audience ?: invalid(), place.room, peer.entry).use { descriptor ->
                    files?.receive(descriptor)
                }
            } else transcript.receive(peer.entry, bytes.textUtf8())
            (if (file) LogEvent.receiveAttachment else LogEvent.receiveMessage).record()
        }
        group.start()
        stage(CallStage.groupStarted)
        verify(!next.releasing, "GROUP_UNAVAILABLE")
        context.startService(Intent(context, CallService::class.java).setIdentifier(next.actionId))
            ?: invalid("CALL_SERVICE_UNAVAILABLE")
        next.scope.launch {
            delay(12_000)
            if (request === next && service == null) fail(next, ClientFailure("CALL_SERVICE_UNAVAILABLE"))
        }
    }
    private fun attachments(call: JoinRequest, transcript: RoomChat) = RoomAttachments(
        cache, call.group, call.scope, transcript,
        policy = { current.attachmentPolicy }, publish = { panel ->
            if (request === call && !call.releasing) mutable.update { it.copy(files = panel) }
        }, failure = { if (request === call && !call.releasing) showError(it) },
    )
    private fun GroupSession.views(roster: RoomRoster?): List<MemberView> {
        val reports = memberAudio
        return members.mapIndexed { index, m ->
            val author = roster?.authors?.get(index) ?: RoomAuthor.unavailable(m)
            MemberView(m, author, reports[m.entry]?.takeIf { author.remote })
        }
    }
    private fun synchronize(call: JoinRequest) {
        if (request !== call || call.releasing) return
        val g = call.group
        val active = g.activeMembers
        val permitted = g.permitted
        // The local signaling connection and a current permit are sufficient
        // in a quiet room. Playback checks concern published, unmuted tracks only.
        val connected = media?.available == true
        val entered = current.chatVisible
        // Admission is sticky. The active key can disappear temporarily during
        // a rebuild, and the first playback permit may arrive after admission.
        val admitted = call.admitted.isCompleted || g.active != null
        val playback = EntryReadiness(entered, permitted, connected, current.held,
            entered || (connected && permitted && media?.readyToListen() == true))
        val ready = playback.ready
        val returning = call.visit?.returning
        if (!entered && ready && returning != null) {
            if (!returning.inTime || !canReturn(returning)) {
                cancelReturn(returning)
                return
            }
            if (!returning.openMicrophone(inputGeneration)) call.microphone.stop()
        }
        if (!playback.awaitingAudio) {
            call.audioNotice?.cancel()
            call.audioNotice = null
        } else if (call.audioNotice == null) {
            call.audioNotice = call.scope.launch {
                delay(8_000)
                if (request === call && !call.releasing && !current.chatVisible &&
                    !current.held && g.permitted && media?.available == true) {
                    if (media?.readyToListen() == true) synchronize(call)
                    else mutable.update { it.copy(audioStartDelayed = true) }
                }
            }
        }
        val roster = g.roster()
        val members = if (admitted) g.views(roster) else emptyList()
        chat?.audienceChanged(roster?.audience)
        val ids = members.map { it.person.entry }.toSet()
        val requests = g.displayRequests
        val changedRound = lastRound != g.active
        val continuous = changedRound && lastRound != null && lastRound == g.continuousFrom && ready && permitted
        val carryMic = continuous && call.microphone.established &&
            media?.let { it.handingOff || it.micOn && it.capturingCurrentRound } == true
        if (changedRound) {
            call.microphone.roundChanged()
            lastRound = g.active
            if (lastRound != null) { diagnostics.keyRevision++; stage(CallStage.keysInstalled) }
        }
        if (admitted) call.microphone.observe(g.api, g.place, g.formalSession)
        val listenRound = g.active?.takeIf { permitted && !g.awaitingSwitch && !current.held }
        val now = SystemClock.elapsedRealtime()
        if (continuous && listenRound != null) {
            call.reception.carry(checkNotNull(g.continuousFrom), listenRound, now) { media?.matchesReceiver(it) == true }
        }
        val sample = call.reception.current(listenRound, now)
        val waiting = current.chatVisible && connected && !current.held && g.waitingForPermit
        if (!waiting) {
            call.recoveryNotice?.cancel()
            call.recoveryNotice = null
        } else if (call.recoveryNotice == null) {
            call.recoveryNotice = call.scope.launch {
                // A single missing permit sample is expected at an ordinary cutover.
                delay(1_000)
                if (request === call && !call.releasing && !current.held && g.waitingForPermit) {
                    mutable.update { it.copy(recoveringVoice = true, keys = null) }
                }
            }
        }
        val recovering = waiting && current.recoveringVoice
        val keys = g.keySchedule(ready || waiting && !recovering)
        mutable.update { s ->
            s.copy(phase = if (ready) CallPhase.Connected else CallPhase.Securing, members = members,
                waiting = requests, retrying = g.retryingRequest, security = g.security,
                verificationTargets = active.mapNotNull { g.verification(it.entry) },
                permitUntil = g.lease.takeIf { ready && permitted && connected },
                keys = keys, recoveringVoice = recovering, audience = roster?.audience,
                micOn = s.micOn && permitted && (!changedRound || carryMic),
                volumes = s.volumes.filterKeys { it in ids }, lastAudibleVolumes = s.lastAudibleVolumes.filterKeys { it in ids },
                admitted = admitted, chatVisible = entered || ready,
                connectingMedia = admitted && (!connected || !entered && !ready),
                audioStartDelayed = playback.awaitingAudio && s.audioStartDelayed, reception = sample,
                speaking = if (ready && (!changedRound || continuous) && !s.held) s.speaking.intersect(ids)
                    else emptySet()).reconcileSelection()
        }
        if (ready && !entered) {
            stage(CallStage.activated)
            call.visit?.activated()
        }
        // The ordered admission can start signaling in parallel with the first permit.
        // EntryReadiness and the native voice gate still require a current grant.
        if (g.active != null && call.admitted.complete(Unit)) LogEvent.join.record()
        // A hold may cancel a pending warning and synchronously end its wait.
        // Install the latest microphone and hold state before that can happen.
        updateMedia()
        cues?.update(current.security, if (ready) active.mapTo(mutableSetOf()) { it.entry } else null,
            !current.held)
    }
    private fun bindingBlock(call: JoinRequest): MicBlock? {
        val g = call.group
        val s = current
        return when {
            request !== call || call.releasing || presentationOwner !== g.api ||
                s.entryID != g.place.entry || s.room?.id != g.place.room || !s.admitted -> MicBlock.wrongCall
            s.held -> MicBlock.held
            !call.microphone.boundTo(g.api, g.place, g.formalSession) -> MicBlock.noSession
            g.active == null -> MicBlock.noRound
            !g.permitted -> MicBlock.noPermit
            !s.live || media?.available != true -> MicBlock.disconnected
            s.systemMuted -> MicBlock.systemMuted
            !call.muteKnown -> MicBlock.unknownMute
            // Only an already-open recorder can continue during an output switch.
            s.routeChanging && !(s.micOn && call.microphone.established) -> MicBlock.changingRoute
            call.initialOutputPending -> MicBlock.initialRoute
            s.endpoint?.let { s.resolveOutput(it, null) } == null -> MicBlock.endpoint
            else -> null
        }
    }

    private fun bound(call: JoinRequest) = bindingBlock(call) == null

    private fun allowed(call: JoinRequest): Boolean {
        val mic = call.microphone
        return mic.wanted && (foreground || mic.established) && mic.permission == null &&
            granted() && protection.allows(mic) && bound(call) && routeAvailable() && service?.microphoneActive(call) == true
    }

    private fun routeAvailable() = audio.state.value.usableInput(current.endpoint?.type)

    // A missing initial list is not an authorization. A valid callback can finish
    // discovery. A timeout can only cancel the choice, never enable capture.
    private fun awaitRoute(call: JoinRequest, block: MicBlock): MicBlock {
        if (call.routeDeadline == null) {
            call.routeDeadline = call.scope.launch {
                delay(CALL_ACTION_TIMEOUT)
                if (request === call && !call.releasing && call.microphone.awaitingInitialRoute) {
                    protect(MicProtection.failedRoute)
                }
            }
        }
        return block
    }

    // Only a null result authorizes the media layer to start a capture attempt.
    private fun prepareCapture(call: JoinRequest): MicBlock? {
        val mic = call.microphone
        if (!mic.wanted) return MicBlock.off
        val protectionBlock = when {
            current.held -> MicBlock.held
            current.systemMuted -> MicBlock.systemMuted
            !protection.allows(mic) -> MicBlock.protection
            else -> null
        }
        if (protectionBlock != null) {
            mic.stop()
            return protectionBlock
        }
        val block = bindingBlock(call)
        if (mic.awaitingInitialRoute && current.live && !current.routeChanging &&
            (block == MicBlock.initialRoute || block == MicBlock.endpoint || block == MicBlock.unknownMute ||
                block == null && !routeAvailable())) {
            mic.checkAccess(granted())
            if (mic.wanted) return awaitRoute(call, block ?: MicBlock.device)
        }
        call.routeDeadline?.cancel()
        call.routeDeadline = null
        if (block == MicBlock.noSession) {
            mic.stop()
            return block
        }
        val round = call.group.active?.takeIf { block == null }
        val owner = service
        if (round != null && (owner == null || !owner.audioAvailable(call.admission.entry) || !routeAvailable())) {
            mic.stop()
            showError(if (owner != null && !routeAvailable()) "MICROPHONE_CONFIRM_INPUT" else "MICROPHONE_UNAVAILABLE")
            return if (owner == null) MicBlock.service else MicBlock.device
        }
        val granted = granted()
        if (granted) permissionDenied = false
        if (!mic.ready(round, foreground, granted)) {
            if (permissionDenied && mic.permission?.automatic == true) mic.stop()
            return when {
                mic.permission != null -> MicBlock.permissionPending
                !granted && !mic.wanted -> MicBlock.permission
                block != null -> block
                !foreground -> MicBlock.background
                else -> MicBlock.changed
            }
        }
        if (owner == null || !foreground && !owner.microphoneActive(call)) {
            if (mic.established) mutable.update { it.copy(micRetry = true) }
            mic.stop()
            return MicBlock.service
        }
        try {
            if (foreground) owner.promoteMicrophone(call)
            if (allowed(call) && round == call.group.active) {
                mic.captureRequested()
                return null
            }
        } catch (_: Exception) {
            mic.stop()
            showError("MICROPHONE_UNAVAILABLE")
            return MicBlock.service
        }
        mic.stop()
        return MicBlock.changed
    }

    // Only coalesce wakeups here. Every 64/75 samples the live controls again.
    private fun reportAudio(call: JoinRequest) {
        val status = call.group.localAudio()
        if (status != lastReport) {
            lastReport = status
            call.group.audioChanged()
        }
    }

    private fun updateMedia() {
        val call = request ?: return
        if (call.releasing) return
        try {
            val mic = call.microphone
            val block = prepareCapture(call)
            val capture = block == null
            val s = current
            // Until admission the only action is withdrawing the reservation.
            val on = capture && s.micOn
            mutable.value = s.copy(micRequested = s.admitted && mic.wanted, micOn = on, micRetry = s.micRetry && !mic.wanted,
                micChanging = capture && !on, permission = mic.permission, microphoneRevision = mic.revision)
            val group = call.group
            // Both cases have already passed the admission and formal session checks.
            val bridge = if (block == MicBlock.noRound || block == MicBlock.noPermit)
                mic.bridge(group.active, group.awaitingSwitch || group.waitingForPermit,
                    s.chatVisible && service?.microphoneActive(call) == true)
            else MicrophoneBridge.None
            media?.update(capture, s.held, s.systemMuted, s.volumes,
                keepTrack = bridge == MicrophoneBridge.Publication, routeChanging = s.routeChanging)
            reportAudio(call)
            if (!capture && bridge == MicrophoneBridge.None) service?.demoteMicrophone()
            logMic(call, MicAction.state, block, bridge)
            files?.update(s.maintenance)
        } catch (e: Exception) { fail(call, e.clientFailure("AUDIO_ENCRYPTION_FAILED")) }
    }

    fun entryForAction(id: String?): String? = request?.takeIf { !it.releasing && it.actionId == id }?.admission?.entry

    fun claim(owner: CallService, actionId: String?): JoinRequest? {
        val call = request ?: return null
        if (service != null || entryForAction(actionId) == null) return null
        service = owner
        return call
    }
    fun bind(job: Job) { work = job }

    suspend fun run(join: JoinRequest, audioMonitor: RoomAudioMonitor): Nothing {
        join.admitted.await()
        currentCoroutineContext().ensureActive()
        verify(join === request && !join.releasing)
        try {
            runMedia(join, audioMonitor)
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            val failure = if (e is TimeoutCancellationException) ClientFailure("MEDIA_CONNECT_FAILED")
                else e.clientFailure("MEDIA_CONNECT_FAILED").forMediaEntry(current.chatVisible)
            throw ChirpException(failure.code)
        }
    }

    private suspend fun runMedia(join: JoinRequest, audioMonitor: RoomAudioMonitor): Nothing {
        stage(CallStage.mediaConnectStarted)
        diagnostics.transport++
        val warning = checkNotNull(cues).warning
        val active = RoomMedia(context, join.group, join.scope, audio, audioMonitor, warning,
            fault = { code -> fail(join, ClientFailure(code).forMediaEntry(current.chatVisible)) },
            captureAllowed = { allowed(join) },
            // The recorder thread checks an existing input during a round change.
            deviceSafe = { protection.audioSafe },
            microphoneService = { service?.microphoneActive(join) == true },
            rebuilding = {
                if (request === join && !join.releasing && join.microphone.wanted) {
                    mutable.update { it.copy(micOn = false, micChanging = true) }
                    reportAudio(join)
                }
            },
            microphoneChanged = { on, error ->
                if (request === join && !join.releasing) {
                    if (on && allowed(join)) {
                        join.microphone.captured()
                        mutable.update { it.copy(micOn = true, micChanging = false) }
                        logMic(join, MicAction.captured)
                        reportAudio(join)
                    } else {
                        logMic(join, MicAction.stopped, bindingBlock(join))
                        join.microphone.stop()
                        if (error != null) showError(error)
                        else mutable.update { it.copy(micRetry = true) }
                        updateMedia()
                    }
                    stage(CallStage.microphoneChanged, error)
                }
            },
            speakers = { active ->
                if (request === join && !join.releasing && current.speaking != active) mutable.update { it.copy(speaking = active) }
            },
            audioReady = { if (!current.chatVisible) synchronize(join) },
            diagnostics = { sample, epoch -> receiveSample(join, sample, epoch) })
        media = active
        join.group.prepareCapture = active::prepareRotation
        try {
            if (warning.until != 0L) active.warningChanged(warning.until)
            withTimeout(30_000) { active.connect(lastDisconnectPlayback) }
            stage(CallStage.mediaConnected)
            synchronize(join)
            awaitCancellation()
        } finally {
            join.group.prepareCapture = null
            active.retire()
            if (media === active) media = null
            active.close()
        }
    }

    private fun receiveSample(call: JoinRequest, sample: ReceptionSample, epoch: Long) {
        if (request !== call || call.releasing || current.held ||
            !call.group.permitted || call.group.awaitingSwitch) return
        val now = SystemClock.elapsedRealtime()
        val received = call.reception.record(sample, call.group.active, now) ?: return
        if (!current.chatVisible && received.tracks.any { it.awaitingAudio && it.subscriptionFailed }) {
            fail(call, ClientFailure("MEDIA_CONNECT_FAILED"))
            return
        }
        mutable.update { it.copy(reception = received) }
        val remaining = call.group.lease?.let { (it - now).coerceAtLeast(0) }
        diagnostics.sample(current, audio.settings.preset, remaining, received.tracks, epoch)
        files?.update(current.maintenance)
        if (call.expireSample?.isActive == true) return
        call.expireSample = call.scope.launch {
            while (request === call && !call.releasing) {
                val latest = current.reception ?: return@launch
                val left = latest.at + ReceptionSample.LIFETIME - SystemClock.elapsedRealtime()
                if (left > 0) delay(left)
                if (call.reception.current(call.group.active, SystemClock.elapsedRealtime()) == null) {
                    mutable.update { it.copy(reception = null) }
                    files?.update(current.maintenance)
                    return@launch
                }
            }
        }
    }

    private fun exitChanged(exit: RoomWithdrawal) {
        if (history?.last !== exit) return
        mutable.update { state ->
            val departure = state.departure ?: return@update state
            state.copy(departure = departure.copy(status = exit.status),
                failure = state.failure?.takeUnless { it.code in setOf(
                    "ROOM_RELEASE_UNKNOWN", "RESERVATION_RELEASE_UNKNOWN", "LEAVE_FAILED") })
        }
    }

    private fun beginRelease(call: JoinRequest, unexpected: Boolean = false) {
        if (call.releasing) return
        call.group.observeEnd(if (call.forSwitch) EndSource.switching else EndSource.user, local = true)
        val end = checkNotNull(call.group.ending.cause)
        call.error = call.error?.withRoomInterruption(call.admitted.isCompleted, end)
        val visits = history?.takeIf { it.api === call.group.api }
        // Capture the last confirmed choice before stop() clears it. A pending
        // grant, takeover, route transition or silent recorder cannot opt in.
        val activeMic = current.mayResumeMic && call.microphone.established && call.microphone.wanted &&
            call.muteKnown && call.microphone.permission == null && granted() && protection.allows(call.microphone) &&
            media?.confirmedInputAtStop(end) == true && service?.microphoneActive(call) == true
        val entered = current.chatVisible
        val admitted = current.admitted
        val wanted = call.microphone.wanted
        val permission = granted()
        val recoverable = unexpected && !call.forSwitch && !current.maintenance && !current.held && protection.audioSafe &&
            (permission || !call.microphone.hadPermission) && call.group.allowsRejoin &&
            end.recoverableRoomLoss(call.error)
        visits?.stopped(call.room.id, entered, end.source, activeMic)
        logMic(call, MicAction.leaving)
        call.releasing = true
        call.microphone.stop()
        stage(CallStage.leaving)
        LogEvent.leave.record()
        mutable.value = current.leaving(Departure(call.error, ExitStatus.Confirming, visits?.mutedRoom))
        media?.retire()
        val takenOver = end.source == EndSource.systemAudio || call.error?.code == AUDIO_TAKEN_OVER
        if (takenOver) lastDisconnectPlayback?.cancel()
        cues?.finish(lifetime, work, announce = call.admitted.isCompleted && !takenOver,
            previousDisconnect = lastDisconnectPlayback)?.let { lastDisconnectPlayback = it }
        cues = null
        service?.retireNotification(call.admission.entry)
        files?.close()
        files = null
        chat?.clear()
        chat = null
        call.scope.cancel()
        val exit = RoomWithdrawal(call.group.api, call.admission, end, lifetime, SystemClock::elapsedRealtime,
            call.completed, ::exitChanged)
        visits?.last = exit
        call.release = exit.begin { probe -> call.group.withdraw(probe::receipt, probe::started) }
        call.visit?.stopped(exit, end, recoverable, entered, admitted, activeMic, wanted, inputGeneration, permission)
    }
    private fun fail(call: JoinRequest, error: ClientFailure) {
        if (request !== call || call.releasing) return
        call.group.observeEnd(when (error.code) {
            AUDIO_TAKEN_OVER -> EndSource.systemAudio
            "CALL_SERVICE_UNAVAILABLE" -> EndSource.service
            else -> EndSource.media
        }, error.code)
        call.error = error
        stop(call, unexpected = true)
    }

    fun leave() {
        request?.let { stop(it, unexpected = false) }
    }
    private fun stop(call: JoinRequest, unexpected: Boolean) {
        if (call.releasing) return
        beginRelease(call, unexpected)
        work?.cancel() ?: finish(call, null)
    }
    fun leaveEntry(id: String?) { if (id != null && admission?.entry == id) leave() }

    // Runs on the network callback as well as the actor. Only publish an immutable
    // observation to the exact login. Leave all UI and media work to the actor.
    fun observeSessionEnd(api: Gateway, end: EndObservation) {
        request?.group?.takeIf { it.api === api }?.ending?.observe(end)
    }

    fun endSession(api: Gateway, interrupted: Boolean = false): String? {
        if (presentationOwner !== api) return null
        reservation?.let(::forget)
        reservation = null
        request?.let { stop(it, unexpected = interrupted) }
        val muted = history?.mutedRoom
        history = null
        request?.takeIf { it.finished }?.let(::detach)
        // Do not project an old room, its release error or a pending return
        // into the next sign-in. The release itself must still complete.
        mutable.value = if (request == null) CallState() else CallState(phase = CallPhase.Leaving)
        return muted
    }

    fun restoreMute(api: Gateway, device: DeviceRef, muted: String?) {
        if (muted != null && history == null) history = RoomHistory(api, device, muted)
    }

    suspend fun leaveAndWait(expected: Admission? = null): Boolean {
        val call = request
        if (expected != null) verify(call?.admission == expected && !call.releasing, "GROUP_STATE_CHANGED")
        if (call == null) return true
        if (expected != null) call.forSwitch = true
        leave()
        return call.completed.await()
    }
    // Called only after the service has retired its media, recorder and notification.
    private fun detach(join: JoinRequest) {
        if (request !== join) return
        request = null
        service = null
        work = null
        audio.resumeSettingsIfIdle()
    }

    fun finish(join: JoinRequest, error: ClientFailure?) {
        if (request !== join || join.finished) return
        join.finished = true
        if (!join.releasing) {
            join.group.observeEnd(if (error?.code == AUDIO_TAKEN_OVER) EndSource.systemAudio else EndSource.service, error?.code)
            join.error = error
        }
        beginRelease(join, unexpected = error != null)
        if (presentationOwner !== join.group.api) {
            detach(join)
            mutable.value = CallState()
        }
        lifetime.launch {
            val receipt = checkNotNull(join.release).await()
            val failure = when {
                join.error != null -> join.error
                receipt.isSuccess -> null
                join.forSwitch -> ClientFailure("LEAVE_FAILED")
                !join.admitted.isCompleted -> ClientFailure("RESERVATION_RELEASE_UNKNOWN")
                else -> ClientFailure("ROOM_RELEASE_UNKNOWN")
            }
            if (request === join) {
                if (join.group.ending.cause?.epoch?.current == true)
                    stage(if (failure == null) CallStage.cleanedUp else CallStage.failed, failure?.code)
                val leaving = current
                detach(join)
                mutable.value = CallState(
                    failure = failure?.copy(leftRoom = join.previous?.room?.takeIf { leaving.leftRoom != null }),
                    leftRoom = leaving.leftRoom, departure = leaving.departure)
            }
            // Completion is the exact withdrawal barrier, independent of the reason for stopping.
            join.completed.complete(receipt.isSuccess)
        }
    }

    fun showError(code: String) { mutable.update { it.copy(failure = ClientFailure(code)) } }
    fun clearError() { mutable.update { it.copy(failure = null) } }
    fun dismissDeparture(exit: Departure) {
        mutable.update { if (it.departure === exit && exit.mutedRoom == null) it.copy(departure = null) else it }
    }

    fun foreground(value: Boolean, stopped: Boolean = false) {
        foreground = value
        if (value) updateMedia() else backgroundMicrophones(stopped)
    }

    private fun backgroundMicrophones(stopped: Boolean) {
        inputGeneration++
        pending?.background(stopped)
        request?.let { call ->
            val wanted = call.microphone.wanted
            call.microphone.background(stopped)
            if (wanted && !call.microphone.wanted) logMic(call, MicAction.backgroundStop, MicBlock.background)
        }
        updateMedia()
    }

    private fun protect(source: MicProtection) {
        if (source != MicProtection.initialHandsetInputs && source != MicProtection.initialHandsetEndpoints)
            inputGeneration++
        if (source == MicProtection.systemMode || source == MicProtection.managerMute)
            lastAudioInterruption = inputGeneration
        pending?.let { mic ->
            val keep = mic.acceptsRefresh(source)
            diagnostics.pending(mic, foreground, if (keep) MicAction.initialRefresh else MicAction.protectedInput, source)
            if (!keep) mic.revoke(source)
        }
        val call = request?.takeUnless { it.releasing } ?: return
        if (call.microphone.acceptsRefresh(source)) {
            diagnostics.microphone(call, current, foreground, service?.microphoneActive(call) == true,
                MicAction.initialRefresh, source = source)
            if (source == MicProtection.initialHandsetInputs) updateMedia()
            return
        }
        val wasWanted = call.microphone.wanted
        diagnostics.microphone(call, current, foreground, service?.microphoneActive(call) == true,
            MicAction.protectedInput, source = source)
        call.microphone.revoke(source)
        updateMedia()
        if (wasWanted && call.microphone.confirmInput) showError("MICROPHONE_CONFIRM_INPUT")
    }

    fun mute(entry: String) {
        val call = request ?: return
        if (entry != current.entryID || call.releasing || !current.wantsMic) return
        logMic(call, if (current.micOn) MicAction.mute else MicAction.cancel)
        call.microphone.stop()
        updateMedia()
        stage(CallStage.microphoneChanged)
    }

    fun openMicrophone(entry: String, revision: Long) {
        val call = request ?: return
        val s = current
        val block = when {
            entry != s.entryID || call.releasing -> MicBlock.wrongCall
            !foreground -> MicBlock.background
            revision != call.microphone.revision -> MicBlock.staleButton
            else -> s.openBlock(revision) ?: if (audio.state.value.changingPreset) MicBlock.changingPreset else bindingBlock(call)
        }
        if (block != null || !call.microphone.manual(revision)) {
            logMic(call, MicAction.rejected, block ?: MicBlock.noSession)
            // Never replay a rejected gesture against a different round. Repair a
            // stale button and let the user explicitly retry in the same room.
            if (block != MicBlock.wrongCall && !s.wantsMic) {
                mutable.update { it.copy(microphoneRevision = call.microphone.revision, micRetry = true) }
            }
            return
        }
        logMic(call, MicAction.open)
        stage(CallStage.microphoneRequested)
        updateMedia()
    }

    fun mayAsk(ticket: CallMicrophone.Permission): Boolean {
        val call = request ?: return false
        return foreground && protection.allows(call.microphone) && call.microphone.permission === ticket &&
            call.group.active == ticket.round && bound(call) && routeAvailable()
    }

    fun permissionResult(ticket: CallMicrophone.Permission, result: MicrophoneAccess) {
        val call = request ?: return
        if (call.releasing || call.microphone.permission !== ticket) return
        if (result == MicrophoneAccess.Denied || result == MicrophoneAccess.Settings) permissionDenied = true
        val accepted = result == MicrophoneAccess.Granted && mayAsk(ticket) && granted()
        logMic(call, MicAction.permissionResult, if (accepted) null else MicBlock.permission)
        call.microphone.result(ticket, accepted)
        updateMedia()
        if (!ticket.automatic && result == MicrophoneAccess.Settings) showError("MICROPHONE_PERMISSION")
    }

    fun setSystemMute(call: JoinRequest, value: Boolean) {
        if (request !== call || call.releasing) return
        call.muteKnown = true
        if (value) {
            logMic(call, MicAction.systemMute)
            pending?.stop()
            call.microphone.stop()
        }
        mutable.update { it.withSystemMute(value) }
        updateMedia()
        stage(CallStage.microphoneChanged)
    }
    fun captureSilenced(call: JoinRequest) {
        if (request !== call || call.releasing) return
        logMic(call, MicAction.silenced)
        pending?.stop()
        call.microphone.stop()
        val next = current.captureSilenced()
        // A late callback invalidates queued gestures even after a mute. Publish
        // the new revision immediately so the next tap can use it.
        val changed = next !== current
        mutable.value = next
        // Close the native transmit gate before releasing microphone foreground
        // status. Playback continues unless the system also interrupts it.
        updateMedia()
        if (changed) stage(CallStage.microphoneChanged, CAPTURE_SILENCED)
    }
    fun audioTakenOver(call: JoinRequest) {
        if (request !== call || call.releasing) return
        pending?.stop()
        stage(CallStage.audioInterrupted, AUDIO_TAKEN_OVER)
        fail(call, ClientFailure(AUDIO_TAKEN_OVER))
    }
    fun interruptAudio(call: JoinRequest) {
        if (request !== call || call.releasing || current.held && !current.resumingAudio) return
        logMic(call, MicAction.interrupted)
        call.resumeAudio?.cancel()
        call.resumeAudio = null
        pending?.stop()
        call.microphone.stop()
        mutable.update { it.interrupted() }
        synchronize(call)
        stage(CallStage.audioInterrupted)
    }
    fun resume() {
        val call = request ?: return
        val owner = service ?: return
        if (!current.held || call.releasing || current.resumingAudio) return
        mutable.update { it.copy(resumingAudio = true) }
        val entry = call.admission.entry
        val job = call.scope.launch(start = CoroutineStart.LAZY) {
            val accepted = try {
                withTimeoutOrNull(6_000) {
                    if (!owner.audioAvailable(entry)) return@withTimeoutOrNull false
                    media?.restoreOutput()
                    owner.audioAvailable(entry)
                } == true
            } catch (e: Exception) {
                ensureActive()
                false
            }
            ensureActive()
            if (request !== call || call.releasing || owner !== service) return@launch
            mutable.update { it.copy(held = !accepted, resumingAudio = false) }
            if (!accepted) return@launch showError("AUDIO_RESUME_DECLINED")
            // Re-read the current roster, lease and round after the system await.
            synchronize(call)
            stage(CallStage.audioResumed)
        }
        call.resumeAudio = job
        job.start()
    }
    fun setVolume(owner: String?, author: RoomAuthor, value: Float) {
        if (!current.currentRemote(owner, author) || group?.activeMembers?.any { it.entry == author.entry } != true) return
        mutable.update { it.withMemberVolume(author.entry, value) }
        updateMedia()
        stage(CallStage.memberVolumeChanged)
    }
    fun route(endpoint: CallEndpointCompat, quickFrom: CallEndpointCompat? = null) {
        val state = current
        if (!state.canChangeOutput(audio.state.value.changingPreset)) return
        val observed = audio.currentCallOutput()
        val destination = state.resolveOutput(endpoint, quickFrom, observed) ?: return
        val handsetSwitch = state.endpoint?.builtInOutput == true && destination.builtInOutput &&
            observed?.builtInOutput == true
        if (!handsetSwitch) protect(MicProtection.manualOutput)
        request?.initialOutputPending = false
        service?.route(destination)
    }
    fun outputChanged(call: JoinRequest, previous: AudioDevice?, output: AudioDevice?) {
        if (request !== call || call.releasing) return
        // AudioManager can report the switch after Telecom has already completed it.
        if (previous != null && !output.sameCaptureRouteAs(previous)) protect(MicProtection.actualOutput)
        else if (call.microphone.awaitingInitialRoute) updateMedia()
        if (!current.routeChanging) cues?.routeChanged()
    }
    fun routeFailed(entry: String) {
        if (current.entryID != entry || group == null) return
        // Keep an established input if the original route is still usable, but
        // never let failure of the initial route start a pending microphone.
        val mic = request?.microphone ?: return
        if (mic.wanted && !mic.established) protect(MicProtection.failedRoute)
        else showError("AUDIO_ROUTE_UNAVAILABLE")
    }
    private fun applyInitialOutput() {
        val call = request?.takeIf { it.initialOutputPending && !it.releasing } ?: return
        val selected = current.endpoint ?: return
        val available = current.endpoints
        if (current.resolveOutput(selected, null) == null) return
        call.initialOutputPending = false
        if (!current.canChangeOutput(audio.state.value.changingPreset)) return
        val type = audio.state.value.initialEndpoint(selected.type, available.map { it.type }) ?: return
        if (current.reportedEndpoint(audio.currentCallOutput()) == null) return
        available.singleOrNull { it.type == type }?.let { service?.route(it) }
    }
    fun setEndpoints(call: JoinRequest, values: List<CallEndpointCompat>) {
        if (request !== call || call.releasing) return
        val previous = current.endpoint
        if (!call.initialOutputPending && previous != null &&
            values.singleOrNull { it.identifier == previous.identifier }?.type != previous.type) {
            val handset = previous.builtInOutput && values.isNotEmpty() && values.all { it.builtInOutput } &&
                current.endpoints.all { it.builtInOutput } && audio.state.value.actualOutput?.builtInOutput == true &&
                values.distinctBy { it.identifier }.size == values.size
            protect(if (handset && call.microphone.awaitingInitialRoute) MicProtection.initialHandsetEndpoints
                else MicProtection.endpointList)
        }
        mutable.update { it.copy(endpoints = values) }
        logMic(call, MicAction.endpoints)
        applyInitialOutput()
        updateMedia()
    }
    fun setEndpoint(call: JoinRequest, value: CallEndpointCompat) {
        if (request !== call || call.releasing) return
        val previous = current.endpoint
        if (previous != null && (previous.identifier != value.identifier || previous.type != value.type)) {
            if (!previous.builtInOutput || !value.builtInOutput) protect(MicProtection.currentEndpoint)
            cues?.routeChanged()
        }
        mutable.update { it.copy(endpoint = value) }
        logMic(call, MicAction.endpoint)
        applyInitialOutput()
        updateMedia()
        stage(CallStage.audioRouteChanged)
    }
    fun setRouteChanging(entryID: String, changing: Boolean) {
        if (current.entryID == entryID && group != null) {
            if (changing) cues?.routeChanged()
            mutable.update { it.copy(routeChanging = changing) }
            updateMedia()
        }
    }
    fun retryReception(owner: String?, members: List<RoomAuthor>) {
        val call = request ?: return
        val g = group ?: return
        if (!g.permitted || call.reception.current(g.active, SystemClock.elapsedRealtime()) == null) return
        val targets = current.delayedAudio.filterTo(mutableSetOf()) { id ->
            members.any { it.entry == id && current.currentRemote(owner, it) } && g.activeMembers.any { it.entry == id }
        }
        if (targets.isEmpty()) return
        call.reception.retrying(targets)
        mutable.update { it.copy(reception = call.reception.current(g.active, SystemClock.elapsedRealtime())) }
        stage(CallStage.decryptionRecovery)
        try { targets.forEach { media?.retryReception(it) } }
        catch (e: Exception) { fail(call, e.clientFailure("AUDIO_ENCRYPTION_FAILED")) }
    }
    fun invitations(call: CallState, choices: List<VerificationChoice>) {
        val g = group ?: return
        if (call.entryID != g.place.entry) return
        cues?.invitations(choices.mapNotNullTo(mutableSetOf()) { choice ->
            choice.invitation?.takeIf { choice.target.matches(it) &&
                g.verificationState(choice.target) == VerificationState.Ready }?.id
        })
    }

    fun setRoomInfo(rooms: List<LobbyRoom>, maintenance: Boolean) {
        val g = group ?: return
        // A profile refresh may have no matching group event.
        val roster = g.roster()
        val views = g.views(roster)
        mutable.update { s -> s.copy(room = rooms.firstOrNull { it.id == s.room?.id } ?: s.room, maintenance = maintenance,
            members = views, audience = roster?.audience).reconcileSelection() }
        files?.update(maintenance)
    }
    fun edit(entry: String, text: String) {
        if (entry == current.entryID && current.chatVisible) chat?.edit(text, current.audience)
    }
    fun restore(id: String) { chat?.restore(id) }
    fun markRead(last: String) { chat?.markRead(last) }
    fun sendDraft(entry: String, to: RoomAudience, text: String, reviewed: Boolean = false) {
        val call = request ?: return
        val transcript = chat ?: return
        if (entry != call.admission.entry || !current.canSendChat || !call.group.permitted || text != current.chat.draft) return
        if (to != current.audience || current.chat.draftFor != to && !reviewed)
            return showError("RECIPIENTS_CHANGED")
        val message = try { transcript.start(to, reviewed) }
        catch (e: ChirpException) { return showError(e.code) }
        call.scope.launch {
            var sent = false
            try {
                message.text.utf8().using { bytes -> LogEvent.sendMessage.measure { call.group.send(to, bytes) } }
                sent = true
            } catch (e: Exception) {
                ensureActive()
                showError(e.clientFailure("CHAT_FAILED").code)
            } finally { transcript.finish(message, sent) }
        }
    }
    fun selectFiles(entry: String?, audience: RoomAudience?, revision: Long): AttachmentSelection {
        verify(entry == current.entryID && audience == current.audience && revision == current.cacheRevision,
            "RECIPIENTS_CHANGED")
        verify(current.canSelectFile, "CHAT_NOT_READY")
        val choice = files?.selection() ?: invalid("CHAT_NOT_READY")
        verify(choice.audience == audience, "RECIPIENTS_CHANGED")
        mutable.update { it.copy(selecting = choice, selectedFiles = emptyList()) }
        return choice
    }
    private inline fun transfer(action: (RoomAttachments) -> Unit) {
        try { action(files ?: invalid("ATTACHMENT_CLEARED")) }
        catch (e: Exception) { showError(e.clientFailure("ATTACHMENT_FAILED").code) }
    }
    fun discardSelection(id: String, error: String? = null) { mutable.update { it.discardSelection(id, error) } }
    fun picked(id: String?, uris: List<Uri>) { mutable.update { it.picked(id, uris, group?.audience) } }
    fun sendFiles(selection: AttachmentSelection, reviewed: List<SelectedDocument>) {
        // The picker can be cancelled or replaced while the provider reads metadata.
        if (current.selecting != selection) return
        transfer {
            val uris = current.selectedFiles
            verify(uris.isNotEmpty() && reviewed.map { it.uri } == uris, "RECIPIENTS_CHANGED")
            verify(current.canSendFile, "CHAT_NOT_READY")
            verify(current.files.canFit(reviewed.map { doc -> doc.size }), "ATTACHMENT_CACHE_FULL")
            it.send(reviewed.map(context.contentResolver::attachment), selection)
        }
        discardSelection(selection.id)
    }
    private inline fun transfer(row: TransferState, action: (RoomAttachments, String) -> Unit) {
        val id = row.info.id
        if (current.files.items[id]?.info !== row.info) return
        transfer { action(it, id) }
    }
    fun cancelUpload(row: TransferState) = transfer(row) { files, id -> files.cancelUpload(id) }
    fun cancelPreparation(panel: FilePanel) {
        if (current.files === panel) transfer { it.cancelPreparation() }
    }
    fun pause(row: TransferState) = transfer(row) { files, id -> files.pause(id) }
    fun retry(row: TransferState) = transfer(row) { files, id ->
        verify(current.canQueueTransfer && (current.dataReady || current.files.items[id]?.pendingReceipt == false), "CHAT_NOT_READY")
        files.retry(id)
    }
    suspend fun inspectDelivery(info: AttachmentInfo) { files?.inspectDelivery(info) }
    suspend fun ensureDownloaded(info: AttachmentInfo): Boolean {
        if (!current.canQueueTransfer) return false
        val holder = files ?: return false
        return try {
            holder.ensureDownloaded(info) && files === holder && current.dataReady && group?.permitted == true &&
                current.files.items[info.id]?.let { it.info == info && it.cached } == true
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            if (files === holder) showError(e.clientFailure("ATTACHMENT_TRANSFER_FAILED").code)
            false
        }
    }
    suspend fun image(info: AttachmentInfo, thumbnail: Boolean): Bitmap {
        val holder = files ?: invalid("ATTACHMENT_CLEARED")
        return if (thumbnail) holder.image(info, true)
        else LogEvent.previewAttachment.measure { holder.image(info, false) }
    }
    fun prepareExport(info: AttachmentInfo) {
        if (current.canExport) files?.clearSavedCopyNotice(info)
    }
    fun beginExport(info: AttachmentInfo): String {
        verify(current.canExport, "ATTACHMENT_CLEARED")
        val target = DocumentExport(info)
        (files ?: invalid("ATTACHMENT_CLEARED")).beginExport(info, target.id)
        mutable.update { it.copy(exportTarget = target) }
        return target.id
    }
    fun export(id: String?, destination: Uri?, saved: () -> Unit) {
        val target = current.exportTarget?.takeIf { it.id == id } ?: return
        val holder = files ?: return
        val call = request ?: return
        mutable.update { it.copy(exportTarget = null, exportingName = if (destination == null) null else target.info.displayName) }
        if (destination == null) {
            holder.finishExport(target.info, target.id, succeeded = false)
            return
        }
        call.scope.launch {
            var succeeded = false
            try {
                LogEvent.exportAttachment.measure { holder.export(context.contentResolver, target.info, destination) }
                ensureActive()
                succeeded = true
            } catch (e: CancellationException) {
                // The attachment lease can be retired while the call itself continues.
                throw e
            } catch (e: Exception) {
                ensureActive()
                if (files === holder) showError(e.clientFailure("ATTACHMENT_CACHE_FAILED").code)
            } finally {
                if (files === holder) {
                    val completed = holder.finishExport(target.info, target.id, succeeded)
                    mutable.update { it.copy(exportingName = null) }
                    if (completed) saved()
                }
            }
        }
    }
    suspend fun clearCache() = LogEvent.clearAttachmentCache.measure {
        val call = request
        val transcript = chat
        if (call == null || transcript == null) {
            return@measure cache.clearIdle()
        }
        files?.release(cancelTransfers = true)
        mutable.update { it.copy(files = FilePanel(), selecting = null, selectedFiles = emptyList(),
            exportTarget = null, exportingName = null, cacheRevision = it.cacheRevision + 1) }
        files = attachments(call, transcript)
        files?.update(current.maintenance)
        cache.clearIdle()
    }
}
