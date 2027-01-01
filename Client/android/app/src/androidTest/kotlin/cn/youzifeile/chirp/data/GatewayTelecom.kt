package cn.youzifeile.chirp.data

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.core.telecom.CallEndpointCompat
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.media.Admission
import cn.youzifeile.chirp.media.CALL_CHANNEL
import cn.youzifeile.chirp.media.CALL_NOTICE
import cn.youzifeile.chirp.media.CallPhase
import cn.youzifeile.chirp.media.CallMicrophone
import cn.youzifeile.chirp.media.MicrophoneAccess
import cn.youzifeile.chirp.media.CallState
import cn.youzifeile.chirp.media.CueResult
import cn.youzifeile.chirp.media.ExitStatus
import cn.youzifeile.chirp.media.ReleasedPlace
import cn.youzifeile.chirp.media.RoomTrust
import cn.youzifeile.chirp.media.leaveRoom
import cn.youzifeile.chirp.media.preflight
import cn.youzifeile.chirp.media.requireNoCapturePermission
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Test

/** Self-managed calls to the loopback room only. Never open the dialer or grant recording permission. */
internal suspend fun verifyGatewayTelecom(
    context: Context, user: GatewayIntegrationTest.User, report: (String) -> Unit,
) = withTimeout(80_000) {
    val app = context.applicationContext as ChirpApplication
    val calls = app.calls
    val notifications = app.getSystemService(NotificationManager::class.java)
    val main = Dispatchers.Main.immediate
    requireNoCapturePermission(context)
    check(calls.state.value.phase == CallPhase.Idle)

    fun notice(): Notification? = notifications.activeNotifications
        .singleOrNull { it.id == CALL_NOTICE && it.notification.channelId == CALL_CHANNEL }?.notification

    suspend fun join(first: Boolean = false): CallState = withContext(main) {
        val trust = user.trust()
        val room = user.api.lobby(user.device.account).rooms.single { it.id == "friends" }
        check(room.occupied == 0 && !room.hasPlace)
        val mic = CallMicrophone(user.api, room.id).also(calls::expect)
        checkNotNull(calls.join(user.api, user.device, user.api.preflight(room.id, ""), { room }, mic, { trust }))
        val ready = withTimeoutOrNull(20_000) {
            calls.state.first {
                it.entryID == null || it.failure != null ||
                    it.live && !it.routeChanging && it.endpoint != null && it.endpoints.isNotEmpty() &&
                    (if (first) it.permission != null else !it.wantsMic)
            }
        } ?: calls.state.value
        if (first) {
            val ticket = checkNotNull(ready.permission) {
                "Telecom ticket missing (live=${ready.live}, wanted=${ready.wantsMic}, " +
                    "held=${ready.held}, muted=${ready.systemMuted}, routes=${ready.endpoints.size}, " +
                    "changing=${ready.routeChanging}, unavailable=${ready.failure?.code == "MICROPHONE_UNAVAILABLE"})"
            }
            check(ticket.automatic && calls.mayAsk(ticket) && !ready.micOn)
            calls.permissionResult(ticket, MicrophoneAccess.Denied)
            calls.permissionResult(ticket, MicrophoneAccess.Granted)
        }
        val state = calls.state.value
        val service = calls.javaClass.getDeclaredField("service").apply { isAccessible = true }.get(calls) as android.app.Service
        check(service.foregroundServiceType == android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL)
        check(state.permission == null)
        check(state.live && state.chatVisible && state.failure == null && !state.wantsMic) {
            "Call did not start: ${state.phase} / ${state.failure?.code}, held=${state.held}, " +
                "chat=${state.chatVisible}, media=${state.connectingMedia}, delayed=${state.audioStartDelayed}"
        }
        val selected = state.endpoint
        check(selected != null && state.resolveOutput(selected, null) != null && !state.routeChanging) {
            "Missing system output: current=${state.endpoint?.type}, " +
                "routes=${state.endpoints.map { it.type }}, changing=${state.routeChanging}, " +
                "matches=${state.endpoints.count { it.identifier == state.endpoint?.identifier }}"
        }
        requireNoCapturePermission(context)
        state
    }

    suspend fun toggle(from: CallState): CallState = withContext(main) {
        val target = checkNotNull(from.alternateBuiltInOutput())
        calls.route(target, checkNotNull(from.endpoint))
        val changed = withTimeout(8_000) {
            calls.state.first { !it.routeChanging }
        }
        check(changed.endpoint?.identifier == target.identifier && changed.live && !changed.wantsMic &&
            changed.failure == null && from.live && changed.entryID == from.entryID)
        changed
    }

    suspend fun hangupAction(status: Int = R.string.microphone_off): PendingIntent {
        fun matches() = notice()?.extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString() == app.getString(status)
        withTimeoutOrNull(5_000) { while (!matches()) delay(40) }
        val call = checkNotNull(notice()) { "Missing active call notification" }
        check(matches()) { "Stale call notification" }
        check(call.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() == app.getString(R.string.call_notice_title))
        check(call.category == Notification.CATEGORY_CALL)
        check(call.extras.getInt(Notification.EXTRA_CALL_TYPE) == Notification.CallStyle.CALL_TYPE_ONGOING)
        check(call.visibility == Notification.VISIBILITY_PRIVATE)
        check(call.flags and Notification.FLAG_FOREGROUND_SERVICE != 0 && call.flags and Notification.FLAG_ONGOING_EVENT != 0)
        check(call.contentIntent.isImmutable && call.contentIntent.isActivity)
        val action = call.actions.single().actionIntent
        check(action.isImmutable && action.isService && action.creatorPackage == context.packageName)
        return action
    }

    suspend fun leave(action: PendingIntent) {
        val (admission, previous) = withContext(main) { checkNotNull(calls.admission) to calls.lastDisconnectPlayback }
        action.send()
        val result = withTimeout(12_000) { calls.state.first { it.entryID == null } }
        check(result.phase == CallPhase.Idle && result.failure == null)
        withContext(main) { check(checkNotNull(calls.lastDisconnectPlayback) !== previous) }
        withTimeout(5_000) { while (notice() != null) delay(40) }
        check(user.api.leaveRoom(admission) == ReleasedPlace.absent)
        requireNoCapturePermission(context)
    }

    ActivityScenario.launch(ComponentActivity::class.java).use { host ->
        var failed: Throwable? = null
        try {
            withContext(main) { calls.foreground(true) }
            val first = join(first = true)
            val previous = hangupAction()
            if (first.endpoints.size == 1) {
                // Stock AVDs can expose only the speaker. Never fabricate a receiver route.
                val speaker = first.endpoints.single()
                check(speaker.type == CallEndpointCompat.TYPE_SPEAKER && first.alternateBuiltInOutput() == null)
                withContext(main) {
                    calls.route(speaker, speaker)
                    val unchanged = calls.state.value
                    check(!unchanged.routeChanging && unchanged.live && unchanged.endpoint == first.endpoint && !unchanged.wantsMic)
                }
                report("telecom-routes speaker-only")
            } else {
                val changed = toggle(first)
                val back = toggle(calls.state.value)
                check(back.live && back.endpoint?.identifier == first.endpoint?.identifier &&
                    changed.endpoint?.identifier != back.endpoint?.identifier)
                report("telecom-routes switched")
            }
            check(hangupAction() == previous)
            host.moveToState(Lifecycle.State.CREATED)
            try {
                check(hangupAction() == previous)
                leave(previous)
                withContext(main) { check(checkNotNull(calls.lastDisconnectPlayback).await() == CueResult.Started) }
            } finally { host.moveToState(Lifecycle.State.RESUMED) }
            var last = first
            var oldAction = previous
            // Include consecutive foreground transitions in addition to the background hangup.
            repeat(3) {
                val next = join()
                val current = hangupAction()
                check(next.entryID != last.entryID && current != oldAction)
                // A delayed action for the previous admission cannot end the new call.
                oldAction.send()
                delay(500)
                check(calls.state.value.entryID == next.entryID && calls.state.value.live)
                check(hangupAction() == current)
                leave(current)
                last = next
                oldAction = current
            }
            report("telecom-rejoin")
            withContext(main) {
                // Remove this disposable account's own live entry at the gateway.
                // No local hangup, membership chimes or microphone permission.
                val saved = app.settings.membershipSounds.first()
                try {
                    app.settings.saveMembershipSounds(false)
                    calls.membershipSounds.first { !it }
                    join()
                    val place = checkNotNull(calls.admission)
                    val previousPlayback = calls.lastDisconnectPlayback
                    val admin = checkNotNull(user.session.administration)
                    admin.confirm(admin.prepare(AdminAction.Kick(place.room, place.entry)))
                    withTimeout(12_000) { calls.state.first { it.phase == CallPhase.Idle } }
                    val playback = checkNotNull(calls.lastDisconnectPlayback)
                    check(playback !== previousPlayback && playback.await() == CueResult.Started)
                    requireNoCapturePermission(app)
                    calls.clearError()
                } finally {
                    app.settings.saveMembershipSounds(saved)
                }
                for (action in ReleaseAction.entries) verifyWithdrawal(app, user, action, report)
            }
            report("telecom-release")
        } catch (e: Throwable) {
            failed = e
            throw e
        } finally {
            // An intentionally dropped receipt can also fail cleanup. Keep the
            // assertion that actually stopped the scenario as the primary error.
            try {
                withContext(NonCancellable + main) {
                    calls.foreground(false, stopped = true)
                    try { check(calls.leaveAndWait()) }
                    finally { calls.endSession(user.api) }
                }
            } catch (cleanup: Throwable) {
                failed?.addSuppressed(cleanup) ?: throw cleanup
            }
        }
    }
}

