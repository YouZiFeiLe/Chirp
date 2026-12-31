package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import org.junit.Assert.*
import org.junit.Test

class MicrophoneDiagnosticsTest {
    @Test fun deltasRequireSameConsentAttemptAndStreamAndNeverGoNegative() {
        val samples = SenderPackets()
        val owner = MicrophoneRequest.Attempt("private-round")
        val retry = MicrophoneRequest.Attempt("private-round")
        assertNull(samples.delta(1, owner, "first", 120))
        assertEquals(0L, samples.delta(1, owner, "first", 120))
        assertEquals(17L, samples.delta(1, owner, "first", 137))
        assertNull(samples.delta(1, retry, "first", 140))
        assertNull(samples.delta(1, retry, "second", 145))
        assertNull(samples.delta(1, retry, "second", 3))
        assertNull(samples.delta(3, retry, "second", 5))
        assertNull(samples.delta(3, retry, null, null))
        assertNull(samples.delta(3, retry, "second", 10))
        assertEquals(2L, samples.delta(3, retry, "second", 12))
        assertNull(samples.delta(0, retry, "second", 14))
    }

    @Test fun exportsOnlyLocalStateAndRelativeSenderMeasurements() {
        val action = LogDetails.Microphone(MicAction.rejected, MicBlock.staleButton,
            DiagnosticPhase.recovering, 9L, 2L, null, false, false, true, MicrophoneBridge.Service,
            true, true, false, false, false, false).json()
        assertEquals("\"staleButton\"", action["reason"].toString())
        assertEquals("false", action["activeRound"].toString())
        assertFalse("roundKind" in action)
        assertEquals("true", action["microphoneService"].toString())
        val sender = LogDetails.MicrophoneSender(SenderStep.sample, true, false, true, true, true,
            true, 1000, 5, 0)
        assertEquals(setOf("step", "published", "muted", "recording", "freshAudio", "processing",
            "senderBound", "firstEncryptedFrameAgeMS", "lastEncryptedFrameAgeMS", "packetsSentDelta"),
            sender.json().keys)
        assertEquals("0", sender.json()["packetsSentDelta"].toString())
        val missing = sender.copy(firstFrameAgeMS = null, lastFrameAgeMS = null, packetsDelta = null).json()
        assertFalse("packetsSentDelta" in missing || "firstEncryptedFrameAgeMS" in missing ||
            "lastEncryptedFrameAgeMS" in missing)
    }
}
