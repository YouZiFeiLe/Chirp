package cn.youzifeile.chirp.data

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class AttachmentDownloadTest {
    private val origin = "https://fixture.example".toHttpUrl()
    private val room = RoomInfo("room", "Room", false, false, GROUP_PROTOCOL, 0, "available", emptyList())
    private val entry = Admission(room, "entry", "self", 10000, "wss://fixture.example", MediaAccess("", 10000))
    private val data = ByteArray(NETWORK_CHUNK) { (it % 251).toByte() }
    private val info = AttachmentInfo(id = "a".repeat(32), roomID = room.id, sender = entry.identity, name = "video",
        mimeType = "video/mp4", size = data.size.toLong(), digest = "0".repeat(64))

    private fun transport(http: ChirpHttp): AttachmentTransport {
        val connection = ServerConnection(origin, origin, origin, null, origin, origin, origin, origin, room.id, null)
        return AttachmentTransport(SessionRepository(connection, Login("credential", "identity", "test", 10000), http), entry)
    }

    private fun response(request: Request, bytes: ByteArray, contentRange: String? = null): Response =
        Response.Builder().request(request).protocol(Protocol.HTTP_1_1).message("OK")
            .code(if (contentRange == null) 200 else 206).body(bytes.toResponseBody())
            .apply { if (contentRange != null) header("Content-Range", contentRange) }.build()

    @Test fun slowDownlinkCanRenewMediaLeaseDuringAChunk() = runBlocking {
        val downlink = ReentrantLock(true)
        val firstDownload = CompletableDeferred<Unit>()
        val renewalPending = CountDownLatch(1)
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            if (request.url.encodedPath == "/lease") {
                renewalPending.countDown()
                downlink.withLock { response(request, "{}".encodeToByteArray()) }
            } else {
                val range = request.header("Range")?.removePrefix("bytes=")?.split("-")
                val first = range?.first()?.toInt() ?: 0
                val last = range?.last()?.toInt() ?: data.lastIndex
                downlink.withLock {
                    if (firstDownload.complete(Unit)) check(renewalPending.await(5, TimeUnit.SECONDS))
                    // A 320 KiB/s FIFO downlink drains a full protocol chunk in 3.2 seconds.
                    Thread.sleep((last - first + 1) * 1000L / (320 * 1024))
                }
                response(request, data.copyOfRange(first, last + 1), range?.let { "bytes $first-$last/${data.size}" })
            }
        })
        val download = async(Dispatchers.Default) { transport(http).downloadChunk(info, 0, data.size) {} }
        withTimeout(5000) { firstDownload.await() }
        withTimeout(2500) {
            http.json(Request.Builder().url(origin.resolve("/lease")!!).build(), operation = LogEvent.mediaLease)
        }
        assertArrayEquals(data, download.await())
    }

    @Test fun legacyServerReturnsEachWholeChunkOnce() = runBlocking {
        val ranges = mutableListOf<String?>()
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            ranges.add(chain.request().header("Range"))
            response(chain.request(), data)
        })
        val transport = transport(http)
        repeat(2) { index -> assertArrayEquals(data, transport.downloadChunk(info, index, data.size) {}) }
        assertEquals(listOf("bytes=0-131071", null), ranges)
    }

    @Test fun mismatchedPartialResponseIsRejected() = runBlocking {
        val count = 128 * 1024
        val correct = "bytes 0-${count - 1}/${data.size}"
        for ((header, bodySize) in listOf("bytes 1-$count/${data.size}" to count, "bytes 0-${count - 1}/999" to count,
            correct to count - 1, correct to count + 1, null to count)) {
            val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
                response(chain.request(), ByteArray(bodySize), header)
            })
            val error = runCatching { transport(http).downloadChunk(info, 0, data.size) {} }.exceptionOrNull()
            assertEquals("ATTACHMENT_INTEGRITY", (error as? ChirpException)?.code)
        }
    }
}
