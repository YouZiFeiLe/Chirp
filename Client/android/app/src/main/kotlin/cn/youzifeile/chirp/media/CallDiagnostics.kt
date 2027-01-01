package cn.youzifeile.chirp.media

import android.os.SystemClock
import androidx.core.telecom.CallEndpointCompat
import cn.youzifeile.chirp.data.CallStage
import cn.youzifeile.chirp.data.ClientLog
import cn.youzifeile.chirp.data.DiagnosticAudio
import cn.youzifeile.chirp.data.DiagnosticPhase
import cn.youzifeile.chirp.data.DiagnosticRoute
import cn.youzifeile.chirp.data.DiagnosticTrack
import cn.youzifeile.chirp.data.LogDetails
import cn.youzifeile.chirp.data.LogEvent
import cn.youzifeile.chirp.data.MicAction
import cn.youzifeile.chirp.data.TrackEncryption
import cn.youzifeile.chirp.data.TrackQuality

// Compare counters only within one consent period, capture attempt and RTP stream.
// WebRTC IDs stay in memory. A missing baseline or a reset is different from zero.
internal class SenderPackets {
    private var generation = 0L
    private var owner: MicrophoneRequest.Attempt? = null
    private var stream: String? = null
    private var sent = 0L

    fun delta(epoch: Long, attempt: MicrophoneRequest.Attempt, id: String?, count: Long?): Long? {
        val valid = epoch != 0L && id != null && count != null && count >= 0
        val result = if (valid && epoch == generation && attempt === owner && stream == id && count >= sent)
            count - sent else null
        generation = epoch
        owner = attempt.takeIf { valid }
        stream = id.takeIf { valid }
        sent = count ?: 0L
        return result
    }
}

internal class CallDiagnostics {
    var transport = 0L
    var keyRevision = 0L
    private var generation = 0L
    private var started = 0L
    private var sequence = 0L
    private var sampleGeneration = 0L
    private var verifiedTransport = -1L
    private var sampled = 0L
    private var lastState: SampleState? = null
    private var microphoneGeneration = 0L
    private var lastMicrophone: LogDetails.Microphone? = null

    private data class TrackState(val id: String, val muted: Boolean, val subscribed: Boolean, val failed: Boolean,
        val encryption: TrackEncryption, val quality: TrackQuality)
    private data class SampleState(val phase: DiagnosticPhase, val audio: DiagnosticAudio, val held: Boolean,
        val leaseValid: Boolean, val tracks: List<TrackState>)

    fun lifecycle(stage: CallStage, state: CallState, preset: AudioPreset, failure: String? = null,
        expected: Long = ClientLog.current?.generation ?: 0) {
        val log = ClientLog.current ?: return
        if (expected == 0L || expected != log.generation) return
        val now = SystemClock.elapsedRealtime()
        if (expected != generation) {
            generation = expected
            started = now
            sequence = 0
        }
        val details = LogDetails.Lifecycle(stage, state.diagnosticPhase(), ++sequence, now - started,
            transport, keyRevision, state.audio(preset))
        log.record(LogEvent.lifecycle, error = failure, details = details, expected = expected)
    }

    fun pending(mic: CallMicrophone, foreground: Boolean, action: MicAction, source: MicProtection? = null) {
        val log = ClientLog.current ?: return
        val expected = log.generation
        if (expected == 0L) return
        log.record(LogEvent.microphone, details = LogDetails.Microphone(action, null, DiagnosticPhase.connecting,
            mic.revision, 0, null, false, foreground, false, MicrophoneBridge.None,
            mic.wanted, mic.established, false, false, false, false, source), expected = expected)
    }

    fun microphone(call: JoinRequest, state: CallState, foreground: Boolean, serviceActive: Boolean,
        action: MicAction, block: MicBlock? = null, bridge: MicrophoneBridge = MicrophoneBridge.None,
        source: MicProtection? = null) {
        val log = ClientLog.current ?: return
        val expected = log.generation
        if (expected == 0L) return
        val mic = call.microphone
        val details = LogDetails.Microphone(action, block, state.diagnosticPhase(), mic.revision,
            keyRevision, call.group.activeKind, call.group.permitted, foreground, serviceActive, bridge,
            mic.wanted, mic.established, state.micChanging, state.micOn, state.held, state.systemMuted,
            source, state.diagnosticRoute(), call.muteKnown, call.initialOutputPending, state.endpoints.size)
        // Permit renewals often leave all microphone state unchanged. Never coalesce taps.
        if (action == MicAction.state) {
            if (expected == microphoneGeneration && lastMicrophone == details) return
            microphoneGeneration = expected
            lastMicrophone = details
        }
        log.record(LogEvent.microphone, details = details, expected = expected)
    }

