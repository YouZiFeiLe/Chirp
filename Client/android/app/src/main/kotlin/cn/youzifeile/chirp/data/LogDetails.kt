package cn.youzifeile.chirp.data

import android.os.Build
import cn.youzifeile.chirp.BuildConfig
import cn.youzifeile.chirp.media.AudioPreset
import cn.youzifeile.chirp.media.MicBlock
import cn.youzifeile.chirp.media.MicProtection
import cn.youzifeile.chirp.media.MicrophoneBridge
import cn.youzifeile.chirp.media.RoundKind
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

internal enum class CallStage {
    admissionAccepted, groupStarted, mediaConnectStarted, mediaConnected, keysInstalled, activated,
    decryptionRecovery, firstRemoteDecryption, microphoneRequested, microphoneChanged,
    memberVolumeChanged, audioRouteChanged, audioInterrupted, audioResumed, leaving, cleanedUp, failed
}
internal enum class DiagnosticPhase { idle, connecting, securing, active, recovering, leaving }
internal enum class DiagnosticRoute { unknown, speaker, earpiece, wired, bluetooth, streaming }
internal enum class TrackEncryption { waiting, verified, decryptionFailed, failed }
internal enum class TrackQuality { unknown, excellent, good, poor, lost }
internal enum class MicAction {
    expect, checked, endpoints, endpoint, initialRefresh, state, open, rejected, mute, cancel, protectedInput, systemMute, silenced, interrupted,
    backgroundStop, permissionResult, captured, stopped, leaving
}
internal enum class SenderStep {
    publishing, rebinding, startingCapture, sample, recordingError, publicationMuted,
    unpublished, accessLost, inputLost, captureStalled, publishTimeout, captureTimeout, failed
}

internal data class DiagnosticAudio(val muted: Boolean, val listening: Boolean, val preset: AudioPreset, val route: DiagnosticRoute)
internal data class DiagnosticTrack(val muted: Boolean, val subscribed: Boolean, val subscriptionFailed: Boolean,
    val encryption: TrackEncryption, val quality: TrackQuality, val received: Long?, val lost: Long?,
    val jitterMS: Double?, val roundTripMS: Double?, val decryptionAgeMS: Long?)

/** Each payload is explicitly projected onto v1 columns/JSON on the writer thread. */
internal sealed interface LogDetails {
    fun json(errorCode: String? = null): JsonObject

    data class Network(val detail: NetworkDetail) : LogDetails {
        override fun json(errorCode: String?) = detail.json(errorCode)
    }

