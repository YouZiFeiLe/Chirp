package cn.youzifeile.chirp.data

/** Test-only. Count intervals between effective blocks on a single monotonic
 * clock. An empty or one-sided window cannot establish continuity at the cut. */
internal data class DeliveryWindow(val intervals: Int, val longGaps: Int, val longestUs: Long) {
    val missing get() = if (intervals == 0) 1 else 0

    fun fields(label: String) = "${label}Pairs=$intervals ${label}100=$longGaps ${label}MaxUs=$longestUs ${label}Missing=$missing"

    companion object {
        private val unavailable = DeliveryWindow(0, -1, -1)

        fun measure(cutUs: Long, continuous: Boolean, effectiveUs: Sequence<Long>): DeliveryWindow {
            if (!continuous || cutUs <= 0) return unavailable
            var previous = -1L
            var pairs = 0
            var gaps = 0
            var longest = 0L
            for (time in effectiveUs) {
                if (time !in cutUs - 5_000_000 until cutUs + 5_000_000) continue
                if (previous < 0) {
                    if (time >= cutUs) return unavailable
                } else {
                    val gap = time - previous
                    if (gap < 0) return unavailable
                    if (gap >= 100_000) gaps++
                    longest = maxOf(longest, gap)
                    pairs++
                }
                previous = time
            }
            return if (previous < cutUs) unavailable else DeliveryWindow(pairs, gaps, longest)
        }
    }
}

/** The sample is valid only for one unmuted publication and one stats object.
 * Never include either opaque identifier in test output. */
internal class MediaCounters private constructor(private val owner: Any, private val stream: String, private val values: Map<String, *>) {
    companion object {
        fun sample(owner: Any, stream: String?, values: Map<String, *>, muted: Boolean): MediaCounters? =
            if (muted || stream.isNullOrBlank()) null else MediaCounters(owner, stream, values)
    }

    fun since(before: MediaCounters?, key: String = "concealedSamples"): Long? {
        if (before == null || owner !== before.owner || stream != before.stream) return null
        val initial = (before.values[key] as? Number)?.toLong() ?: return null
        val now = (values[key] as? Number)?.toLong() ?: return null
        return if (initial < 0 || now < initial) null else now - initial
    }
}
