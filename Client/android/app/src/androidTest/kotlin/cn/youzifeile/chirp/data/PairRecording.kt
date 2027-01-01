package cn.youzifeile.chirp.data

import android.content.Context
import android.media.AudioRecord
import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.media.*
import io.livekit.android.room.track.RemoteAudioTrack
import io.livekit.android.room.track.RemoteTrackPublication
import io.livekit.android.room.track.Track
import kotlinx.coroutines.*
import livekit.org.webrtc.audio.ChirpAudioDeviceRoutes
import livekit.org.webrtc.audio.JavaAudioDeviceModule

private val talking = RoomAudioStatus(true, true)
private val listening = RoomAudioStatus(false, true)

private suspend fun untilPair(timeout: Long = 15_000, condition: () -> Boolean) = withTimeout(timeout) {
    while (!condition()) delay(20)
}

// Only the disposable test pipe compares the round. Times never leave the
// device except as durations measured against its own installation.
private suspend fun TrioLink.barrier(step: String, room: GroupSession) {
    check(room.permitted && room.activeMembers.size == 2)
    send("$step ${checkNotNull(room.active)}")
    expect(step)
}

private fun CoroutineScope.renewPair(user: GatewayIntegrationTest.User, room: GroupSession) = launch {
    while (isActive) {
        delay(18_000)
        user.refreshTrust(room)
    }
}

private suspend fun GroupSession.nextCut(views: Switches, initial: String) {
    untilPair(85_000) {
        check(!stopped)
        views.installed != 0L
    }
    check(permitted && continuousFrom == initial && active != initial)
    check(keySchedule(true)?.sample?.reason == "scheduled_rotation")
}

private fun Switches.verifyPair(local: RoomAudioStatus) {
    check(views > 0 && errors == 0 && firstPermit == local.code)
    evidence.verify()
}

internal suspend fun sendPair(
    app: ChirpApplication, user: GatewayIntegrationTest.User, link: TrioLink, media: RoomMedia,
    input: () -> AudioRecord?, transmitting: () -> Boolean, stopped: () -> Boolean,
    outputs: suspend (Admission, Boolean) -> Unit, loseInput: suspend (Admission, suspend () -> Unit) -> Unit,
    report: (String) -> Unit,
) = coroutineScope {
    val calls = app.calls
    val room = checkNotNull(calls.group)
    val renewal = renewPair(user, room)
    val initial = checkNotNull(room.active)
    val recorder = checkNotNull(input())
    val original = checkNotNull(media.tx())
    val local = media.sdk().localParticipant
    fun publication() = local.getTrackPublication(Track.Source.MICROPHONE)
    val pub = checkNotNull(publication())
    val track = checkNotNull(pub.track)
    val capture = CaptureTimes()
    val views = Switches(room, initial, talking, listening) {
        calls.state.value.let { it.live && it.micOn && !it.micChanging }
    }
    try {
        val tone = RotationSignal(media.sdk().lkObjects.audioDeviceModule as JavaAudioDeviceModule,
            InstrumentationRegistry.getArguments().getString("chirpSignal") == "vowels")
        untilPair { room.memberAudio.values.singleOrNull() == listening && room.localAudio() == talking && transmitting() }
        media.observeCapture(capture)
        views.watch()
        link.barrier("ready", room)
        room.nextCut(views, initial)
        val up = media.uplinkAfter(original, track) {
            room.permitted && publication() === pub && pub.track === track && !pub.muted && calls.state.value.wantsMic
        }
        val cut = views.installed
        delay(((cut - clockUs()) / 1000 + 5_250).coerceAtLeast(0))
        views.close()
        media.observeCapture(null)
        val first = checkNotNull(media.tx()?.sample()?.first)
        val gap = first - capture.lastTx
        val zeros = capture.reads.zeros(cut)
        report("capture-pair-tx arriveMs=${views.arrivedMs - cut / 1000} fenceUs=${capture.fence - cut} " +
            "lastMs=${capture.lastTx - cut / 1000} firstMs=${first - cut / 1000} upMs=${up - cut / 1000} " +
            "gapMs=$gap zeroFrames=$zeros signalMinRms=${tone.minimumRms} views=${views.views}")
        views.verifyPair(talking)
        check(transmitting() && input() === recorder && original.sample() == null && capture.lastTx > 0)
        check(tone.frames > recorder.sampleRate * 20 && tone.minimumRms in 33..32768)
        check(zeros == 0 && capture.missed == 0 && capture.discards.get() == 0 && capture.resets.get() == 0)
        check(capture.safe in 1..capture.drainedPosition && capture.first >= capture.drainedPosition && capture.stampUs >= cut)
        check(gap in 0..40 && up >= first)
        link.barrier("switched", room)
        outputs(room.place, false)
        link.barrier("routed", room)
        // During the receiver's controlled downlink interruption the sender
        // must keep the very same unmuted publication and continue uploading.
        suspend fun packets() = checkNotNull(track.audioCounters("outbound-rtp") {
            publication() !== pub || pub.track !== track || pub.muted
        })
        link.barrier("paused", room)
        val beforeHold = packets()
        delay(500)
        val sent = checkNotNull(packets().since(beforeHold, "packetsSent"))
        report("capture-pair-sending sent=$sent")
        check(sent > 0 && input() === recorder && transmitting())
        link.barrier("delivered", room)
        check(transmitting() && input() === recorder)
        val before = checkNotNull(room.active)
        calls.mute(room.place.entry)
        untilPair { stopped() }
        untilPair(85_000) {
            check(stopped() && !room.stopped && !calls.state.value.wantsMic)
            room.active != before && room.continuousFrom == before && room.permitted
        }
        link.barrier("muted", room)
        calls.openMicrophone(room.place.entry, calls.state.value.microphoneRevision)
        untilPair { transmitting() }
        check(input() !== recorder)
        link.barrier("reopened", room)
        loseInput(room.place) { link.barrier("lost", room) }
        link.barrier("restored", room)
        check(transmitting())
    } finally {
        media.observeCapture(null)
        views.close()
        renewal.cancelAndJoin()
    }
}

