package cn.youzifeile.chirp.data

import android.Manifest
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.ParcelUuid
import android.os.PowerManager
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.core.telecom.CallControlResult
import androidx.core.telecom.CallControlScope
import androidx.core.telecom.CallEndpointCompat
import androidx.core.telecom.CallException
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.media.*
import cn.youzifeile.chirp.ui.hasLocalAccess
import io.livekit.android.room.track.Track
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import livekit.org.webrtc.audio.ChirpAudioDeviceRoutes

/** Exercise the exported log on the disposable AVD without changing the app's log settings. */
internal suspend fun verifyMicrophoneLog(context: Context, run: suspend () -> Unit) {
    val previous = EventRecorder.current
    val id = "mic-test-${UUID.randomUUID()}"
    val directory = File(context.noBackupFilesDir, id)
    val prefs = context.getSharedPreferences(id, Context.MODE_PRIVATE)
    val log = ClientLog(ChirpLogStore(directory), prefs, emptySet())
    val file = File(context.cacheDir, "$id.chirplog")
    try {
        log.start()
        log.setEnabled(true)
        EventRecorder.current = log
        run()
        log.setEnabled(false)
        log.finishExport(checkNotNull(log.prepareExport())) { file.outputStream() }
        SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            fun contains(event: String, condition: String) {
                val sql = "SELECT count(*) FROM [call] WHERE event=? AND $condition"
                check(DatabaseUtils.longForQuery(db, sql, arrayOf(event)) > 0) { "Missing $event: $condition" }
            }
            contains("microphone", "json_extract(details,'$.bridge')='Service' AND " +
                "json_extract(details,'$.foreground')=0 AND json_extract(details,'$.microphoneService')=1 AND " +
                "json_extract(details,'$.wanted')=1 AND json_extract(details,'$.on')=0")
            for (reason in listOf("background", "staleButton", "endpoint")) {
                contains("microphone", "json_extract(details,'$.action')='rejected' AND json_extract(details,'$.reason')='$reason'")
            }
            for (action in listOf("expect", "checked", "endpoints", "endpoint", "captured")) {
                contains("microphone", "json_extract(details,'$.action')='$action'")
            }
            contains("microphone", "json_extract(details,'$.source')='manualInput' AND json_extract(details,'$.wanted')=1")
            contains("microphoneSender", "json_extract(details,'$.step')='inputLost' AND " +
                "json_extract(details,'$.recording')=1 AND json_extract(details,'$.inputMatches')=0 AND " +
                "json_extract(details,'$.sameRecorder')=1 AND json_extract(details,'$.microphoneService')=1")
            contains("microphoneSender", "json_extract(details,'$.step')='sample' AND " +
                "json_extract(details,'$.sameRecorder')=1 AND json_extract(details,'$.inputMatches')=1 AND " +
                "json_extract(details,'$.lastSampleAgeMS') BETWEEN 0 AND 499 AND json_extract(details,'$.microphoneService')=1")
            contains("microphoneSender", "json_extract(details,'$.step')='sample' AND " +
                "json_extract(details,'$.packetsSentDelta')>0 AND json_extract(details,'$.lastEncryptedFrameAgeMS')>=0")
        }
    } finally {
        EventRecorder.current = previous
        withContext(NonCancellable) {
            log.clear()
            log.close()
            file.delete()
            directory.delete()
            context.deleteSharedPreferences(id)
        }
    }
}

