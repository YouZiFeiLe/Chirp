package cn.youzifeile.chirp.media

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder.AudioSource
import android.os.Handler
import android.os.Looper
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import livekit.org.webrtc.audio.ChirpAudioDeviceRoutes
import livekit.org.webrtc.audio.JavaAudioDeviceModule

internal const val AUDIO_TAKEN_OVER = "CLIENT_AUDIO_TAKEN_OVER"

/** Telecom owns playback focus. Observe the system call mode and the microphones actually receiving input. */
internal class RoomAudioMonitor(
    context: Context,
    private val playbackInterrupted: () -> Unit,
    private val takenOver: () -> Unit,
) : AudioManager.AudioRecordingCallback(), AudioManager.OnModeChangedListener {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val main = context.mainExecutor
    var captureModule: JavaAudioDeviceModule? = null
    private var lastCaptureSession: Int? = null

    suspend fun duringCall(block: suspend () -> Unit) {
        manager.addOnModeChangedListener(main, this)
        try {
            manager.registerAudioRecordingCallback(this, Handler(Looper.getMainLooper()))
            try {
                onModeChanged(manager.mode)
                checkMicrophone()
                currentCoroutineContext().ensureActive()
                block()
            } finally {
                manager.unregisterAudioRecordingCallback(this)
            }
        } finally {
            manager.removeOnModeChangedListener(this)
        }
    }

    override fun onModeChanged(mode: Int) {
        if (mode == AudioManager.MODE_RINGTONE || mode == AudioManager.MODE_IN_CALL ||
            mode == AudioManager.MODE_CALL_REDIRECT || mode == AudioManager.MODE_ASSISTANT_CONVERSATION) takenOver()
    }

    override fun onRecordingConfigChanged(configs: List<AudioRecordingConfiguration>) = checkMicrophone()

    private fun checkMicrophone() {
        // A queued start/stop notification can outlive its recorder. Compare a fresh snapshot with
        // WebRTC's session, retaining its ID while Android finishes removing a stopped recording.
        val recordings = manager.activeRecordingConfigurations
        val local = captureModule?.let(ChirpAudioDeviceRoutes::recordingSessionId)?.takeIf { it > 0 }
        if (local != null) lastCaptureSession = local
        val receiving = recordings.filter { !it.isClientSilenced && it.clientAudioSource in microphoneSources }
        if (receiving.isNotEmpty() && receiving.none { it.clientAudioSessionId == lastCaptureSession }) takenOver()
    }

    fun playoutFailed() {
        // Android can mix ordinary media with a call. It is evidence of contention only if our
        // player also failed. Chirp's tracks and room cues both use USAGE_VOICE_COMMUNICATION.
        if (manager.activePlaybackConfigurations.any { it.audioAttributes.usage in competingPlayback }) takenOver()
        else playbackInterrupted()
    }

    private companion object {
        val microphoneSources = setOf(AudioSource.DEFAULT, AudioSource.MIC, AudioSource.CAMCORDER,
            AudioSource.VOICE_RECOGNITION, AudioSource.VOICE_COMMUNICATION, AudioSource.UNPROCESSED,
            AudioSource.VOICE_PERFORMANCE)
        val competingPlayback = setOf(AudioAttributes.USAGE_MEDIA, AudioAttributes.USAGE_GAME,
            AudioAttributes.USAGE_ASSISTANT, AudioAttributes.USAGE_ALARM, AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
    }
}
