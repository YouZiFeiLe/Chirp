package cn.youzifeile.chirp.data

import android.media.AudioRecord
import cn.youzifeile.chirp.media.GroupSession
import cn.youzifeile.chirp.media.RoomAudioStatus
import cn.youzifeile.chirp.media.RoomMedia
import io.livekit.android.room.track.RemoteAudioTrack
import kotlinx.coroutines.*

internal class RotationGuest(
    val user: GatewayIntegrationTest.User,
    val reserve: suspend CoroutineScope.() -> GroupSession,
)

/** One real audio direction, three real group members. The guest has no media.
 * Membership changes require a fresh grant. Never apply the scheduled handoff's
 * no-gap requirement to an interval when transmission was intentionally closed. */
internal suspend fun verifyMemberRotations(
    guest: RotationGuest, a: GroupSession, b: GroupSession, sender: RoomMedia, listener: RoomMedia,
    signal: RotationSignal, input: () -> AudioRecord?, transmitting: () -> Boolean, healthy: () -> Unit,
    decoded: Timeline, output: Timeline, report: (String) -> Unit,
) = coroutineScope {
    val sink = energySink(decoded, synthetic = true)
    var observed: RemoteAudioTrack? = null
    fun follow(): Boolean {
        healthy()
        val track = listener.sdk().remoteParticipants.values.singleOrNull()?.trackPublications?.values?.singleOrNull()
            ?.takeIf { it.subscribed && !it.muted }?.track as? RemoteAudioTrack ?: return false
        if (track !== observed) {
            observed?.removeSink(sink)
            track.addSink(sink)
            observed = track
        }
        return track.enabled
    }

    suspend fun window(phase: String, members: Int, action: suspend () -> Unit) {
        val scheduled = phase == "trio"
        val initial = checkNotNull(b.active)
        val recorder = checkNotNull(input())
        val tx = checkNotNull(sender.tx())
        val rx = listener.inboundFrame()
        // A replacement binding needs its own initial arm.
        rx.firstFor(initial)
        val oldTrack = observed
        var arrived = 0L
        var installed = 0L
        var ready = 0L
        b.onSwitchDispatch = { if (arrived == 0L) arrived = it }
        b.afterRotationInstall = { installed = clockUs() }
        try {
            action()
            withTimeout(if (scheduled) 80_000 else 20_000) {
                while (true) {
                    val attached = follow()
                    if (b.active != null && initial != b.active && b.permitted && b.activeMembers.size == members) {
                        if (ready == 0L) ready = clockUs()
                        if (attached && a.active == b.active && a.permitted && transmitting() &&
                            listener.readyToListen() && listener.inboundFrame().sample()?.last?.let { it >= ready / 1000 } == true) break
                    }
                    delay(10)
                }
            }
            // Regular membership changes have no rotation-install callback.
            // Use local switch arrival as their origin and report grant readiness separately.
            val cut = if (scheduled) installed else arrived * 1000
            check(cut > 0 && arrived > 0 && (installed != 0L) == scheduled)
            val round = checkNotNull(b.active)
            while (clockUs() < cut + 5_250_000) {
                check(follow() && a.active == round && b.active == round && a.permitted && b.permitted && transmitting())
                delay(25)
            }
            val current = listener.inboundFrame()
            val same = rx === current && oldTrack === observed
            val restarted = input() !== recorder
            val continuous = !restarted && same && signal.minimumRms in 33..32768
            val encrypted = checkNotNull(sender.tx()?.sample()?.first)
            val received = if (rx === current) rx.firstFor(round) else checkNotNull(current.sample()?.first)
            val prior = if (rx === current) rx.lastBefore(round) else 0L
            val gap = if (prior > 0 && received >= prior) received - prior else -1
            val render = DeliveryWindow.measure(cut, continuous, decoded.effective { it > 32 })
            val play = DeliveryWindow.measure(cut, continuous, output.effective { it == 0 })
            fun ms(value: Long) = if (value <= 0) -1 else value - cut / 1000
            fun flag(value: Boolean) = if (value) 1 else 0
            report("capture-$phase continuous=${flag(continuous)} restart=${flag(restarted)} " +
                "changedReceiver=${flag(!same)} arrivedMs=${ms(arrived)} readyMs=${ms(ready / 1000)} " +
                "encryptedMs=${ms(encrypted)} receivedMs=${ms(received)} gapMs=$gap " +
                "${render.fields("decoded")} ${play.fields("written")}")
            check(tx.sample() == null && received > 0 && signal.minimumRms > 32)
            check(checkNotNull(current.sample()?.last) > cut / 1000 + 4_000)
            check(decoded.effective { it > 32 }.any { it > cut + 4_000_000 })
            check(output.effective { it == 0 }.any { it > cut + 4_000_000 })
            if (scheduled) {
                check(a.continuousFrom == initial && b.continuousFrom == initial && continuous)
                check(gap in 0..40 && render.longGaps == 0 && play.longGaps == 0)
            } else {
                check(a.continuousFrom == null && b.continuousFrom == null)
            }
        } finally {
            b.onSwitchDispatch = null
            b.afterRotationInstall = {}
        }
    }

    try {
        check(follow())
        delay(5_300)
        guest.reserve(this).use { c ->
            c.localAudio = { RoomAudioStatus(false, false).takeIf { c.permitted } }
            val refresh = launch {
                while (isActive) {
                    delay(18_000)
                    guest.user.refreshTrust(c)
                }
            }
            try {
                window("joined", 3) { c.start() }
                check(c.active == a.active && c.permitted)
                window("trio", 3) {}
                check(c.active == a.active && c.permitted)
                window("removed", 2) { c.withdraw() }
                check(c.stopped && !c.permitted && a.activeMembers.none { it.entry == c.place.entry })
            } finally { refresh.cancelAndJoin() }
        }
    } finally { observed?.removeSink(sink) }
}
