package cn.youzifeile.chirp.data

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.test.*
import okhttp3.internal.http2.ErrorCode
import okhttp3.internal.http2.Settings
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class StreamAdmissionTest {
    private val permit = "/room/group/permit"
    private val chat = "/room/group/chat"
    private val heartbeat = "/room/heartbeat"
    private val profile = "/profiles"
    private val body = Cbor.encode(fields())

    @Test fun firstStreamFailureIsObservedBeforeDispatchAndDoesNotTearDownSiblingStreams() = runBlocking {
        val paths = listOf("/events", "/room/events", "/files/events", "/room/signal")
        for (first in paths + listOf("local", "tunnel")) {
            TunnelPeer().use { peer ->
                val dial = async(start = CoroutineStart.UNDISPATCHED) { peer.connect() }
                peer.declaration().answer(200, profileWire)
                dial.await().use { session ->
                    val account = FirstEnd { 1L }
                    val room = FirstEnd { 1L }
                    val tasks = paths.associateWith { path ->
                        val observer = StreamFailure { cause ->
                            val code = cause.clientFailure().code
                            when {
                                !session.isOpen -> room.observe(account.observe(EndSource.tunnel, code))
                                path == "/events" -> room.observe(account.observe(EndSource.directoryStream, code))
                                path == "/room/events" -> room.observe(EndSource.roomStream, code)
                                path == "/room/signal" -> room.observe(EndSource.signal, code)
                            }
                        }
                        async(observer, start = CoroutineStart.UNDISPATCHED) {
                            runCatching {
                                if (path == "/room/signal") session.signal("friends", hexId(4), null, Channel()) {}
                                else session.events(path) {}
                            }
                        }
                    }
                    val opened = List(4) { peer.next() }.associateBy { it.takeHeaders(true)[":path"] }
                    if (first in paths) {
                        opened.getValue(first).close(ErrorCode.CANCEL, null)
                        assertTrue(withTimeout(3000) { tasks.getValue(first).await().isFailure })
                        assertTrue(session.isOpen)
                        assertTrue(tasks.filterKeys { it != first }.values.all { it.isActive })
                        if (first != "/events") assertNull(account.cause)
                        val check = async(start = CoroutineStart.UNDISPATCHED) { session.request("/me", body) }
                        peer.next().answer(200, body)
                        assertEquals(200, check.await().status)
                        if (first == "/files/events") assertNull(room.cause)
                    } else if (first == "local") {
                        room.observe(account.observe(EndSource.logout, local = true))
                    }
                    session.close()
                    withTimeout(3000) { tasks.values.awaitAll() }
                    assertEquals(when (first) {
                        "/events" -> EndSource.directoryStream
                        "/room/events" -> EndSource.roomStream
                        "/room/signal" -> EndSource.signal
                        "local" -> EndSource.logout
                        else -> EndSource.tunnel
                    }, room.cause?.source)
                }
            }
        }
    }

    @Test fun fourLongStreamsLeaveTwentyFourOrdinaryAndFourControlPositions() = runBlocking {
        TunnelPeer().use { peer ->
            val dial = async(start = CoroutineStart.UNDISPATCHED) { peer.connect() }
            peer.declaration().answer(200, profileWire)
            dial.await().use { session ->
                val streams = listOf("/events", "/room/events", "/files/events").map { path ->
                    launch(start = CoroutineStart.UNDISPATCHED) { session.events(path) {} }
                } + launch(start = CoroutineStart.UNDISPATCHED) {
                    session.signal("friends", hexId(5), null, Channel()) {}
                }
                repeat(4) { peer.next().takeHeaders(true) }
                fun short(path: String) = async(Dispatchers.Default, start = CoroutineStart.UNDISPATCHED) {
                    session.request(path, body)
                }
                val background = List(28) { short(profile) }
                val held = List(24) {
                    peer.next().also { stream ->
                        assertEquals(profile, stream.takeHeaders(true)[":path"])
                        assertArrayEquals(body, stream.source.buffer().readByteArray())
                    }
                }
                val paths = setOf(permit, heartbeat, "/room/group/accept", "/room/leave")
                val control = paths.map(::short)
                val urgent = List(4) { peer.next() }
                assertEquals(paths, urgent.map { it.takeHeaders(true)[":path"] }.toSet())
                assertEquals(4, session.traffic.snapshot().streams)
                urgent.forEach { it.answer(200, body) }
                withTimeout(3000) { control.awaitAll() }
                assertTrue(peer.streams.isEmpty())
                // A control response does not leak a position to the ordinary queue.
                held.forEach { it.answer(200, body) }
                repeat(4) { peer.next().answer(200, body) }
                withTimeout(3000) { background.awaitAll() }
                streams.forEach { it.cancel() }
                streams.joinAll()
                assertEquals(Traffic.Load(0, 0, 0, 0, false), session.traffic.snapshot())
                assertTrue(session.isOpen)
            }
        }
    }

    @Test fun negotiatedLimitAndQueuedChatRevalidationApplyToRealStreams() = runBlocking {
        TunnelPeer().use { peer ->
            peer.server.setSettings(Settings().apply { this[Settings.MAX_CONCURRENT_STREAMS] = 1 })
            val dial = async(start = CoroutineStart.UNDISPATCHED) { peer.connect() }
            peer.declaration().answer(200, profileWire)
            dial.await().use { session ->
                val first = async(start = CoroutineStart.UNDISPATCHED) { session.statusTargets(DirectoryVector.own) }
                val pending = peer.next()
                assertEquals("/status/targets", pending.takeHeaders(true)[":path"])
                var valid = true
                val guard = ChatSubmission(3000, { 0 }) { valid }
                val queued = async(guard, start = CoroutineStart.UNDISPATCHED) {
                    runCatching { session.request(chat, body) }
                }
                val priority = async(Dispatchers.Default, start = CoroutineStart.UNDISPATCHED) { session.request(permit, body) }
                assertTrue(peer.streams.isEmpty())
                valid = false
                first.cancelAndJoin()
                val grant = peer.next()
                assertEquals(permit, grant.takeHeaders(true)[":path"])
                grant.answer(200, body)
                assertEquals(200, priority.await().status)
                assertEquals("RECIPIENTS_CHANGED", (queued.await().exceptionOrNull() as ChirpException).code)
                assertTrue(peer.streams.isEmpty())
                assertTrue(session.isOpen)
            }
        }
    }

    @Test fun dropsCancelledWaitersAndReturnsAnAssignedSlotExactlyOnce() = runTest {
        val slots = StreamAdmission { testScheduler.currentTime }
        repeat(30) {
            slots.negotiated(0)
            val waiting = List(64) { launch { slots.run(profile) { fail() } } }
            runCurrent()
            rejects("BUSY") { slots.run(profile) { fail() } }
            val reserved = async { slots.run(permit) { 1 } }
            runCurrent()
            waiting.first().cancel()
            slots.negotiated(2) // one ordinary and one control grant, neither has resumed
            waiting.forEach { it.cancel() }
            assertEquals(1, reserved.await())
            waiting.joinAll()
            var live = 0
            val admissions = List(3) { launch { slots.run(profile) { live++; awaitCancellation() } } }
            runCurrent()
            assertEquals(2, live)
            slots.negotiated(1)
            admissions.first().cancelAndJoin()
            assertEquals(2, live)
            admissions[1].cancelAndJoin()
            runCurrent()
            assertEquals(3, live)
            admissions[2].cancelAndJoin()
        }
    }

    @Test fun smallLimitsFavorDeadlinesButAgeOrdinaryWorkAndRespectTheOriginalChatDeadline() = runTest {
        val slots = StreamAdmission { testScheduler.currentTime }
        slots.negotiated(0)
        val order = mutableListOf<String>()
        fun post(path: String, budget: Long) = launch { slots.run(path, budget = budget) { order.add(path) } }
        val old = post(profile, 30_000)
        advanceTimeBy(1050)
        val normal = post("/status", 8000)
        val beat = post(heartbeat, 1800)
        val urgent = post(permit, 40)
        val overdue = async { runCatching { slots.run(chat, budget = 10) { fail() } } }
        advanceTimeBy(11)
        assertEquals("RECIPIENTS_CHANGED", (overdue.await().exceptionOrNull() as ChirpException).code)
        slots.negotiated(1)
        joinAll(urgent, normal, beat, old)
        assertEquals(listOf(permit, profile, heartbeat, "/status"), order)
        slots.negotiated(0)
        val closed = async { runCatching { slots.run(heartbeat) { fail() } } }
        runCurrent()
        slots.close()
        assertEquals("TUNNEL_CLOSED", (closed.await().exceptionOrNull() as ChirpException).code)
        rejects("TUNNEL_CLOSED") { slots.run(chat) { fail() } }
    }
}
