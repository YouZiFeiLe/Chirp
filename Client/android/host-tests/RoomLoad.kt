package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.media.*
import java.io.ByteArrayOutputStream
import java.io.FilterInputStream
import java.io.FilterOutputStream
import java.io.InterruptedIOException
import java.net.InetAddress
import java.net.Socket
import java.nio.file.Files
import javax.net.SocketFactory
import kotlin.coroutines.ContinuationInterceptor
import kotlinx.coroutines.*

/** Opt-in loopback fixture. Both test accounts, including their real outer
 * file requests, share one byte queue per direction below the TLS sockets. */
internal class RoomLoad : SocketFactory() {
    internal class Phase {
        val queue = Soak.Timings()
        val requests = Soak.Timings()
        val heartbeats = Soak.Timings()
    }
    private val phases = mutableListOf<Pair<String, Phase>>()
    var current: Phase? = null
        private set

    private class Lane {
        private var end = 0L
        @Volatile var bytes = 0L
            private set
        @Volatile var enabled = false

        fun charge(n: Int) {
            if (n <= 0 || !enabled) return
            val due = synchronized(this) {
                bytes += n
                end = maxOf(end, System.nanoTime()) + n * 1_000_000_000L / (128 * 1024)
                end
            }
            // Only this network worker waits. Smaller reads by TLS or HTTP/2
            // cannot charge the same bytes a second time.
            while (true) {
                val wait = due - System.nanoTime()
                if (wait <= 0L) return
                try { Thread.sleep(wait / 1_000_000, (wait % 1_000_000).toInt()) }
                catch (_: InterruptedException) { throw InterruptedIOException() }
            }
        }
    }
    private val up = Lane()
    private val down = Lane()

    override fun createSocket(): Socket = object : Socket() {
        override fun getInputStream() = object : FilterInputStream(super.getInputStream()) {
            override fun read(): Int = super.read().also { if (it >= 0) down.charge(1) }
            override fun read(b: ByteArray, off: Int, len: Int): Int = super.read(b, off, len).also(down::charge)
        }

        override fun getOutputStream() = object : FilterOutputStream(super.getOutputStream()) {
            override fun write(b: Int) { up.charge(1); out.write(b) }
            override fun write(b: ByteArray, off: Int, len: Int) { up.charge(len); out.write(b, off, len) }
        }
    }
    override fun createSocket(host: String, port: Int): Socket = error("Use the isolated gateway")
    override fun createSocket(host: InetAddress, port: Int): Socket = error("Use the isolated gateway")
    override fun createSocket(host: String, port: Int, local: InetAddress, bind: Int): Socket = error("No bind")
    override fun createSocket(host: InetAddress, port: Int, local: InetAddress, bind: Int): Socket = error("No bind")

    private suspend fun phase(name: String, clock: () -> Long, work: suspend () -> Unit) {
        val start = clock()
        val sent = up.bytes
        val received = down.bytes
        val p = Phase()
        current = p
        try { work() } finally {
            current = null
            phases.add("phase=$name ms=${clock() - start} up=${up.bytes - sent} down=${down.bytes - received}" to p)
        }
    }

    // Attribute a request to its start even if it crosses into the next phase.
    fun report() {
        for ((label, p) in phases) println("OBS load $label " + p.queue.stats("queue") + " " +
            p.requests.stats("permit") + " " + p.heartbeats.stats("beat"))
    }

    suspend fun transfer(a: GroupSession, b: GroupSession, clock: () -> Long) = coroutineScope {
        val actor = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val dir = Files.createTempDirectory("chirp-load-").toRealPath().toFile()
        val sender = AttachmentLease(dir.resolve("send").apply { check(mkdir()) })
        val receiver = AttachmentLease(dir.resolve("receive").apply { check(mkdir()) })
        val upload = AttachmentTransport(a.api, a.place)
        val download = AttachmentTransport(b.api, b.place)
        val audience = checkNotNull(a.audience)
        val before = b.received
        val data = randomBytes(3 * RECORD_SIZE + 13)
        val files = mutableListOf<AttachmentInfo>()
        suspend fun authorize(group: GroupSession, transport: AttachmentTransport) = withContext(actor) {
            while (true) {
                if (group.stopped) invalid(group.ending.cause?.code ?: "GROUP_STATE_CHANGED")
                verify(group.api.isOpen, "TUNNEL_CLOSED")
                val policy = if (group.permitted) group.transferPolicy else AttachmentPolicy.Paused
                transport.bandwidth.policy = policy
                if (policy != AttachmentPolicy.Paused) break
                delay(50)
            }
            check(group.audience == audience)
        }
        suspend fun send() {
            val draft = AttachmentInfo(audience, randomBytes(16).hex(), a.place.room, a.place.entry,
                "load.bin", "application/octet-stream", data.size.toLong(), "0".repeat(96), false)
            randomBytes().using { sender.register(AttachmentDescriptor(draft, it, null), false) }
            val info = AttachmentCrypto.encrypt(draft, sender, data.inputStream()) {}
            check(upload.reserve(info, checkNotNull(a.active)).delivery?.pending == 1)
            sender.descriptor(info).use { it.packet().using { packet -> a.send(audience, packet, true) } }
            withTimeout(5000) { while (!receiver.contains(info.id)) delay(10) }
            upload.upload(info, sender, { authorize(a, upload) }) {}
            files.add(info)
        }
        suspend fun receive(info: AttachmentInfo) {
            download.download(info, receiver, { authorize(b, download) }) {}
            val plain = ByteArrayOutputStream()
            AttachmentCrypto.decrypt(info, receiver, consume = { plain.write(it) })
            check(plain.toByteArray().contentEquals(data))
            check(download.received(info).state.uploaded)
        }
        try {
            b.received = { author, file, payload ->
                check(file && author.entry == a.place.entry)
                AttachmentDescriptor.open(payload, audience, b.place.room, author.entry).use { receiver.register(it, true) }
            }
            up.enabled = true
            down.enabled = true
            phase("idle", clock) { delay(5000) }
            phase("upload", clock) { repeat(4) { send() } }
            coroutineScope {
                // Four callers exercise the transport budget directly. The UI
                // continues to allow only two downloads in a single room.
                val downloads = files.toList().map { info -> async { receive(info) } }
                phase("download", clock) {
                    delay(8_000)
                    check(downloads.all { it.isActive })
                }
                phase("duplex", clock) {
                    repeat(2) { send() }
                    downloads.awaitAll()
                }
                phase("finish", clock) {
                    files.takeLast(2).map { info -> async { receive(info) } }.awaitAll()
                    files.forEach { check(upload.state(it).delivery == DeliveryCount(0, 1, 0)) }
                }
            }
            val expectedBytes = data.size.toLong() * files.size
            check(files.size == 6 && up.bytes >= expectedBytes && down.bytes >= expectedBytes)
            println("PASS load validated=${files.size} plainBytes=$expectedBytes")
        } finally {
            up.enabled = false
            down.enabled = false
            b.received = before
            sender.close()
            receiver.close()
            check(dir.deleteRecursively())
        }
    }
}