    data object Version : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("platform", "android")
            put("protocol", 6)
            put("profile", APPLICATION_PROFILE)
            if (validDiagnosticVersion(BuildConfig.VERSION_NAME, BuildConfig.CLIENT_BUILD)) {
                put("app_version", BuildConfig.VERSION_NAME)
                put("app_build", BuildConfig.CLIENT_BUILD)
            }
            put("os_version", Build.VERSION.RELEASE.takeIf { it.matches(Regex("""\d+(\.\d+)*""")) } ?: Build.VERSION.SDK_INT.toString())
        }
    }
    data class Screen(val visible: Boolean) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject { put("visible", visible) }
    }
    data class Dropped(val count: Long) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject { put("count", count) }
    }
    data class Capture(val rate: Int, val channels: Int, val denoising: Boolean) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("sample_rate_hz", rate); put("channels", channels); put("rnnoise", if (denoising) 1 else 0)
        }
    }
    data class Voice(val frames: Long, val total: Long, val maximum: Long) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject { put("frames", frames); put("total_ns", total); put("max_ns", maximum) }
    }
    data class Microphone(val action: MicAction, val block: MicBlock?, val phase: DiagnosticPhase,
        val revision: Long, val keys: Long, val round: RoundKind?, val permitted: Boolean,
        val foreground: Boolean, val service: Boolean, val bridge: MicrophoneBridge,
        val wanted: Boolean, val established: Boolean, val changing: Boolean, val on: Boolean,
        val held: Boolean, val systemMuted: Boolean, val source: MicProtection? = null,
        val route: DiagnosticRoute? = null, val muteKnown: Boolean? = null, val initialOutput: Boolean? = null,
        val endpointCount: Int? = null) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("action", action.name); block?.let { put("reason", it.name) }
            source?.let { put("source", it.name) }
            route?.let { put("route", it.name) }
            muteKnown?.let { put("muteKnown", it) }
            initialOutput?.let { put("initialOutputPending", it) }
            endpointCount?.let { put("endpoints", it) }
            put("phase", phase.name); put("microphoneRevision", revision); put("keyRevision", keys)
            put("activeRound", round != null); round?.let { put("roundKind", it.name) }
            put("mediaLeaseValid", permitted); put("foreground", foreground); put("microphoneService", service)
            put("bridge", bridge.name); put("wanted", wanted); put("established", established)
            put("changing", changing); put("on", on); put("held", held); put("systemMuted", systemMuted)
        }
    }
    data class MicrophoneSender(val step: SenderStep, val published: Boolean, val muted: Boolean,
        val recording: Boolean, val fresh: Boolean, val processing: Boolean, val bound: Boolean,
        val firstFrameAgeMS: Long?, val lastFrameAgeMS: Long?, val packetsDelta: Long? = null,
        val sameRecorder: Boolean? = null, val inputMatches: Boolean? = null, val sampleAgeMS: Long? = null,
        val service: Boolean? = null, val changingPreset: Boolean? = null, val handoff: Boolean? = null,
        val output: DiagnosticRoute? = null) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("step", step.name); put("published", published); put("muted", muted)
            put("recording", recording); put("freshAudio", fresh); put("processing", processing)
            put("senderBound", bound)
            sameRecorder?.let { put("sameRecorder", it) }
            inputMatches?.let { put("inputMatches", it) }
            sampleAgeMS?.let { put("lastSampleAgeMS", it) }
            service?.let { put("microphoneService", it) }
            changingPreset?.let { put("changingPreset", it) }
            handoff?.let { put("handoff", it) }
            output?.let { put("route", it.name) }
            firstFrameAgeMS?.let { put("firstEncryptedFrameAgeMS", it) }
            lastFrameAgeMS?.let { put("lastEncryptedFrameAgeMS", it) }
            packetsDelta?.let { put("packetsSentDelta", it) }
        }
    }
    data class Lifecycle(val stage: CallStage, val phase: DiagnosticPhase, val sequence: Long, val elapsed: Long,
        val transport: Long, val keys: Long, val audio: DiagnosticAudio) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("event", stage.name); put("phase", phase.name); put("sequence", sequence)
            put("elapsedMilliseconds", elapsed); put("transportGeneration", transport); put("keyRevision", keys)
            errorCode?.let { put("failure", it) }
            put("audio", buildJsonObject {
                put("microphoneMuted", audio.muted); put("listening", audio.listening)
                put("preset", audio.preset.name); put("route", audio.route.name)
            })
        }
    }
    data class Sample(val phase: DiagnosticPhase, val audio: DiagnosticAudio, val interrupted: Boolean,
        val lease: Long?, val tracks: List<DiagnosticTrack>) : LogDetails {
        override fun json(errorCode: String?) = buildJsonObject {
            put("schema", 1); put("phase", phase.name); put("microphoneMuted", audio.muted); put("listening", audio.listening)
            put("audioInterrupted", interrupted); put("route", audio.route.name); put("preset", audio.preset.name)
            put("mediaLeaseValid", lease != null && lease > 0); lease?.let { put("mediaLeaseRemainingMS", it) }
            put("tracks", buildJsonArray { tracks.forEachIndexed { index, t ->
                add(buildJsonObject {
                    put("number", index + 1); put("muted", t.muted); put("subscribed", t.subscribed)
                    put("subscriptionFailed", t.subscriptionFailed); put("encryption", t.encryption.name); put("quality", t.quality.name)
                    t.received?.takeIf { it >= 0 }?.let { put("packetsReceived", it) }
                    t.lost?.takeIf { it >= 0 }?.let { put("packetsLost", it) }
                    metric(t.jitterMS)?.let { put("jitterMS", it) }; metric(t.roundTripMS)?.let { put("roundTripMS", it) }
                    t.decryptionAgeMS?.takeIf { it >= 0 }?.let { put("lastDecryptionEventAgeMS", it) }
                })
            } })
        }
        private fun metric(value: Double?) = value?.takeIf { it.isFinite() && it >= 0 }?.coerceAtMost(600_000.0)
    }
}
