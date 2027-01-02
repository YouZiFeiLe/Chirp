package cn.youzifeile.chirp.media

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.AudioRouting
import android.media.MediaRecorder.AudioSource
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import cn.youzifeile.chirp.data.verify
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.StateFlow
import livekit.org.webrtc.audio.ChirpAudioDeviceRoutes
import livekit.org.webrtc.audio.JavaAudioDeviceModule

internal const val AUDIO_TAKEN_OVER = "CLIENT_AUDIO_TAKEN_OVER"
internal const val CAPTURE_SILENCED = "MICROPHONE_SILENCED"

/** Application lifetime, including checks and release before a CallService exists. */
internal class MicrophoneProtection(context: Context, stop: (MicProtection) -> Unit, screenOff: () -> Unit) {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val keyguard = context.getSystemService(KeyguardManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)
    private fun safeMode(mode: Int) = mode == AudioManager.MODE_NORMAL || mode == AudioManager.MODE_IN_COMMUNICATION
    val audioSafe get() = !manager.isMicrophoneMute && safeMode(manager.mode)

    // Only a microphone already confirmed in this call can continue behind the lock screen.
    fun allows(mic: CallMicrophone) = audioSafe && (mic.established || power.isInteractive && !keyguard.isKeyguardLocked)

    init {
        context.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (manager.isMicrophoneMute) stop(MicProtection.managerMute)
                else if (intent.action == Intent.ACTION_SCREEN_OFF) screenOff()
            }
        }, IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
            addAction(AudioManager.ACTION_MICROPHONE_MUTE_CHANGED)
        }, Context.RECEIVER_NOT_EXPORTED)
        manager.addOnModeChangedListener(context.mainExecutor) { mode ->
            if (!safeMode(mode)) stop(MicProtection.systemMode)
        }
    }
}

internal data class MicrophoneSession(val id: Int, val silenced: Boolean)
internal enum class CaptureAccess { Available, Silenced, TakenOver }

// A zero PCM buffer may just be a quiet room. Only the framework can tell us
// that concurrent capture policy has silenced this particular recorder.
internal fun captureAccess(
    sessions: List<MicrophoneSession>, current: Int?, last: Int?, systemCall: Boolean,
): CaptureAccess {
    if (systemCall) return CaptureAccess.TakenOver
    val active = current?.takeIf { it > 0 }
    val own = active ?: last?.takeIf { it > 0 }
    // Android can give our call priority and feed the new recorder silence until we release
    // the input. Both sessions must actually be recording for that case to count.
    val receiving = active != null && sessions.any { it.id == active && !it.silenced }
    if (sessions.any { it.id != own && (!it.silenced || receiving) }) return CaptureAccess.TakenOver
    if (active != null && sessions.any { it.id == active && it.silenced }) return CaptureAccess.Silenced
    return CaptureAccess.Available
}

