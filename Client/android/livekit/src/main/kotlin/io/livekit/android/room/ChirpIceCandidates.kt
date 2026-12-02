package io.livekit.android.room

import livekit.org.webrtc.SessionDescription

internal fun isUdpCandidate(candidate: String): Boolean =
    candidate.split(' ', limit = 4).getOrNull(2).equals("udp", ignoreCase = true)

// Apply the same policy to candidates embedded in either a remote offer or an answer.
internal fun SessionDescription.udpOnly(): SessionDescription {
    val sdp = description.lineSequence()
        .filter { !it.startsWith("a=candidate:") || isUdpCandidate(it) }
        .joinToString("\r\n")
    return SessionDescription(type, sdp)
}