internal suspend fun receivePair(
    context: Context, user: GatewayIntegrationTest.User, link: TrioLink, room: GroupSession,
    report: (String) -> Unit,
) = coroutineScope {
    requireNoCapturePermission(context)
    val audio = AudioControl(context, busy = { true })
    val output = Timeline()
    val decoded = Timeline()
    val sink = energySink(decoded, synthetic = true)
    val monitor = RoomAudioMonitor(context, audio.state, { error("Playback interrupted") }, { error("Audio takeover") })
    var reception: ReceptionSample? = null
    val media = RoomMedia(context, room, this, audio, monitor,
        WarningGate(this, SystemClock::elapsedRealtime, { room.security.scope }) {}, fault = { error("Listener failed") },
        captureAllowed = null, microphoneChanged = { _, _ -> error("Listener capture") }, speakers = {}, audioReady = {},
        diagnostics = { value, _ -> reception = value }, playbackObserver = { output.tick(if (it) 1 else 0) })
    fun sync() = media.update(false, false, true, room.activeMembers.associate { it.entry to 0.65f })
    fun track() = media.sdk().remoteParticipants.values.singleOrNull()?.trackPublications?.values?.singleOrNull()
        ?.takeIf { it.subscribed && !it.muted }?.track as? RemoteAudioTrack
    fun silent() = !media.micOn && media.sdk().localParticipant.trackPublications.isEmpty() &&
        ChirpAudioDeviceRoutes.recordingSource(checkNotNull(monitor.captureModule)) == null
    fun receiving() = room.memberAudio.values.singleOrNull() == talking && track() != null &&
        reception?.tracks?.singleOrNull()?.let(media::matchesReceiver) == true
    fun muted() = room.memberAudio.values.singleOrNull() == listening && track() == null && silent()
    val renewal = renewPair(user, room)
    var observing: RemoteAudioTrack? = null
    var views: Switches? = null
    try {
        room.changed = ::sync
        room.localAudio = { listening.takeIf { room.permitted && media.available && !media.micOn } }
        media.connect()
        sync()
        link.send("listening")
        untilPair(30_000) { receiving() && media.readyToListen() && silent() }
        val initial = checkNotNull(room.active)
        val original = checkNotNull(track())
        val receiver = media.inboundFrame()
        // The first probe call arms the receiver with the old round.
        check(receiver.firstFor(initial) == 0L)
        original.addSink(sink)
        observing = original
        val changes = Switches(room, initial, listening, talking) { silent() && media.readyToListen() }
        views = changes
        changes.watch()
        link.barrier("ready", room)
        room.nextCut(changes, initial)
        val cut = changes.installed
        delay(5_250)
        changes.close()
        val active = checkNotNull(room.active)
        val last = receiver.lastBefore(active)
        val first = receiver.firstFor(active)
        check(last > 0 && first >= cut / 1000)
        val gap = first - last
        fun measure(center: Long, phase: String) {
            val render = DeliveryWindow.measure(center, true, decoded.effective { it > 32 })
            val play = DeliveryWindow.measure(center, true, output.effective { it == 0 })
            report("capture-pair-$phase ${render.fields("decoded")} ${play.fields("written")}")
            check(render.longGaps == 0 && play.longGaps == 0 && render.missing == 0 && play.missing == 0)
        }
        val firstRender = decoded.effective { it > 32 }.first { it / 1000 > first }
        val write = output.effective { it == 0 }.first { it > firstRender }
        report("capture-pair-rx arriveMs=${changes.arrivedMs - cut / 1000} lastMs=${last - cut / 1000} " +
            "firstMs=${first - cut / 1000} gapMs=$gap decodedUs=${firstRender - cut} writtenUs=${write - cut} views=${changes.views}")
        measure(cut, "switch")
        changes.verifyPair(listening)
        check(gap in 0..40 && silent() && media.inboundFrame() === receiver)
        link.barrier("switched", room)
        val route = clockUs()
        delay(5_250)
        measure(route, "route")
        check(receiving() && silent() && track() === original && media.inboundFrame() === receiver)
        link.barrier("routed", room)
        // Stop just this downtrack at the disposable SFU. The subscription,
        // permission, sender and app mute states must stay unchanged.
        val pub = media.sdk().remoteParticipants.values.single().trackPublications.values.single() as RemoteTrackPublication
        suspend fun packets() = checkNotNull(original.audioCounters("inbound-rtp") {
            pub.track !== original || !pub.subscribed || pub.muted
        })
        val pause = clockUs()
        val stable: MediaCounters
        val lastOpen: Long
        val held: Long
        try {
            pub.setEnabled(false)
            // LiveKit 1.14.1 emits one second of blank RTP on downtrack mute.
            // Observe this separately, then bracket the quiet interval on both devices.
            delay(650)
            val settling = packets()
            lastOpen = checkNotNull(receiver.sample()?.last)
            delay(1_250)
            stable = packets()
            val tail = checkNotNull(stable.since(settling, "packetsReceived"))
            link.barrier("paused", room)
            delay(750)
            held = checkNotNull(packets().since(stable, "packetsReceived"))
            val fresh = receiver.sample()?.last != lastOpen
            val preserved = track() === original && silent() && media.inboundFrame() === receiver
            report("capture-pair-paused tail=$tail held=$held fresh=${if (fresh) 1 else 0} same=${if (preserved) 1 else 0}")
            check(held == 0L && !fresh && preserved)
        } finally {
            pub.setEnabled(true)
        }
        untilPair(4_000) { (receiver.sample()?.last ?: 0) > lastOpen }
        val resumedWithin = checkNotNull(receiver.sample()?.last) - lastOpen
        delay(((pause - clockUs()) / 1000 + 5_250).coerceAtLeast(0))
        val delivered = checkNotNull(packets().since(stable, "packetsReceived"))
        val render = DeliveryWindow.measure(pause, true, decoded.effective { it > 32 })
        val play = DeliveryWindow.measure(pause, true, output.effective { it == 0 })
        report("capture-pair-downlink paused=$held resumed=$delivered observedGapMs=$resumedWithin " +
            "${render.fields("decoded")} ${play.fields("written")}")
        check(delivered > 0 && resumedWithin >= 500 && receiving() && media.inboundFrame() === receiver)
        check(render.missing == 0 && play.missing == 0 && decoded.effective { it > 32 }.any { it > pause + 4_000_000 })
        original.removeSink(sink)
        observing = null
        link.barrier("delivered", room)
        untilPair { muted() }
        untilPair(85_000) {
            check(!room.stopped && silent() && track() == null)
            room.active != active && room.continuousFrom == active && room.permitted && muted()
        }
        link.barrier("muted", room)
        untilPair { receiving() }
        val resumed = media.inboundFrame()
        check(track() !== original && resumed !== receiver)
        link.barrier("reopened", room)
        untilPair { muted() }
        delay(500)
        check(muted() && resumed.sample() == null)
        link.barrier("lost", room)
        untilPair { receiving() }
        check(media.inboundFrame() !== resumed && silent())
        link.barrier("restored", room)
    } finally {
        views?.close()
        observing?.removeSink(sink)
        room.changed = {}
        room.localAudio = { null }
        withContext(NonCancellable) {
            renewal.cancelAndJoin()
            media.close()
        }
    }
}