/** Other apps may play media. Only call mode and competing microphone sessions signal takeover. */
internal class RoomAudioMonitor(
    context: Context,
    private val devices: StateFlow<AudioState>,
    private val playbackInterrupted: () -> Unit,
    private val takenOver: () -> Unit,
    private val captureSilenced: () -> Unit = takenOver,
) : AudioManager.AudioRecordingCallback(), AudioManager.OnModeChangedListener {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val main = context.mainExecutor
    var captureModule: JavaAudioDeviceModule? = null
    private var lastCaptureSession: Int? = null
    private class Binding(val recorder: AudioRecord, val input: Int) {
        val lost = AtomicBoolean()
    }
    @Volatile private var observed: Binding? = null
    var inputLost: (() -> Unit)? = null
    private val moved = AudioRouting.OnRoutingChangedListener { source ->
        val owner = observed
        if (owner != null && source === owner.recorder && !matches(owner.recorder, owner.input)) lose(owner)
    }

    private fun matches(source: AudioRecord, original: Int?): Boolean {
        val route = try { source.routedDevice } catch (_: RuntimeException) { null } ?: return false
        return devices.value.acceptsInput(route.id, original, route.type)
    }

    private fun lose(owner: Binding) {
        if (!owner.lost.compareAndSet(false, true)) return
        fun stop() {
            // Both a queued listener and a reader notification may outlive the recorder.
            if (observed === owner) (inputLost ?: captureSilenced).invoke()
        }
        if (Looper.myLooper() == Looper.getMainLooper()) stop() else main.execute { stop() }
    }

    // AudioRecord can fall back to the handset before a routing callback or
    // the next actor tick. Reject this very read and latch the loss until a
    // new explicit recording. Never authorize or bind a recorder on this thread.
    fun acceptsRead(source: AudioRecord): Boolean {
        val owner = observed
        if (owner == null) return matches(source, null)
        if (owner.lost.get()) return false
        if (source !== owner.recorder || !matches(source, owner.input)) {
            lose(owner)
            return false
        }
        return observed === owner && !owner.lost.get()
    }

    suspend fun duringCall(block: suspend () -> Unit) {
        manager.addOnModeChangedListener(main, this)
        try {
            manager.registerAudioRecordingCallback(this, Handler(Looper.getMainLooper()))
            try {
                // Do not displace an existing system call when opening a new one.
                verify(manager.mode != AudioManager.MODE_RINGTONE && available(), AUDIO_TAKEN_OVER)
                currentCoroutineContext().ensureActive()
                block()
            } finally {
                stopObservingInput()
                manager.unregisterAudioRecordingCallback(this)
            }
        } finally {
            manager.removeOnModeChangedListener(this)
        }
    }

    override fun onModeChanged(mode: Int) {
        if (mode in systemModes) takenOver()
    }

    override fun onRecordingConfigChanged(configs: List<AudioRecordingConfiguration>) {
        checkCapture()
    }

    fun available() = access() != CaptureAccess.TakenOver

    // Keep the first validated input as the reference throughout this recording,
    // including across a speaker/earpiece switch and a simultaneous key rotation.
    fun boundInput(): Int? = captureModule?.let(ChirpAudioDeviceRoutes::recordingSource)?.let(::observeInput)

    fun observeInput(source: AudioRecord): Int? {
        if (source.recordingState != AudioRecord.RECORDSTATE_RECORDING) return null
        val owner = observed
        if (owner != null) return owner.input.takeIf {
            source === owner.recorder && !owner.lost.get() && matches(source, it)
        }
        val route = source.routedDevice ?: return null
        if (!devices.value.acceptsInput(route.id, null, route.type)) return null
        source.addOnRoutingChangedListener(moved, Handler(Looper.getMainLooper()))
        observed = Binding(source, route.id)
        return route.id
    }

    // A diagnostic sample must never bind a recorder or change the input fence.
    val inputWasLost get() = observed?.lost?.get() != false
    fun observedInputMatches(): Boolean? {
        val owner = observed ?: return null
        return !owner.lost.get() && owner.recorder === captureModule?.let(ChirpAudioDeviceRoutes::recordingSource) &&
            matches(owner.recorder, owner.input)
    }

    fun stopObservingInput() {
        val old = observed
        observed = null
        runCatching { old?.recorder?.removeOnRoutingChangedListener(moved) }
    }

    fun checkCapture(): Boolean {
        when (access()) {
            CaptureAccess.Available -> return true
            CaptureAccess.Silenced -> captureSilenced()
            CaptureAccess.TakenOver -> takenOver()
        }
        return false
    }

    private fun recordings() = manager.activeRecordingConfigurations.mapNotNull {
        if (it.clientAudioSource in microphoneSources) MicrophoneSession(it.clientAudioSessionId, it.isClientSilenced) else null
    }

    // Read-only check for the first buffer on an already established input.
    // The main actor alone may invoke the takeover callbacks or change routes.
    fun permitsRecording(session: Int): Boolean {
        return !manager.isMicrophoneMute &&
            captureAccess(recordings(), session, session, manager.mode in systemModes) == CaptureAccess.Available
    }

    private fun access(): CaptureAccess {
        // A queued start/stop notification can outlive its recorder. Compare a fresh snapshot with
        // WebRTC's session, retaining its ID while Android finishes removing a stopped recording.
        val recorder = captureModule?.let(ChirpAudioDeviceRoutes::recordingSource)
        val session = recorder?.audioSessionId?.takeIf { it > 0 }
        if (session != null) lastCaptureSession = session
        val current = if (recorder?.recordingState == AudioRecord.RECORDSTATE_RECORDING) session else null
        return captureAccess(recordings(), current, lastCaptureSession, manager.mode in systemModes)
    }

    fun playoutFailed() {
        if (available()) playbackInterrupted() else takenOver()
    }

    private companion object {
        val systemModes = buildSet {
            add(AudioManager.MODE_IN_CALL)
            add(AudioManager.MODE_CALL_REDIRECT)
            if (Build.VERSION.SDK_INT >= 36 && Build.VERSION.SDK_INT_FULL >= Build.VERSION_CODES_FULL.BAKLAVA_1) {
                add(AudioManager.MODE_ASSISTANT_CONVERSATION)
            }
        }
        val microphoneSources = setOf(AudioSource.DEFAULT, AudioSource.MIC, AudioSource.CAMCORDER,
            AudioSource.VOICE_RECOGNITION, AudioSource.VOICE_COMMUNICATION, AudioSource.UNPROCESSED,
            AudioSource.VOICE_PERFORMANCE)
    }
}
