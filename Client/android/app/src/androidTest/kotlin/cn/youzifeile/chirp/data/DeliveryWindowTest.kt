package cn.youzifeile.chirp.data

import org.junit.Assert.*
import org.junit.Test

class DeliveryWindowTest {
    private val cut = 10_000_000L
    private fun window(vararg offsets: Long, enabled: Boolean = true) =
        DeliveryWindow.measure(cut, enabled, offsets.asSequence().map { cut + it })

    @Test fun useOnlyEffectiveIntervalsOnBothSidesOfTheSameLocalCut() {
        assertEquals(DeliveryWindow(4, 2, 145_000), window(-5_000_001, -120_000, -20_001, -20_000, 80_000, 225_000, 5_000_000))
        assertEquals(DeliveryWindow(1, 0, 10_000), window(-10_000, 0))
        assertEquals(DeliveryWindow(1, 1, 5_000_000), window(-5_000_000, 0))
        assertEquals(0, window(-1, 1).missing)
    }

    @Test fun absentInputMuteClockResetOrMissingDeliveryIsNotAZeroGap() {
        for (result in listOf(window(), window(1), window(-100, -90), window(0, 1), window(-10, 5, 3),
            window(-10, 10, enabled = false), window(-5_000_001, 10))) {
            assertEquals(1, result.missing)
            assertEquals(DeliveryWindow(0, -1, -1), result)
        }
    }

    @Test fun firstSampleChangedTrackResetAndMissingCounterDoNotProduceDeltas() {
        val owner = Any()
        fun sample(count: Long, id: String = "a", track: Any = owner) =
            checkNotNull(MediaCounters.sample(track, id, mapOf("packetsSent" to count), muted = false))
        val stats = mapOf("packetsSent" to 5)
        assertNull(MediaCounters.sample(owner, "a", stats, muted = true))
        assertNull(MediaCounters.sample(owner, null, stats, muted = false))
        val first = sample(6)
        assertNull(first.since(null, "packetsSent"))
        assertNull(sample(7).since(first))
        assertNull(sample(7, "b").since(first, "packetsSent"))
        assertNull(sample(7, track = Any()).since(first, "packetsSent"))
        assertNull(sample(1).since(first, "packetsSent"))
        assertNull(sample(7).since(sample(-1), "packetsSent"))
        assertEquals(0L, checkNotNull(sample(6).since(first, "packetsSent")))
        assertEquals(4L, checkNotNull(sample(10).since(first, "packetsSent")))
    }
}