private enum class ReleaseAction { Switch, LostReply, CancelSwitch, CancelRequest, Leave, SignOut, StreamLost, StreamThenSignal }

/** The loopback gateway actually receives the release. Delay its reply until
 * the old UI has either kept waiting, cancelled, or discarded the session. */
private suspend fun verifyWithdrawal(
    app: ChirpApplication, user: GatewayIntegrationTest.User, action: ReleaseAction, report: (String) -> Unit,
) = withTimeout(16_000) {
        val sent = CompletableDeferred<Unit>()
        val deliver = CompletableDeferred<Unit>()
        val drop = CompletableDeferred<Unit>()
        val signalDrop = CompletableDeferred<Unit>()
        val interrupted = action == ReleaseAction.StreamLost || action == ReleaseAction.StreamThenSignal
        var releases = 0
        var reserves = 0
        var expected: Admission? = null
        val connection = object : Gateway by user.api {
            override suspend fun events(path: String, body: Fields, receive: suspend (Fields) -> Unit): Nothing {
                if (path != "/room/events" || !interrupted || reserves != 1)
                    user.api.events(path, body, receive)
                coroutineScope {
                    launch {
                        drop.await()
                        val loss = IOException("Test room stream interruption")
                        // This injected exception originates outside the HTTP reader.
                        // Deliver the same observation that a failed reader would
                        // publish before cancellation can close a sibling stream.
                        checkNotNull(coroutineContext[StreamFailure]).observed(loss)
                        if (action == ReleaseAction.StreamThenSignal) {
                            signalDrop.complete(Unit)
                            sent.await() // force the signal callback to reach the actor first
                        }
                        throw loss
                    }
                    user.api.events(path, body, receive)
                }
            }
            override suspend fun signal(room: String, entry: String, offer: ByteArray?,
                                        outgoing: ReceiveChannel<ByteArray>, receive: (ByteArray) -> Unit) {
                if (action != ReleaseAction.StreamThenSignal || reserves != 1)
                    return user.api.signal(room, entry, offer, outgoing, receive)
                coroutineScope {
                    launch {
                        signalDrop.await()
                        throw IOException("Test signal interruption")
                    }
                    user.api.signal(room, entry, offer, outgoing, receive)
                }
            }
            override suspend fun post(path: String, body: Fields): Any? {
                if (path == "/room/reserve") reserves++
                val reply = user.api.post(path, body)
                if (path == "/room/leave") {
                    check(body == expected?.fields)
                    releases++
                    sent.complete(Unit)
                    deliver.await()
                    if (action != ReleaseAction.Switch && releases <= 2) throw IOException("Test loss of leave acknowledgement")
                }
                return reply
            }
        }
        val calls = app.calls
        val trust = user.trust()
        val room = user.api.lobby(user.device.account).rooms.single { it.id == "friends" }
        try {
            val mic = CallMicrophone(connection, room.id).also(calls::expect)
            val current = checkNotNull(calls.join(connection, user.device, connection.preflight(room.id, ""), { room }, mic, { trust }))
            expected = current
            if (action != ReleaseAction.CancelRequest) {
                val active = calls.state.first { it.live || it.entryID != current.entry }
                check(active.live && active.entryID == current.entry)
                val wrong = current.copy(entry = if (current.entry.startsWith("00")) "ff".repeat(32) else "00".repeat(32))
                val stale = runCatching { calls.leaveAndWait(wrong) }.exceptionOrNull()
                check(stale is ChirpException && stale.code == "GROUP_STATE_CHANGED" && calls.state.value.live)
            }
            val switching = action in setOf(ReleaseAction.Switch, ReleaseAction.LostReply, ReleaseAction.CancelSwitch)
            val owner = calls.group
            val previousPlayback = calls.lastDisconnectPlayback
            val leaving = if (interrupted) async(start = CoroutineStart.UNDISPATCHED) {
                calls.state.first { it.phase == CallPhase.Leaving && it.departure != null }
                SystemClock.elapsedRealtime()
            } else null
            val trigger = SystemClock.elapsedRealtime()
            val waiting = async(start = CoroutineStart.UNDISPATCHED) {
                if (interrupted) {
                    drop.complete(Unit)
                    sent.await()
                }
                calls.leaveAndWait(current.takeIf { switching })
            }
            sent.await()
            check(!waiting.isCompleted && calls.state.value.phase == CallPhase.Leaving && calls.group == null)
            val stopped = calls.state.value
            check(stopped.departure?.status == ExitStatus.Confirming && !stopped.wantsMic && !stopped.dataReady)
            check(!stopped.canSendChat && !stopped.canSelectFile && stopped.members.isEmpty())
            val playback = calls.lastDisconnectPlayback
            if (action == ReleaseAction.CancelRequest) check(playback === previousPlayback)
            else check(playback != null && playback !== previousPlayback)
            // The local prompt must drain even while the gateway withholds the leave receipt.
            if (action == ReleaseAction.Leave) {
                check(withTimeout(5_000) { checkNotNull(playback).await() } == CueResult.Started)
                requireNoCapturePermission(app)
            }
            if (interrupted) {
                check(stopped.departure.reason?.code == "ROOM_CONNECTION_LOST") {
                    val first = owner?.ending?.cause
                    "Room interruption source=${first?.source} first=${first?.code} shown=${stopped.departure.reason?.code}"
                }
                check(stopped.departure.mutedRoom == room.id)
            }
            val reuse = if (action == ReleaseAction.Leave) async(start = CoroutineStart.UNDISPATCHED) {
                calls.confirmExit(connection, user.device)
            } else null
            check(releases == 1 && reserves == 1)
            val notifications = app.getSystemService(NotificationManager::class.java)
            withTimeout(3_000) {
                while (notifications.activeNotifications.any { it.id == CALL_NOTICE }) delay(40)
            }
            if (action == ReleaseAction.CancelSwitch) waiting.cancel()
            if (action == ReleaseAction.SignOut) calls.endSession(connection)
            deliver.complete(Unit)
            if (action != ReleaseAction.CancelSwitch) check(waiting.await() == (action == ReleaseAction.Switch))
            val result = calls.state.first { it.phase == CallPhase.Idle }
            check(calls.lastDisconnectPlayback === playback)
            when (action) {
                ReleaseAction.Switch -> check(result.failure == null)
                ReleaseAction.LostReply, ReleaseAction.CancelSwitch -> check(result.failure?.code == "LEAVE_FAILED")
                ReleaseAction.CancelRequest -> check(result.failure?.code == "RESERVATION_RELEASE_UNKNOWN")
                ReleaseAction.Leave -> check(result.failure?.code == "ROOM_RELEASE_UNKNOWN")
                ReleaseAction.SignOut -> check(result.failure == null && result.leftRoom == null)
                ReleaseAction.StreamLost, ReleaseAction.StreamThenSignal -> {
                    check(result.failure?.code == "ROOM_CONNECTION_LOST" && result.needsExitCheck)
                    check(releases == 2 && reserves == 1 && user.api.isOpen)
                    val unknown = SystemClock.elapsedRealtime()
                    val local = checkNotNull(leaving).await()
                    calls.clearError()
                    val click = SystemClock.elapsedRealtime()
                    check(calls.confirmExit(connection, user.device))
                    val confirmed = SystemClock.elapsedRealtime()
                    check(releases == 3 && reserves == 1)
                    val renewed = user.trust()
                    val newMic = CallMicrophone(connection, room.id).also(calls::expect)
                    val next = checkNotNull(calls.join(connection, user.device, connection.preflight(room.id, ""),
                        { room }, newMic) { renewed })
                    check(next.entry != current.entry && reserves == 2)
                    expected = next
                    val active = calls.state.first { it.live || it.entryID == null }
                    val ready = SystemClock.elapsedRealtime()
                    check(checkNotNull(playback).isCompleted && playback.await() == CueResult.Started)
                    check(active.live && active.chatVisible && !active.wantsMic && active.permission == null && !newMic.wanted)
                    check(trigger <= local && local <= unknown && confirmed in click..ready)
                    val label = if (action == ReleaseAction.StreamLost) "check" else "signal"
                    report("rejoin-$label localMs=${local - trigger} unknownMs=${unknown - trigger} " +
                        "confirmMs=${confirmed - click} readyMs=${ready - click}")
                    check(calls.leaveAndWait() && releases == 4)
                    check(calls.state.value.departure?.mutedRoom == null)
                }
            }
            if (action == ReleaseAction.Leave) {
                check(checkNotNull(reuse).await() == false)
                check(result.needsExitCheck && releases == 2)
                val mic = CallMicrophone(connection, room.id).also(calls::expect)
                try {
                    val preflight = connection.preflight(room.id, "")
                    val rejected = runCatching { calls.join(connection, user.device, preflight, { room }, mic) { trust } }
                    check((rejected.exceptionOrNull() as? ChirpException)?.code == "ROOM_RELEASE_UNKNOWN")
                    preflight.discard()
                } finally { calls.forget(mic) }
                check(!calls.confirmExit(user.api, user.device) && releases == 2 && reserves == 1)
                check(calls.confirmExit(connection, user.device))
                check(calls.state.value.departure?.status == ExitStatus.Confirmed && calls.state.value.failure == null)
                check(!calls.state.value.needsExitCheck && releases == 3 && reserves == 1)
            }
            check(user.api.leaveRoom(current) == ReleasedPlace.absent)
            calls.clearError()
            check(calls.state.value.failure == null)
        } finally {
            deliver.complete(Unit)
            calls.endSession(connection)
        }
    }

