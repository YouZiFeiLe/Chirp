package cn.youzifeile.chirp.data

import java.io.IOException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import okhttp3.internal.http2.ErrorCode
import okhttp3.internal.http2.Header
import org.junit.Assert.*
import org.junit.Test

class AccountDeletionTest {
    private val mac = ByteArray(48) { 7 }

    @Test fun cleanupPreservesOtherAccountsAndSitePins() = runTest {
        val records = MemoryRecords()
        val pins = Pins(records)
        val api = TestGateway()
        val other = fixture.copy(origin = "https://elsewhere.test")
        pins.remember(fixture, api.generation)
        pins.commitDirectory(api, mapOf(alice.account to 8L, bob.account to 11L)) { Directory(emptyMap(), 100L) }
        pins.record(api, alice.account, alice.id, 9L, false, true)
        pins.record(api, bob.account, bob.id, 12L, false, true)
        val keys = listOf(fixture to alice, fixture to bob, other to alice).map { (site, owner) ->
            "trust/${site.key}/${owner.account}"
        }
        for (key in keys) records.set(key, mac)
        pins.forgetDeletedAccount(fixture, alice)
        assertEquals(History(), pins.history(fixture, alice.account))
        assertEquals(History(12, revoked = setOf(bob.id)), pins.history(fixture, bob.account))
        assertEquals(api.generation, pins.floor(fixture))
        assertNull(records.get(keys.first()))
        for (key in keys.drop(1)) assertArrayEquals(mac, records.get(key))
    }

    @Test fun challengeAndProofSendNoIdentifiersAndDiscardTheEncodedProof() = runTest {
        val challenge = ByteArray(1568) { 9 }
        val paths = mutableListOf<String>()
        lateinit var submitted: ByteArray
        val api = TestGateway { path, wire, intent ->
            paths += path
            assertNull(intent)
            if (path == "/account/delete/challenge") {
                assertArrayEquals(byteArrayOf(0xa0.toByte()), wire)
                Reply(200, challenge)
            } else {
                assertArrayEquals(Cbor.encode(fields("mac" to mac)), wire)
                submitted = wire
                Reply(200, null)
            }
        }
        assertArrayEquals(challenge, api.accountDeletionChallenge())
        assertEquals(DeletionReceipt.Deleted, api.submitAccountDeletion(mac))
        assertTrue(submitted.all { it == 0.toByte() })
        rejects { api.submitAccountDeletion(mac.copyOf(47)) }
        assertEquals(listOf("/account/delete/challenge", "/account/delete"), paths)
    }

    @Test fun invalidChallengeOrExplicitRefusalDoesNotPermitDeletion() = runTest {
        var reply = Reply(200, ByteArray(1567))
        val api = TestGateway { _, _, _ -> reply }
        rejects { api.accountDeletionChallenge() }
        reply = Reply(404, "NOT_FOUND")
        rejects("ACCOUNT_DELETION_UNAVAILABLE") { api.accountDeletionChallenge() }
        rejects("ACCOUNT_DELETION_UNAVAILABLE") { api.submitAccountDeletion(mac) }
        reply = Reply(409, "LAST_ADMIN")
        rejects("LAST_ADMIN") { api.submitAccountDeletion(mac) }
        reply = Reply(403, "LAST_ADMIN")
        rejects("CLIENT_HTTP_FAILURE") { api.submitAccountDeletion(mac) }
        reply = Reply(403, "DENIED")
        rejects("DENIED") { api.submitAccountDeletion(mac) }
    }

    @Test fun noRetryOnTimeoutTransportFailureOrAmbiguousResponse() = runTest {
        var posts = 0
        val api = TestGateway { _, _, _ ->
            when (++posts) {
                1 -> Reply(200, fields())
                2 -> Reply(204, null)
                3 -> Reply(500, "INTERNAL")
                4 -> throw IOException()
                else -> { delay(25_001); Reply(200, null) }
            }
        }
        repeat(5) {
            assertEquals(DeletionReceipt.Uncertain, api.submitAccountDeletion(mac))
            assertEquals(it + 1, posts)
        }
    }

    @Test fun onlyExactNullAndCleanEndStreamCountAsAReceipt() = runBlocking {
        val receipt = byteArrayOf(0xf6.toByte())
        TunnelPeer().use { peer ->
            val dial = async(start = CoroutineStart.UNDISPATCHED) { peer.connect() }
            peer.declaration().answer(200, profileWire)
            dial.await().use { api ->
                suspend fun verifyReply(expected: DeletionReceipt, send: (okhttp3.internal.http2.Http2Stream) -> Unit) {
                    val deletion = async(start = CoroutineStart.UNDISPATCHED) { api.submitAccountDeletion(mac) }
                    val stream = peer.next()
                    assertEquals("/account/delete", stream.takeHeaders(callerIsIdle = true)[":path"])
                    send(stream)
                    assertEquals(expected, deletion.await())
                }
                for (body in listOf(byteArrayOf(), receipt + 0, Cbor.encode(fields()))) {
                    verifyReply(DeletionReceipt.Uncertain) { it.answer(200, body) }
                }
                verifyReply(DeletionReceipt.Uncertain) {
                    it.answer(200, receipt, listOf(cborHeader, Header("content-length", "2")))
                }
                verifyReply(DeletionReceipt.Uncertain) {
                    it.writeHeaders(listOf(Header(":status", "0200"), cborHeader), false, false)
                    it.sink.write(okio.Buffer().write(receipt), 1L)
                    it.sink.close()
                }
                verifyReply(DeletionReceipt.Uncertain) {
                    it.answer(200, receipt, finish = false)
                    it.enqueueTrailers(okhttp3.Headers.headersOf("extra", "value"))
                    it.sink.close()
                }
                verifyReply(DeletionReceipt.Uncertain) {
                    it.answer(200, receipt, finish = false)
                    it.close(ErrorCode.CANCEL, null)
                }
                verifyReply(DeletionReceipt.Deleted) { it.answer(200, receipt) }
                assertTrue(peer.streams.isEmpty())
            }
        }
    }
}
