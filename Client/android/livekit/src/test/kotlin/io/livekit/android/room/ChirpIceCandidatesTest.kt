package io.livekit.android.room

import livekit.org.webrtc.SessionDescription
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChirpIceCandidatesTest {
    private val udp = "candidate:1 1 UDP 123 192.0.2.1 7882 typ host"
    private val tcp = "candidate:2 1 tcp 456 192.0.2.1 7881 typ host tcptype passive"

    @Test
    fun trickleRequiresUdp() {
        assertTrue(isUdpCandidate(udp))
        assertTrue(isUdpCandidate(udp.lowercase()))
        assertFalse(isUdpCandidate(tcp))
        assertFalse(isUdpCandidate("candidate:3 1"))
    }

    @Test
    fun offersAndAnswersKeepUdpAndOtherAttributes() {
        val sdp = "v=0\r\na=$tcp\r\na=$udp\r\na=end-of-candidates\r\n"
        for (type in listOf(SessionDescription.Type.OFFER, SessionDescription.Type.ANSWER)) {
            val filtered = SessionDescription(type, sdp).udpOnly()
            assertEquals(type, filtered.type)
            assertEquals("v=0\r\na=$udp\r\na=end-of-candidates\r\n", filtered.description)
        }
    }
}