/** Opt-in, loopback gateway and a disposable AVD only. Never read, log or persist PCM. */
internal suspend fun verifyGatewayRecording(
    context: Context, user: GatewayIntegrationTest.User, listener: GatewayIntegrationTest.User?,
    report: (String) -> Unit, rotation: Boolean, mixed: TrioLink? = null, background: AudioPreset? = null,
    pair: TrioLink? = null, guest: RotationGuest? = null,
    transfer: (suspend (CallController, () -> Boolean) -> Unit)? = null,
    peer: suspend CoroutineScope.() -> GroupSession,
) {
    check(context.hasLocalAccess() &&
        context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
    val app = context.applicationContext as ChirpApplication
    val calls = app.calls
    val phone = ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
    val microphone = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
    fun Any.field(name: String) = javaClass.getDeclaredField(name).apply { isAccessible = true }.get(this)
    fun service() = calls.field("service") as CallService
    fun media() = calls.field("media") as RoomMedia
    fun input(): AudioRecord? {
        val monitor = media().field("audioMonitor") as RoomAudioMonitor
        return monitor.captureModule?.let(ChirpAudioDeviceRoutes::recordingSource)
    }
    fun transmitting(): Boolean {
        if (!calls.state.value.micOn || !media().micOn) return false
        val sender = media().field("tx") as? NativeVoice.Frame ?: return false
        return sender.sample()?.first != null && input()?.recordingState == AudioRecord.RECORDSTATE_RECORDING &&
            calls.audio.state.value.applied && calls.audio.state.value.reading.processing &&
            service().foregroundServiceType == (phone or microphone)
    }
    fun stopped() = !calls.state.value.wantsMic && !media().micOn && input() == null &&
        service().foregroundServiceType == phone && media().field("tx") == null
    suspend fun verifyDeparture(owner: JoinRequest): Long {
        check(withTimeout(12_000) { owner.completed.await() })
        val completed = SystemClock.elapsedRealtime()
        check(!owner.microphone.wanted && calls.admission == null && calls.state.value.phase == CallPhase.Idle)
        check(owner.group.ending.cause?.source == EndSource.systemAudio && calls.state.value.failure?.code == AUDIO_TAKEN_OVER)
        check(user.api.leaveRoom(owner.admission) == ReleasedPlace.absent)
        return completed
    }
    suspend fun await(step: String, check: () -> Boolean) {
        val ready = withTimeoutOrNull(20_000) {
            while (!check()) {
                val s = calls.state.value
                check(s.failure == null && s.entryID != null) { "Call failed during $step: ${s.failure?.code}" }
                delay(30)
            }
            true
        }
        check(ready == true) {
            val s = calls.state.value
            "Recording timeout $step ${s.phase} members=${s.members.size} waiting=${s.waiting.size} " +
                "wanted=${s.wantsMic} on=${s.micOn} held=${s.held} capture=${input() != null} fgs=${service().foregroundServiceType}"
        }
    }
    // Stock AVDs expose only a speaker. Drive the two platform callbacks independently,
    // keeping the real call service, recorder, WebRTC playout and sender active.
    suspend fun checkOutputs(place: Admission, muteDuringSwitch: Boolean = false) {
        val owner = calls.field("request") as JoinRequest
        val service = service()
        val control = service.javaClass.getDeclaredField("control").apply { isAccessible = true }
        val active = control.get(service) as CallControlScope
        val initial = calls.state.value
        val speaker = checkNotNull(initial.endpoint).also { check(it.type == CallEndpointCompat.TYPE_SPEAKER) }
        val ear = initial.alternateBuiltInOutput()
            ?: CallEndpointCompat("Earpiece", CallEndpointCompat.TYPE_EARPIECE, ParcelUuid(UUID.randomUUID()))
        @Suppress("UNCHECKED_CAST")
        val devices = calls.audio.field("mutable") as MutableStateFlow<AudioState>
        val outputs = devices.value.outputs
        val phone = checkNotNull(devices.value.actualOutput)
        val receiver = outputs.singleOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
            ?: AudioDevice(Int.MAX_VALUE, "Earpiece", AudioDeviceInfo.TYPE_BUILTIN_EARPIECE)
        val recorder = input()
        var open = initial.micOn
        fun verifyChoice() {
            val state = calls.state.value
            check(state.live && state.micOn == open && state.wantsMic == open && !state.micChanging)
            check(if (open) input() === recorder && transmitting() else stopped()) {
                val handoff = media().field("capture") as CaptureHandoff
                "Output capture open=$open same=${input() === recorder} sending=${media().micOn} " +
                    "recording=${input()?.recordingState == AudioRecord.RECORDSTATE_RECORDING} " +
                    "applied=${calls.audio.state.value.applied} processing=${calls.audio.state.value.reading.processing} " +
                    "service=${service().foregroundServiceType == (ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL or microphone)} " +
                    "fresh=${handoff.receivingFreshAudio} age=${handoff.sampleAgeMS ?: -1}"
            }
        }
        fun output(from: AudioDevice, to: AudioDevice) {
            devices.value = devices.value.copy(output = to.id)
            calls.outputChanged(owner, from, to)
        }
        try {
            var reject = true
            control.set(service, object : CallControlScope by active {
                override suspend fun requestEndpointChange(endpoint: CallEndpointCompat) =
                    if (reject) CallControlResult.Error(CallException.ERROR_UNKNOWN) else CallControlResult.Success()
            })
            if (ear !in initial.endpoints) calls.setEndpoints(owner, initial.endpoints + ear)
            if (receiver !in outputs) devices.value = devices.value.copy(outputs = outputs + receiver)
            calls.route(ear, speaker)
            await("rejected output") { !calls.state.value.routeChanging }
            check(calls.state.value.failure?.code == "AUDIO_ROUTE_UNAVAILABLE")
            calls.clearError()
            verifyChoice()
            reject = false
            calls.route(ear, speaker)
            check(calls.state.value.routeChanging)
            verifyChoice()
            output(phone, receiver)
            delay(200) // Allow the media watchdog to recheck capture during the switch.
            verifyChoice()
            if (muteDuringSwitch) {
                calls.mute(place.entry)
                open = false
                await("mute during output change", ::stopped)
            }
            calls.setEndpoint(owner, ear)
            await("earpiece") { !calls.state.value.routeChanging }
            verifyChoice()
            calls.route(speaker) // Explicit picker, with AudioManager arriving after Telecom.
            check(calls.state.value.routeChanging)
            calls.setEndpoint(owner, speaker)
            await("speaker") { !calls.state.value.routeChanging }
            output(receiver, phone)
            delay(200)
            verifyChoice()
            if (!muteDuringSwitch) check(calls.state.value.microphoneRevision == initial.microphoneRevision)
        } finally {
            control.set(service, active)
            devices.value = devices.value.copy(output = phone.id, outputs = outputs)
            calls.setEndpoint(owner, speaker)
            calls.setEndpoints(owner, initial.endpoints)
        }
    }
    suspend fun checkInputLoss(place: Admission, afterStop: suspend () -> Unit) {
        // Simulate an unexpected handset input while the system still
        // reports a Bluetooth route. Delay actor dispatch, not the reader.
        val priorRecorder = checkNotNull(input())
        val monitor = media().field("audioMonitor") as RoomAudioMonitor
        val moved = monitor.field("moved") as android.media.AudioRouting.OnRoutingChangedListener
        val capture = media().field("capture") as CaptureHandoff
        @Suppress("UNCHECKED_CAST")
        val state = calls.audio.field("mutable") as MutableStateFlow<AudioState>
        val original = state.value
        val bluetooth = AudioDevice(Int.MAX_VALUE, "test", AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
        val mismatch = original.copy(outputs = original.outputs + bluetooth, output = bluetooth.id)
        val before = checkNotNull(priorRecorder.routedDevice).id
        check(original.acceptsInput(before, before) && !mismatch.acceptsInput(before, before))
        val allowed = AtomicInteger()
        val blocked = AtomicInteger()
        val since = System.nanoTime()
        val probe = captureReadProbe { accepted ->
            if (state.value === mismatch && System.nanoTime() - since >= 10_000_000L) {
                if (accepted) allowed.incrementAndGet() else blocked.incrementAndGet()
            }
        }
        try {
            capture.observer = probe
            state.value = mismatch
            SystemClock.sleep(68)
        } finally {
            state.value = original
            capture.observer = null
        }
        report("capture-route heldMs=${(System.nanoTime() - since) / 1_000_000} accepted=${allowed.get()} blocked=${blocked.get()}")
        check(allowed.get() == 0 && blocked.get() > 0)
        withTimeout(4_000) { while (!stopped()) delay(20) }
        check(calls.state.value.failure?.code == "MICROPHONE_CONFIRM_INPUT")
        afterStop()
        calls.clearError()
        calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
        await("route-retry", ::transmitting)
        check(input() !== priorRecorder)
        moved.onRoutingChanged(priorRecorder)
        delay(150)
        check(transmitting())
    }
    val main = Dispatchers.Main.immediate
    ActivityScenario.launch(ComponentActivity::class.java).use { host ->
        try {
            withContext(main) {
                calls.foreground(true)
                suspend fun join(): Admission {
                    val room = user.api.lobby(user.device.account).rooms.single { it.id == "friends" }
                    val trust = user.trust()
                    val choice = CallMicrophone(user.api, room.id).also(calls::expect)
                    val place = checkNotNull(calls.join(user.api, user.device,
                        user.api.preflight(room.id, ""), { room }, choice, { trust }))
                    user.session.trustChanged = { calls.group?.updateTrust(it) }
                    user.session.roomDevices = { calls.group?.protectedDevices().orEmpty() }
                    await("recorder", ::transmitting)
                    check(choice.established)
                    report("recording-live")
                    return place
                }
                if (background != null) {
                    calls.audio.change(background, calls.audio.settings.activation, calls.audio.settings.threshold)
                    join()
                    return@withContext
                }
                if (pair != null) {
                    join()
                    sendPair(app, user, pair, media(), ::input, ::transmitting, ::stopped, ::checkOutputs, ::checkInputLoss, report)
                    return@withContext
                }
                if (mixed != null) {
                    val monitor = user.session.monitor(this) { throw it }
                    try {
                        join()
                        mixedRecording(app, user, mixed, media(), ::transmitting, ::stopped, report)
                    } finally { monitor.cancelAndJoin() }
                    return@withContext
                }
                if (rotation) {
                    checkNotNull(listener)
                    peer().use { b ->
                        b.start()
                        withTimeout(20_000) { while (!b.permitted) { check(!b.stopped); delay(40) } }
                        val renewal = launch {
                            while (isActive) {
                                delay(18_000)
                                calls.group?.let { user.refreshTrust(it) }
                                listener.refreshTrust(b)
                            }
                        }
                        try {
                            verifyRecordingRotation(app, b, ::input, ::transmitting, report, guest) {
                                join()
                                media()
                            }
                        } finally { renewal.cancelAndJoin() }
                        b.withdraw()
                    }
                    return@withContext
                }
                val place = join()
                val room = checkNotNull(calls.state.value.room)
                check(calls.state.value.members.single().author.own)
                check(calls.state.value.microphoneNotice == null && transmitting())
                repeat(3) { checkOutputs(place) }

                checkInputLoss(place) {}
                val group = checkNotNull(calls.group)
                suspend fun rebuild(dropService: Boolean = false) {
                    val initial = checkNotNull(group.active)
                    peer().use { b ->
                        b.start()
                        await("pair") { check(!b.stopped); b.permitted && group.active == b.active && b.active != initial && transmitting() }
                        // The system picker can pause the activity during a member removal.
                        calls.foreground(false)
                        val changed = group.changed
                        var paused = false
                        group.changed = {
                            changed()
                            if (!paused && group.active == null && !group.stopped) {
                                paused = true
                                check(!group.permitted && !media().micOn && media().field("recording") == false)
                                check(calls.state.value.wantsMic && !calls.state.value.micOn)
                                check(service().foregroundServiceType == (phone or microphone))
                                if (dropService) service().demoteMicrophone()
                            }
                        }
                        try {
                            b.withdraw()
                            await("rebuild") {
                                group.permitted && group.activeMembers.size == 1 && group.active != initial &&
                                    if (dropService) stopped() else transmitting()
                            }
                            check(paused)
                        } finally { group.changed = changed }
                    }
                }
                repeat(2) { rebuild() }
                // If the service really is lost, no background promotion or delayed
                // click may reopen capture. A fresh tap works in the same admission.
                rebuild(dropService = true)
                check(calls.state.value.micRetry)
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                calls.foreground(true)
                check(stopped())
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("foreground retry", ::transmitting)
                check(calls.state.value.entryID == place.entry && calls.state.value.live)
                report("recording-rebuild")
                val action = app.getSystemService(NotificationManager::class.java).activeNotifications
                    .single { it.id == CALL_NOTICE }.notification.actions.single { it.title == app.getString(R.string.mute) }
                action.actionIntent.send()
                await("notification", ::stopped)
                checkOutputs(place)
                peer().use { b ->
                    b.start()
                    await("muted-pair") { check(!b.stopped); b.permitted && calls.group?.active == b.active && stopped() }
                    b.withdraw()
                }
                await("muted-rebuild") { calls.group?.permitted == true && calls.group?.activeMembers?.size == 1 && stopped() }
                report("recording-muted")
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("manual", ::transmitting)
                checkOutputs(place, muteDuringSwitch = true)
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("after output change", ::transmitting)
                val owner = calls.field("request") as JoinRequest
                calls.setSystemMute(owner, true)
                calls.setSystemMute(owner, false)
                await("system", ::stopped)
                // A late silencing callback after stop must not leave the displayed
                // button one revision behind the command owner until another refresh.
                val beforeSilence = calls.state.value.microphoneRevision
                calls.captureSilenced(owner)
                check(calls.state.value.microphoneRevision == owner.microphone.revision) {
                    "Muted button is stale after a late recording callback"
                }
                calls.openMicrophone(place.entry, beforeSilence)
                check(stopped() && calls.state.value.micRetry)
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("manual after late silence", ::transmitting)
                check(!calls.state.value.micRetry)
                calls.captureSilenced(owner)
                check(calls.state.value.failure?.code == CAPTURE_SILENCED && !calls.state.value.wantsMic)
                calls.clearError()
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("immediate retry after silencing", ::transmitting)
                calls.mute(place.entry)
                await("after late silence", ::stopped)
                val endpoints = calls.state.value.endpoints
                calls.setEndpoints(owner, emptyList())
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                check(stopped() && calls.state.value.micRetry)
                calls.setEndpoints(owner, endpoints)
                check(stopped())
                val cancelled = calls.state.value.microphoneRevision
                calls.openMicrophone(place.entry, cancelled)
                calls.mute(place.entry)
                calls.openMicrophone(place.entry, cancelled)
                delay(800)
                await("cancel", ::stopped)
                repeat(30) { attempt ->
                    calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                    // Cover same-dispatch cancellation, a queued open and an in-flight publish.
                    when (attempt % 3) {
                        1 -> yield()
                        2 -> delay(15)
                    }
                    calls.mute(place.entry)
                    // Retry while the previous publication may still be in flight.
                    calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                    await("before-input", ::transmitting)
                    if (attempt != 29) {
                        calls.mute(place.entry)
                        await("between-retries", ::stopped)
                    }
                }
                calls.audio.chooseInput(checkNotNull(input()?.routedDevice).id)
                await("input", ::stopped)
                calls.audio.chooseInput(0)
                check(stopped())
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                val originalMonitor = media().field("audioMonitor") as RoomAudioMonitor
                originalMonitor.playoutFailed()
                await("held", ::stopped)
                calls.resume()
                await("unheld") { calls.state.value.live && stopped() }
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("resume", ::transmitting)
                originalMonitor.onModeChanged(AudioManager.MODE_RINGTONE)
                check(transmitting())
                val retired = checkNotNull(media().tx())
                val interrupt = SystemClock.elapsedRealtime()
                originalMonitor.onModeChanged(AudioManager.MODE_IN_CALL)
                val local = SystemClock.elapsedRealtime()
                check(owner.releasing && calls.group == null && retired.sample() == null)
                val released = verifyDeparture(owner)
                val click = SystemClock.elapsedRealtime()
                val next = CallMicrophone(user.api, room.id).also(calls::expect)
                val refreshed = user.trust()
                val newPlace = checkNotNull(calls.join(user.api, user.device,
                    user.api.preflight(room.id, ""), { room }, next, { refreshed }))
                check(newPlace.entry != place.entry)
                // A system takeover overrides the previous confirmed choice.
                // Stale service and notification callbacks must not affect this entry.
                check(!next.wanted)
                await("rejoin-muted") { calls.state.value.live && calls.state.value.chatVisible && calls.state.value.canToggleMic && stopped() }
                val ready = SystemClock.elapsedRealtime()
                originalMonitor.onModeChanged(AudioManager.MODE_IN_CALL)
                action.actionIntent.send()
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                delay(500)
                check(calls.state.value.entryID == newPlace.entry && stopped())
                val opened = SystemClock.elapsedRealtime()
                calls.openMicrophone(newPlace.entry, calls.state.value.microphoneRevision)
                await("rejoin", ::transmitting)
                val first = checkNotNull(media().tx()?.sample()?.first)
                val publisher = media().sdk().localParticipant
                fun publication() = publisher.getTrackPublication(Track.Source.MICROPHONE)
                val track = checkNotNull(publication()?.track)
                val up = media().uplinkAfter(retired, track) {
                    publication()?.track === track && publication()?.muted == false && calls.state.value.wantsMic
                }
                check(first in opened..up && transmitting())
                report("rejoin-protected localMs=${local - interrupt} releasedMs=${released - interrupt} readyMs=${ready - click} " +
                    "manualWaitMs=${opened - ready} firstMs=${first - opened} upMs=${up - opened}")
                transfer?.invoke(calls, ::transmitting)
                report("recording-manual")
            }
            if (rotation || mixed != null || pair != null) return
            if (background != null) {
                val capture = withContext(main) { media().field("capture") as CaptureHandoff }
                verifyBackgroundCapture(app, host, user, background, report, ::input, ::transmitting, ::stopped, capture)
                return
            }
            val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
            val power = app.getSystemService(PowerManager::class.java)
            val lock = app.getSystemService(KeyguardManager::class.java)
            suspend fun screenCycle(open: Boolean) {
                val recorder = withContext(main) {
                    val original = input()
                    calls.foreground(false, stopped = true)
                    original
                }
                fun verifyChoice() {
                    check(calls.state.value.live)
                    check(if (open) input() === recorder && transmitting() else stopped())
                }
                host.moveToState(Lifecycle.State.CREATED)
                if (open) checkBackgroundPlayback { withContext(main) { verifyChoice() } }
                else delay(500)
                withContext(main) { verifyChoice() }
                try {
                    automation.finishCommand("input keyevent KEYCODE_SLEEP")
                    withContext(main) {
                        await("screen-off") { !power.isInteractive }
                        delay(500) // Let both the broadcast and the capture watchdog run.
                        check(!power.isInteractive)
                        verifyChoice()
                        if (open) {
                            val sender = media().field("tx") as NativeVoice.Frame
                            val last = checkNotNull(sender.sample()?.last)
                            await("locked-transmission") {
                                check(!power.isInteractive)
                                verifyChoice()
                                checkNotNull(sender.sample()?.last) > last
                            }
                        }
                    }
                } finally {
                    automation.finishCommand("input keyevent KEYCODE_WAKEUP")
                }
                withTimeout(5_000) { while (!power.isInteractive) delay(50) }
                // Check the lit lock screen before dismissing a non-secure swipe screen.
                delay(500)
                withContext(main) { verifyChoice() }
                if (!lock.isDeviceSecure) automation.finishCommand("wm dismiss-keyguard")
                withTimeout(5_000) { while (lock.isKeyguardLocked) delay(50) }
                delay(500)
                withContext(main) { verifyChoice() }
                host.moveToState(Lifecycle.State.RESUMED)
                withContext(main) {
                    calls.foreground(true)
                    verifyChoice()
                }
            }
            screenCycle(open = true)
            withContext(main) {
                calls.mute(checkNotNull(calls.state.value.entryID))
                await("mute-before-lock", ::stopped)
            }
            screenCycle(open = false)
            report("recording-locked")
            withContext(main) {
                val owner = calls.field("request") as JoinRequest
                calls.openMicrophone(owner.admission.entry, calls.state.value.microphoneRevision)
                await("before-takeover", ::transmitting)
                val original = checkNotNull(input())
                val other = AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.MIC).build()
                try {
                    check(other.audioSessionId != original.audioSessionId)
                    other.startRecording()
                    check(other.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                    verifyDeparture(owner)
                    check(original.recordingState != AudioRecord.RECORDSTATE_RECORDING)
                } finally {
                    other.release()
                }
            }
        } finally {
            withContext(NonCancellable + main) {
                calls.foreground(false, stopped = true)
                try { check(calls.leaveAndWait()) } finally { calls.endSession(user.api) }
            }
        }
    }
}

// A video player that mixes with Telecom must not cause the room to release its recorder.
private suspend fun checkBackgroundPlayback(verifyRoom: suspend () -> Unit) {
    val silence = ShortArray(48_000)
    val movie = AudioTrack.Builder()
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
        .setAudioFormat(AudioFormat.Builder().setSampleRate(48_000)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
        .setBufferSizeInBytes(silence.size * Short.SIZE_BYTES).setTransferMode(AudioTrack.MODE_STATIC).build()
    try {
        check(movie.write(silence, 0, silence.size) == silence.size)
        movie.play()
        delay(500)
        check(movie.playbackHeadPosition > 0)
        verifyRoom()
    } finally { movie.release() }
}