    fun sample(state: CallState, preset: AudioPreset, lease: Long?, tracks: List<TrackDiagnostic>, expected: Long) {
        val log = ClientLog.current ?: return
        if (expected == 0L || expected != log.generation) return
        val now = SystemClock.elapsedRealtime()
        val snapshot = SampleState(state.diagnosticPhase(), state.audio(preset), state.held, lease != null && lease > 0,
            tracks.map { TrackState(it.trackID, it.muted, it.subscribed, it.subscriptionFailed, it.encryption(), it.qualityCode()) })
        if (sampleGeneration == expected && snapshot == lastState && now - sampled < 5_000) return
        if (snapshot.tracks.any { it.encryption == TrackEncryption.verified } &&
            (sampleGeneration != expected || verifiedTransport != transport)) {
            verifiedTransport = transport
            lifecycle(CallStage.firstRemoteDecryption, state, preset, expected = expected)
        }
        lastState = snapshot
        sampleGeneration = expected
        sampled = now
        // IDs are used above only to detect track replacements. Numbers are assigned afresh inside each exported sample.
        val anonymous = tracks.mapIndexed { index, t ->
            val s = snapshot.tracks[index]
            DiagnosticTrack(t.muted, t.subscribed, t.subscriptionFailed, s.encryption, s.quality,
                t.received, t.lost, t.jitterMS, t.roundTripMS, t.lastDecryptionMS)
        }
        log.record(LogEvent.trackSample, details = LogDetails.Sample(snapshot.phase, snapshot.audio, state.held, lease, anonymous),
            expected = expected)
    }

    fun resetTransport() {
        transport = 0
        keyRevision = 0
        lastState = null
        lastMicrophone = null
        verifiedTransport = -1L
    }
}

private fun TrackDiagnostic.encryption() = when {
    !encrypted -> TrackEncryption.failed
    decryptionFailed -> TrackEncryption.decryptionFailed
    lastDecryptionMS != null -> TrackEncryption.verified
    else -> TrackEncryption.waiting
}

private fun TrackDiagnostic.qualityCode() = when (quality) {
    "EXCELLENT" -> TrackQuality.excellent
    "GOOD" -> TrackQuality.good
    "POOR" -> TrackQuality.poor
    "LOST" -> TrackQuality.lost
    else -> TrackQuality.unknown
}

internal fun CallState.diagnosticPhase() = when (phase) {
    CallPhase.Idle -> DiagnosticPhase.idle
    CallPhase.Joining -> DiagnosticPhase.connecting
    CallPhase.Securing -> when {
        chatVisible -> DiagnosticPhase.recovering
        connectingMedia -> DiagnosticPhase.connecting
        else -> DiagnosticPhase.securing
    }
    CallPhase.Connected -> DiagnosticPhase.active
    CallPhase.Leaving -> DiagnosticPhase.leaving
}

private fun CallState.audio(preset: AudioPreset) = DiagnosticAudio(!micOn, !held, preset, diagnosticRoute())

private fun CallState.diagnosticRoute() = when (endpoint?.type) {
    CallEndpointCompat.TYPE_SPEAKER -> DiagnosticRoute.speaker
    CallEndpointCompat.TYPE_EARPIECE -> DiagnosticRoute.earpiece
    CallEndpointCompat.TYPE_BLUETOOTH -> DiagnosticRoute.bluetooth
    CallEndpointCompat.TYPE_WIRED_HEADSET -> DiagnosticRoute.wired
    CallEndpointCompat.TYPE_STREAMING -> DiagnosticRoute.streaming
    else -> DiagnosticRoute.unknown
}

internal fun AudioDevice?.diagnosticRoute() = when {
    this == null -> DiagnosticRoute.unknown
    isBluetooth() -> DiagnosticRoute.bluetooth
    type == android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> DiagnosticRoute.earpiece
    type == android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> DiagnosticRoute.speaker
    type == android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET || type == android.media.AudioDeviceInfo.TYPE_USB_HEADSET ->
        DiagnosticRoute.wired
    else -> DiagnosticRoute.unknown
}
