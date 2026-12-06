package cn.youzifeile.chirp.data

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Pipe
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

class DirectoryStreamParityTest {
    @Test fun timeAndMaintenanceCannotBeOmittedFromTheWire() {
        val full = wireJson.encodeToJsonElement(Directory.serializer(),
            Directory("a".repeat(48), 1UL, emptyList(), emptyList(), serverTime = 100)).jsonObject
        for (field in listOf("server_time", "maintenance")) {
            assertThrows(IllegalArgumentException::class.java) {
                wireJson.decodeFromJsonElement(Directory.serializer(), JsonObject(full - field))
            }
        }
    }

    @Test fun snapshotAlreadyInFlightCannotReopenAfterARefusal() = runBlocking {
        val reading = CompletableDeferred<Unit>()
        val resume = CountDownLatch(1)
        val count = AtomicInteger()
        val stream = Pipe(4096)
        val room = RoomInfo("main", "Main", false, true, GROUP_PROTOCOL, 0, "available", emptyList(), "Main room")
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val body = when (request.url.encodedPath) {
                "/v1/events" -> stream.source.buffer().asResponseBody("text/event-stream".toMediaType())
                "/v1/state" -> {
                    val revision = count.incrementAndGet()
                    val window = if (revision == 1) {
                        reading.complete(Unit)
                        check(resume.await(4, TimeUnit.SECONDS))
                        Maintenance.Off
                    } else Maintenance(1, true, 100, 200)
                    wireJson.encodeToString(Directory("a".repeat(48), revision.toULong(), listOf(room), emptyList(),
                        serverTime = 150, maintenance = window)).toResponseBody("application/json".toMediaType())
                }
                else -> error("Unexpected directory request")
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("OK").code(200).body(body).build()
        })
        val origin = "https://example.test/".toHttpUrl()
        val session = SessionRepository(ServerConnection(origin, origin, origin, null, origin, origin, origin, origin, room.id, null),
            Login("credential", "identity", "Fixture", nowSeconds() + 600), http)
        val output = Channel<Directory>(Channel.UNLIMITED)
        val reader = launch { session.followDirectory().filterNotNull().collect { output.send(it) } }
        try {
            withTimeout(4000) { reading.await() }
            session.refreshAfter(ChirpException("MAINTENANCE_ACTIVE", 503))
            resume.countDown()
            assertTrue(withTimeout(4000) { output.receive() }.maintenance.active)
            assertTrue(session.maintenanceActive.value)
            assertEquals(2, count.get())
        } finally {
            resume.countDown()
            stream.sink.close()
            reader.cancelAndJoin()
        }
    }

    @Test fun roomDescriptionsAreRequiredAndVerbatimOnTheWire() {
        val room = wireJson.parseToJsonElement("""{
            "room_id":"main","display_name":"Main room","password_required":false,"is_default":true,
            "key_protocol":"$GROUP_PROTOCOL","max_participants":0,"media_status":"available","participants":[]
        }""").jsonObject
        fun decode(fields: JsonObject) = wireJson.decodeFromJsonElement(RoomInfo.serializer(), fields).description

        assertThrows(kotlinx.serialization.SerializationException::class.java) { decode(room) }
        assertThrows(kotlinx.serialization.SerializationException::class.java) {
            decode(JsonObject(room + ("description" to JsonNull)))
        }
        for (value in listOf("一个房间，几个朋友，随时聊聊。", " 🎵\n<朋友> %@ **歌单** ")) {
            assertEquals(value, decode(JsonObject(room + ("description" to JsonPrimitive(value)))))
        }
    }

    @Test fun directoryLoadsOnConnectRefreshesOnStateEventsAndKeepsTheLastGoodRevisionWhileStale() = runBlocking {
        val requests = AtomicInteger()
        val eventConnections = AtomicInteger()
        val listening = CountDownLatch(1)
        val firstStream = Pipe(4096)
        val events = firstStream.sink.buffer()
        val room = RoomInfo("main", "Main room", false, true, GROUP_PROTOCOL, 0, "available", emptyList(), "Main room description")
        val garden = room.copy(id = "garden", name = "Garden", isDefault = false, description = "Meet in the garden.")
        val updatedDescription = "周五听歌 🎵\n欢迎带上朋友。"
        val serverID = "a".repeat(48)
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val body = when (request.url.encodedPath) {
                "/v1/events" -> {
                    listening.countDown()
                    if (eventConnections.incrementAndGet() == 1)
                        firstStream.source.buffer().asResponseBody("text/event-stream".toMediaType())
                    else "".toResponseBody("text/event-stream".toMediaType())
                }
                "/v1/state" -> {
                    if (!listening.await(3, TimeUnit.SECONDS)) throw java.io.IOException("SSE was never opened")
                    val attempt = requests.incrementAndGet()
                    val revision = when (attempt) { 1, 2 -> 7UL; 3 -> 8UL; 4 -> 4UL; else -> 9UL }
                    val window = if (revision == 7UL) Maintenance(2, true, 100, 200) else Maintenance(3, false, 0, 0)
                    val main = when (revision) {
                        8UL -> room.copy(description = updatedDescription)
                        9UL -> room.copy(description = "一个房间，几个朋友，随时聊聊。")
                        else -> room
                    }
                    wireJson.encodeToString(Directory(serverID, revision, listOf(main, garden), emptyList(),
                        serverTime = 1800000000L + attempt, maintenance = window)).toResponseBody("application/json".toMediaType())
                }
                else -> throw java.io.IOException("Unexpected " + request.url)
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("OK").code(200).body(body).build()
        })
        val origin = "https://example.test/".toHttpUrl()
        val session = SessionRepository(ServerConnection(origin, origin, origin, null, origin, origin, origin, origin, room.id, null),
            Login("credential", "identity", "Fixture", nowSeconds() + 600), http)
        val beforeWindow = session.newWorkGuard()
        session.refreshAfter(ChirpException("MAINTENANCE_ACTIVE", 503))
        assertTrue(session.maintenanceActive.value)
        assertThrows(ChirpException::class.java) { session.newWorkGuard() }
        val output = Channel<Directory>(Channel.UNLIMITED)
        val reader = launch { session.followDirectory().filterNotNull().collect { output.send(it) } }
        try {
            val initial = withTimeout(4000) { output.receive() }
            assertTrue(initial.fresh)
            assertEquals(7UL, initial.revision)
            assertEquals(listOf(room, garden), initial.rooms)
            assertTrue(session.maintenanceActive.value)
            // The refusal queued a complete read even before the stream was opened.
            assertEquals(initial.copy(serverTime = initial.serverTime + 1), withTimeout(4000) { output.receive() })
            assertTrue(session.maintenanceActive.value)
            assertEquals(1, eventConnections.get())
            events.writeUtf8("event: state\ndata: {\"server_id\":\"$serverID\",\"revision\":8}\n\n").flush()
            val refreshed = withTimeout(4000) { output.receive() }
            assertTrue(refreshed.fresh)
            assertEquals(8UL, refreshed.revision)
            assertFalse(session.maintenanceActive.value)
            assertEquals("MAINTENANCE_CHANGED", assertThrows(ChirpException::class.java) { beforeWindow() }.code)
            session.newWorkGuard().invoke()
            assertEquals(listOf(room.copy(description = updatedDescription), garden), refreshed.rooms)
            assertEquals(1, eventConnections.get())
            events.writeUtf8("event: unexpected\ndata: {}\n\n").close()
            withTimeout(6000) {
                var staleCount = 0
                while (true) {
                    val next = output.receive()
                    if (next.fresh) {
                        assertEquals(9UL, next.revision)
                        assertEquals(listOf(room.copy(description = "一个房间，几个朋友，随时聊聊。"), garden), next.rooms)
                        assertTrue(staleCount >= 2)
                        break
                    }
                    assertEquals(refreshed.copy(fresh = false), next)
                    staleCount++
                }
            }
            assertTrue(requests.get() >= 4)
        } finally {
            events.close()
            reader.cancelAndJoin()
        }
    }
}