/** Real service and notification on a disposable emulator. The local transport
 * never supplies a candidate, an admission decision, a permit or a SAS result. */
class GatewayTelecomWaitingTest {
    private class WaitingGateway(override val core: NativeCore, val place: Admission) : Gateway {
        override val site get() = core.site
        override val generation = 1L
        override val onlineExpiry = Long.MAX_VALUE
        override val outer: okhttp3.OkHttpClient get() = error("No network")
        override val isOpen = true
        val reserve = CompletableDeferred<Unit>()
        val reply = CompletableDeferred<Unit>()
        val released = CompletableDeferred<Admission>()
        val acknowledge = CompletableDeferred<Unit>()
        val events = Channel<Fields>(Channel.UNLIMITED)
        val reports = Channel<Fields>(Channel.UNLIMITED)
        override suspend fun statusTargets(own: DeviceRef): List<StatusAccount> = error("No directory")
        override suspend fun signal(room: String, entry: String, offer: ByteArray?, outgoing: ReceiveChannel<ByteArray>,
                                    receive: (ByteArray) -> Unit) = error("Waiting applicants have no media")
        override suspend fun events(path: String, body: Fields, receive: suspend (Fields) -> Unit): Nothing {
            check(path == "/room/events" && body == place.fields + ("platform" to "android"))
            while (true) receive(events.receive())
        }
        override suspend fun request(path: String, wire: ByteArray, intent: String?): Reply {
            val row = Cbor.decode(wire).obj()
            check(row.text("room") == place.room)
            when (path) {
                "/room/preflight" -> Unit
                "/room/reserve" -> {
                    reserve.complete(Unit)
                    reply.await()
                    return Reply(200, place.entry)
                }
                "/room/heartbeat" -> check(row == place.fields)
                "/room/group/report" -> reports.send(row)
                "/room/leave" -> {
                    check(row == place.fields && released.complete(place))
                    acknowledge.await()
                    return Reply(200, fields("entry_id" to place.entry, "released" to "reservation"))
                }
                else -> error("Unexpected operation $path")
            }
            return Reply(200, fields())
        }
    }

