package cn.youzifeile.chirp.data

import android.Manifest
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.ParcelFileDescriptor
import android.os.ParcelUuid
import android.os.PowerManager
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
import java.util.UUID
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import livekit.org.webrtc.audio.ChirpAudioDeviceRoutes

/** Opt-in, loopback gateway and a disposable AVD only. Never read, log or persist PCM. */
internal suspend fun verifyGatewayRecording(
    context: Context, user: GatewayIntegrationTest.User, listener: GatewayIntegrationTest.User?,
    report: (String) -> Unit, rotation: Boolean, mixed: TrioLink? = null,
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
    suspend fun verifyDeparture(owner: JoinRequest) {
        check(withTimeout(12_000) { owner.completed.await() })
        check(!owner.microphone.wanted && calls.admission == null && calls.state.value.phase == CallPhase.Idle)
        check(user.api.leaveRoom(owner.admission) == ReleasedPlace.absent)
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
            check(if (open) input() === recorder && transmitting() else stopped())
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
                            verifyRecordingRotation(app, b, ::input, ::transmitting, report) {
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
                checkOutputs(place)
                val initial = checkNotNull(calls.group?.active)
                peer().use { b ->
                    b.start()
                    await("pair") { check(!b.stopped); b.permitted && calls.group?.active == b.active && b.active != initial && transmitting() }
                    b.withdraw()
                }
                await("rebuild") { calls.group?.activeMembers?.size == 1 && calls.group?.active != initial && transmitting() }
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
                val cancelled = calls.state.value.microphoneRevision
                calls.openMicrophone(place.entry, cancelled)
                calls.mute(place.entry)
                calls.openMicrophone(place.entry, cancelled)
                delay(800)
                await("cancel", ::stopped)
                calls.openMicrophone(place.entry, calls.state.value.microphoneRevision)
                await("before-input", ::transmitting)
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
                originalMonitor.onModeChanged(AudioManager.MODE_IN_CALL)
                check(owner.releasing && calls.group == null)
                verifyDeparture(owner)
                val next = CallMicrophone(user.api, room.id).also(calls::expect)
                val refreshed = user.trust()
                val newPlace = checkNotNull(calls.join(user.api, user.device,
                    user.api.preflight(room.id, ""), { room }, next, { refreshed }))
                check(newPlace.entry != place.entry)
                await("rejoin", ::transmitting)
                originalMonitor.onModeChanged(AudioManager.MODE_IN_CALL)
                action.actionIntent.send()
                delay(500)
                check(calls.state.value.entryID == newPlace.entry && transmitting())
                report("recording-manual")
            }
            if (rotation || mixed != null) return
            val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
            val power = app.getSystemService(PowerManager::class.java)
            val lock = app.getSystemService(KeyguardManager::class.java)
            fun shell(command: String) {
                ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use { it.readBytes() }
            }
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
                    shell("input keyevent KEYCODE_SLEEP")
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
                    shell("input keyevent KEYCODE_WAKEUP")
                }
                withTimeout(5_000) { while (!power.isInteractive) delay(50) }
                // Check the lit lock screen before dismissing a non-secure swipe screen.
                delay(500)
                withContext(main) { verifyChoice() }
                if (!lock.isDeviceSecure) shell("wm dismiss-keyguard")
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
