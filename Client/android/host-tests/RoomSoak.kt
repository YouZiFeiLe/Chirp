package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.media.*
import kotlin.coroutines.ContinuationInterceptor
import kotlinx.coroutines.*

/** Real-time, isolated V6 control and JNI probes. No SFU, hardware or capture. */
internal class Soak(private val members: Int, val seconds: Int, val load: RoomLoad? = null) {
    init { require(members in 1..2 && seconds in 1..43200) }

    suspend fun run(http: ChirpHttp, first: ActiveAccount, admin: Administration, clock: () -> Long) {
        if (members == 1) return measure(listOf(first), clock)
        http.connect(first.api.site, first.api.generation).use { second ->
            generateRecoveryPassword().using { password ->
                val enrollment = Enrollment.register(second.core, "Cumulus", password)
                try {
                    enrollment.readBack(second.core, checkNotNull(enrollment.backup), password)
                    val other = enrollment.device
                    admin.confirm(admin.prepare(AdminAction.Decision(second.application(other, submit = true), true)))
                    val login = second.login(other, clockCheck = {})
                    other.application = null
                    val pins = Pins(Memory()).apply { remember(second.site, second.generation) }
                    val peer = ActiveAccount(second, other, login, pins, clock) { _, _ -> }
                    try {
                        peer.load()
                        first.refreshTrust()
                        measure(listOf(first, peer), clock)
                    } finally { peer.retire(retainDevice = false) }
                } finally { enrollment.close() }
            }
        }
    }

    // Keep fixed memory even overnight. Event callbacks can return on IO
    // while permit and switch observations are confined to the room actor.
    internal class Timings {
        private val bins = LongArray(3001)
        private var count = 0L
        private var maximum = 0L

        @Synchronized fun add(ms: Long) {
            bins[ms.coerceIn(0, 3000).toInt()]++
            maximum = maxOf(maximum, ms)
            count++
        }

        @Synchronized fun stats(label: String, margin: Boolean = false): String {
            fun percentile(q: Int): Int {
                if (count == 0L) return -1
                var sum = 0L
                return bins.indexOfFirst { sum += it; sum * 100 >= count * q }
            }
            return if (margin) "margins=$count oldP1MS=${percentile(1)} oldP5MS=${percentile(5)} " +
                "under300=${(0 until 300).sumOf { bins[it] }}"
            else "${label}Count=$count ${label}P99MS=${percentile(99)} ${label}MaxMS=${if (count == 0L) -1 else maximum}"
        }
    }