    @Test fun lateReservationAndSystemHangupReleaseOnlyTheirOwnEntry() {
        check(android.os.Build.HARDWARE in setOf("ranchu", "goldfish"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val app = context.applicationContext as ChirpApplication
        val calls = app.calls
        val clock = android.os.SystemClock::elapsedRealtime
        val site = Site("https://waiting.invalid", "11".repeat(32), "12".repeat(48))
        val room = LobbyRoom("friends", "Test", "", false, false, emptyList(), 0, false)
        val manager = app.getSystemService(NotificationManager::class.java)
        fun action() = manager.activeNotifications.singleOrNull { it.id == CALL_NOTICE }?.notification?.actions?.single()?.actionIntent
        requireNoCapturePermission(context)
        ActivityScenario.launch(ComponentActivity::class.java).use {
            NativeCore(site).use { core ->
                randomBytes().using { Enrollment.register(core, "Test", it) }.use { account ->
                    val local = account.device
                    val mine = Authorized(local.ref, local.bundle)
                    runBlocking(Dispatchers.Main) {
                        withTimeout(30_000) {
                            fun trust() = RoomTrust(site, Directory(mapOf(local.id to mine), clock() + 45_000), FriendList(), clock)
                            val late = WaitingGateway(core, Admission(room.id, "01".repeat(32)))
                            val pending = async {
                                calls.join(late, local, late.preflight(room.id, ""), { room },
                                    CallMicrophone(late, room.id).also(calls::expect), ::trust)
                            }
                            late.reserve.await()
                            pending.cancel()
                            late.reply.complete(Unit)
                            check(late.released.await() == late.place && calls.admission == null && !pending.isCompleted)
                            // Keep the first POST unresolved while a different login reserves.
                            calls.endSession(late)
                            check(action() == null && calls.state.value == CallState())
                            val api = WaitingGateway(core, Admission(room.id, "02".repeat(32)))
                            api.reply.complete(Unit)
                            try {
                                check(calls.join(api, local, api.preflight(room.id, ""), { room },
                                    CallMicrophone(api, room.id).also(calls::expect), ::trust) == api.place)
                                late.acknowledge.complete(Unit)
                                pending.join()
                                check(calls.admission == api.place && calls.state.value.departure == null)
                                val peer = "04".repeat(32)
                                suspend fun state(session: Int, revision: Long, empty: Boolean) {
                                    val members = if (empty) emptyList() else listOf(fields("account" to "05".repeat(32),
                                        "device" to ByteArray(32) { 6 }, "entry_id" to peer, "admitted" to true))
                                    val waiting = fields("entry_id" to api.place.entry, "account" to local.account,
                                        "device" to local.id.unhex(), "admitted" to false, "status" to "checking",
                                        "expires_in_ms" to 20_000L, "expiring" to true, "pairs" to members.map { fields("peer" to peer) })
                                    api.events.send(fields("kind" to "state", "state" to fields("voice_profile" to VOICE_PROFILE,
                                        "session" to ByteArray(32) { session.toByte() }, "roster_revision" to revision,
                                        "members" to members, "waiting" to listOf(waiting))))
                                }
                                state(7, 3, false)
                                check(api.reports.receive().items("results").single().obj().text("result") == "unavailable")
                                state(8, 1, true)
                                calls.state.first { it.waiting.singleOrNull()?.pairs?.isEmpty() == true }
                                state(8, 2, false)
                                val fresh = api.reports.receive()
                                check(fresh.long("roster_revision") == 2L && fresh.bin("session").all { it == 8.toByte() })
                                check(fresh.items("results").single().obj().long("seq") == 1L)
                                calls.group?.deny { it.entry == peer }
                                val denied = api.reports.receive().items("results").single().obj()
                                check(denied.text("result") == "blocked" && denied.long("seq") == 2L)
                                calls.leaveEntry(late.place.entry)
                                calls.openMicrophone(api.place.entry, calls.state.value.microphoneRevision)
                                val call = calls.state.value
                                check(!call.admitted && !call.chatVisible && !call.wantsMic && !call.dataReady &&
                                    call.members.isEmpty() && call.audience == null && call.entryID == api.place.entry)
                                while (action() == null) delay(40)
                                val previousPlayback = calls.lastDisconnectPlayback
                                checkNotNull(action()).send()
                                check(api.released.await() == api.place)
                                check(calls.group == null && calls.state.value.phase == CallPhase.Leaving)
                                api.acknowledge.complete(Unit)
                                val result = calls.state.first { it.phase == CallPhase.Idle }
                                check(result.failure == null && result.leftRoom == room.id)
                                check(calls.lastDisconnectPlayback === previousPlayback)
                                requireNoCapturePermission(context)
                            } finally {
                                late.acknowledge.complete(Unit)
                                api.acknowledge.complete(Unit)
                                withContext(NonCancellable) {
                                    calls.leaveAndWait()
                                    calls.endSession(api)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