    private suspend fun measure(accounts: List<ActiveAccount>, clock: () -> Long) = coroutineScope {
        val actor = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val rooms = mutableListOf<GroupSession>()
        val monitors = mutableListOf<Job>()
        val failure = CompletableDeferred<Exception>()
        var permits = 0
        var beats = 0
        var rotations = 0
        var checked = 0
        var errors = 0
        var cancellations = 0
        val queue = Timings()
        val events = Timings()
        val margin = Timings()
        val switches = Timings()
        fun summary() = "members=$members permits=$permits beats=$beats rotations=$rotations voiceChecks=$checked " +
            "errors=$errors cancelled=$cancellations " + queue.stats("queue") + " " + events.stats("event") +
            " " + switches.stats("switch") + " " + margin.stats("old", margin = true)
        fun ready() = rooms.all { it.permitted && it.activeMembers.size == rooms.size && it.active == rooms.first().active }
        suspend fun checkFailure() { if (failure.isCompleted) throw failure.await() }
        try {
            for (account in accounts) {
                val base = account.api
                val api = object : Gateway by base {
                    override suspend fun post(path: String, body: Fields): Any? {
                        if (path != "/room/heartbeat") return base.post(path, body)
                        val stage = load?.current
                        val start = clock()
                        try { return base.post(path, body).also { beats++ } }
                        finally { stage?.heartbeats?.add(clock() - start) }
                    }
                    override suspend fun events(path: String, body: Fields, receive: suspend (Fields) -> Unit): Nothing =
                        base.events(path, body) { event ->
                            val start = clock()
                            receive(event)
                            // Includes the return dispatch, an upper bound on time to apply.
                            if (path == "/room/events") events.add(clock() - start)
                        }

                    override suspend fun request(path: String, wire: ByteArray, intent: String?): Reply {
                        if (path != "/room/group/permit") return base.request(path, wire, intent)
                        val probe = checkNotNull(currentCoroutineContext()[ControlProbe])
                        val stage = load?.current
                        permits++
                        try {
                            val reply = base.request(path, wire, intent)
                            if (reply.status !in 200..299) errors++
                            return reply
                        } catch (e: CancellationException) {
                            cancellations++
                            throw e
                        } catch (e: Exception) {
                            errors++
                            throw e
                        } finally {
                            stage?.requests?.add(clock() - probe.started)
                            probe.queuedMS?.let { queue.add(it); stage?.queue?.add(it) }
                        }
                    }
                }
                val place = api.reserve(api.preflight("friends", ""))
                val room = GroupSession(api, place, account.local, account.trust(), clock, this, actor)
                rooms.add(room)
                account.roomDevices = room::protectedDevices
                account.trustChanged = room::updateTrust
                monitors += account.monitor(this) { failure.complete(it) }
                room.failed = { failure.complete(it) }
                var arrived: Long? = null
                room.onSwitchDispatch = { arrived = it }
                room.afterRotationInstall = {
                    rotations++
                    arrived?.let { switches.add(clock() - it) }
                    arrived = null
                }
                var oldRound: String? = null
                var oldLease: Long? = null
                room.permitSampled = {
                    oldRound = room.active
                    oldLease = room.lease
                }
                room.changed = {
                    // First observable publication of a replacement deadline in
                    // the same round. Omit the first grant and clamped renewals.
                    val prior = oldLease
                    if (prior != null && (room.active != oldRound || room.lease != prior)) {
                        oldLease = null
                        if (room.active == oldRound && (room.lease ?: 0) > prior) margin.add(prior - clock())
                    }
                }
                room.localAudio = { RoomAudioStatus(false, true) }
                room.start()
                withTimeout(15_000) { while (!ready()) { checkFailure(); delay(25) } }
            }
            val start = clock()
            var report = start + 60_000
            var voice = start
            val transfers = load?.let { link -> async { link.transfer(rooms.first(), rooms.last(), clock) } }
            while (clock() - start < seconds * 1000L && transfers?.isCompleted != true) {
                checkFailure()
                val now = clock()
                if (now >= report) {
                    println("OBS room soak elapsedSeconds=${(now - start) / 1000} ${summary()}")
                    report = now + 60_000
                }
                if (members == 2 && now >= voice && ready() && rooms.all { (it.lease ?: 0) - now > 1000 }) {
                    checkVoice(rooms.first(), rooms.last())
                    checkVoice(rooms.last(), rooms.first())
                    checked += 2
                    voice = now + 5000
                }
                delay(250)
            }
            if (transfers != null) {
                check(transfers.isCompleted) { "Room load exceeded the time limit" }
                transfers.await()
            }
            withTimeout(5000) { while (!ready()) { checkFailure(); delay(25) } }
            checkFailure()
            check(permits > 0 && beats > 0 && (members == 1 || checked > 0))
        } finally {
            monitors.forEach { it.cancel() }
            val first = rooms.mapNotNull { it.ending.cause }.minByOrNull { it.at }
            try { rooms.asReversed().forEach { it.withdraw() } }
            finally {
                load?.report()
                if (first != null) println("OBS stopped source=${first.source} ${summary()}")
            }
        }
        if (load == null) println("PASS room soak seconds=$seconds ${summary()}")
        else println("PASS room load ${summary()}")
    }
}
