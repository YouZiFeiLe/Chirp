package cn.youzifeile.chirp.data

import android.os.Bundle
import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.media.EntryBinding
import cn.youzifeile.chirp.media.GroupMember
import cn.youzifeile.chirp.media.MediaGate
import cn.youzifeile.chirp.media.MediaPermit
import cn.youzifeile.chirp.media.MutualRoom
import cn.youzifeile.chirp.media.RoomTrust
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Assume.assumeNotNull
import org.junit.Test

class AuthorizationHistoryInteropTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val args = InstrumentationRegistry.getArguments()
    private val vault = IdentityVault(instrumentation.targetContext)
    private val fixture by lazy {
        assumeNotNull(args.getString("history_server"), args.getString("attachment_fixture"))
        parseObject(File(instrumentation.targetContext.getExternalFilesDir(null), args.getString("attachment_fixture")!!).readBytes())
    }
    private val clients get() = fixture.getValue("clients").jsonArray
    private val clock = AtomicLong(SystemClock.elapsedRealtime())
    private data class Reply(val cursor: Boolean, val changes: Boolean, val accounts: JsonArray, val bytes: Int) {
        val count get() = accounts.sumOf { it.jsonObject.getValue("records").jsonArray.size }
    }
    private val replies = mutableListOf<Reply>()
    private var snapshots = 0
    private var onSnapshot: (Interceptor.Chain) -> Response? = { null }
    private val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
        val request = chain.request()
        if (request.url.encodedPath != "/authorization/v5/snapshot") return@addInterceptor chain.proceed(request)
        snapshots++
        onSnapshot(chain)?.let { return@addInterceptor it }
        val response = chain.proceed(request)
        if (response.code == 200) {
            val bytes = response.peekBody(9L * 1024 * 1024).bytes()
            val envelope = parseObject(bytes)
            val payload = parseObject(envelope.text("payload").base64Bytes(1, 6 * 1024 * 1024))
            replies.add(Reply(request.header("Chirp-Authorization-Cursors") != null, "kind" in envelope,
                payload.getValue("accounts").jsonArray, bytes.size))
        }
        response
    })

    private suspend fun account(index: Int, storage: IdentityStorage = vault, onRevoked: () -> Unit = {}): AccountIdentity {
        val client = clients[index].jsonObject
        val local = LocalDevice(client.text("seed"), client.obj("device").decode())
        val connection = ServerRepository(http).discover(fixture.text("url"))
        val login = Login(client.text("credential"), client.text("identity").substringBeforeLast('.'),
            "Fixture", nowSeconds() + 3600, local.device)
        val session = SessionRepository(connection, login, http)
        return AccountIdentity(session, local, storage, fixture.text("authorization_key"), clock::get, onRevoked).also { session.accountIdentity = it }
    }

    private suspend fun history(account: AccountIdentity) =
        parseObject(requireNotNull(vault.read("history|${account.origin}")).encodeToByteArray())

    private suspend fun append(account: AccountIdentity, signer: LocalDevice, operation: String, target: String = ""): Checkpoint {
        val previous = history(account).obj("checkpoints").obj(account.local.device.accountKey).decode<Checkpoint>()
        val body = buildJsonObject {
            put("origin", account.origin); put("version", previous.version + 1); put("previous_hash", previous.hash)
            put("operation", operation); put("signer", signer.device.toWire()); put("target_key", target)
        }
        val msg = authorizationMessage(body, signer.device)
        val signature = signer.sign(msg)
        val event = JsonObject(body + ("signature" to JsonPrimitive(signature)))
        http.json(account.session.connection.authorizationBase.path("append").request().jsonPost(event).build(), setOf(204))
        return Checkpoint(previous.version + 1, signedDigest("Chirp authorization event digest v5", msg, signature))
    }

    private fun response(chain: Interceptor.Chain, status: Int, body: ByteArray = byteArrayOf()) =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("fixture")
            .body(body.toResponseBody()).build()

    @Test fun signedReadsAndRevocationSurviveStorageFailure() = runBlocking<Unit> {
        val legacy = args.getString("history_server") == "d670487"
        val peer = account(1)
        val owner = account(0)
        val root = owner.local.device.accountKey
        val device = owner.local.device
        val peerDevice = peer.local.device
        val roots = setOf(peerDevice.accountKey, root)
        peer.refresh()
        owner.refresh()
        val friend = SocialChange("trust", peer.session.login.memberID, peerDevice.accountKey, peerDevice.leaf, "Peer")
        peer.change(SocialChange("friend", owner.session.login.memberID, root, "", "Owner"))
        owner.change(friend)
        val original = history(owner)
        val oldPins = JsonObject(original.obj("checkpoints").mapValues { JsonObject(it.value.jsonObject - "receipt") })
        vault.write("history|${owner.origin}", buildJsonObject {
            put("checkpoints", oldPins); put("bans", original.getValue("bans"))
        }.toString())

        var failDenial = true
        val storage = object : IdentityStorage by vault {
            override suspend fun write(scope: String, contents: String) {
                if (scope == "history|${owner.origin}" && failDenial &&
                    root in parseObject(contents.encodeToByteArray()).obj("localRevocations")) throw IOException("fixture storage unavailable")
                vault.write(scope, contents)
            }
        }
        val signedOut = AtomicBoolean()
        val active = account(0, storage) { signedOut.set(true) }
        active.refresh(roots)
        val full = replies.last()
        assertFalse(full.cursor)
        assertFalse(full.changes)
        assertEquals(original.obj("checkpoints"), history(active).obj("checkpoints"))
        for (item in full.accounts) {
            val events = item.jsonObject.getValue("records").jsonArray.map { it.jsonObject.obj("event") }.filter { it.text("operation") == "social" }
            assertTrue(events.isNotEmpty())
            assertTrue(events.all { ("social" in it) == (item.jsonObject.text("root") == root) })
        }
        val seed = randomBytes(32)
        val child = LocalDevice(base64(seed), DeviceIdentity.issue(active.local.seed.base64Bytes(32), publicKey(seed), device))
        append(active, child, "enroll")
        active.refresh(roots)
        val added = replies.last()
        active.refresh(roots)
        val same = replies.last()
        assertTrue(added.cursor && same.cursor)
        assertEquals(!legacy, added.changes)
        assertEquals(!legacy, same.changes)
        assertEquals(if (legacy) full.count + 1 else 1, added.count)
        assertEquals(if (legacy) added.count else 0, same.count)
        if (!legacy) assertTrue(full.bytes > added.bytes && added.bytes > same.bytes)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("stream", "\nAndroid authorization records/bytes: full ${full.count}/${full.bytes}, " +
                "one new ${added.count}/${added.bytes}, unchanged ${same.count}/${same.bytes}\n")
        })
        val cold = account(0)
        cold.refresh(roots)
        assertFalse(replies.last().cursor)
        assertEquals(cold.view.value.devices.keys, active.view.value.devices.keys)
        assertTrue(child.device.leaf in active.view.value.devices)
        assertEquals(cold.view.value.friends, active.view.value.friends)
        assertTrue(active.trusted(friend.id, peerDevice))
        assertEquals(cold.authorizationHash(roots.toList()), active.authorizationHash(roots.reversed()))

        val until = active.deadline
        val pins = history(active)
        clock.addAndGet(1_000)
        val three = roots + publicKey(randomBytes(32))
        val lastBatch = snapshots + 2
        onSnapshot = { chain -> if (snapshots == lastBatch) response(chain, 503) else null }
        assertEquals(503, (runCatching { active.refresh(three) }.exceptionOrNull() as ChirpException).status)
        assertEquals(until, active.deadline)
        assertEquals(pins, history(active))
        for (status in listOf(204, 304, 429, 503)) {
            onSnapshot = { response(it, status) }
            assertTrue(runCatching { active.refresh(roots) }.isFailure)
            assertEquals(until, active.deadline)
        }
        onSnapshot = { throw IOException("fixture offline") }
        assertTrue(runCatching { active.change(friend.copy(operation = "untrust")) }.isFailure)
        assertFalse(active.trusted(friend.id, peerDevice))
        assertTrue(active.view.value.pending)
        onSnapshot = { null }
        active.refresh(roots)
        assertFalse(active.trusted(friend.id, peerDevice))
        assertFalse(active.view.value.pending)
        onSnapshot = { throw IOException("fixture offline") }
        assertTrue(runCatching { active.change(friend.copy(operation = "remove_friend", key = "")) }.isFailure)
        assertTrue(active.view.value.friends.isEmpty())
        onSnapshot = { null }
        active.refresh(roots)
        assertTrue(active.view.value.friends.isEmpty())
        active.change(friend.copy(operation = "friend", key = ""))
        val statusBefore = history(active)
        onSnapshot = { response(it, 409) }
        assertEquals("IDENTITY_HISTORY_CHANGED", (runCatching { active.refresh(roots) }.exceptionOrNull() as ChirpException).code)
        assertEquals(0L, active.deadline)
        assertEquals(statusBefore, history(active))

        val empty = account(2)
        val expireOn = snapshots + 2
        onSnapshot = { if (snapshots == expireOn) clock.addAndGet(60_001); null }
        assertEquals("AUTHORIZATION_STALE", (runCatching { empty.refresh(three) }.exceptionOrNull() as ChirpException).code)
        assertEquals(0L, empty.deadline)
        onSnapshot = { response(it, 200, ByteArray(9 * 1024 * 1024 + 1)) }
        assertEquals("INVALID_RESPONSE", (runCatching { empty.refresh() }.exceptionOrNull() as ChirpException).code)
        onSnapshot = { null }

        val session = active.session
        val self = GroupMember(session.login.identity, "Owner", "", "", null)
        val room = RoomInfo(session.connection.defaultRoom, "Fixture", false, false, GROUP_PROTOCOL, 0, "available", emptyList())
        val policy = MutualRoom(active.origin, room.id)
        val binding = EntryBinding(device, policy.origin, room.id, policy.trust, policy.hash, self.identity,
            base64(randomBytes(32)), base64(randomBytes(32)), nowSeconds(), nowSeconds() + 60)
        val roster = listOf(self.copy(binding = binding.copy(signature = active.local.sign(binding.message()))))
        val entry = Admission(room, "fixture", self.identity, nowSeconds() + 60, "", MediaAccess("", 0))
        RoomTrust(active, entry) {}.use { trust ->
            active.refresh(roots)
            trust.update(roster)
            assertTrue(trust.remaining(roster) > 0)
            active.refresh(roots)
            assertTrue(active.view.value.friends.isNotEmpty())
            onSnapshot = { throw IOException("fixture offline") }
            assertTrue(runCatching { active.revoke(child.device.leaf) }.isFailure)
            assertFalse(active.active(owner.session.login.memberID, child.device))
            assertTrue(active.blocked(owner.session.login.memberID, child.device))
            onSnapshot = { null }
            val before = history(active)
            val gate = MediaGate("fixture", { 0 }, clock::get) { active.deadline }
            gate.grant(MediaPermit("fixture", 3_000, clock.get() + 3_000))
            assertTrue(gate.maySend(0))
            val revoked = append(active, active.local, "revoke", device.leaf)
            assertEquals("IDENTITY_STORAGE_INVALID", (runCatching { active.refresh(roots) }.exceptionOrNull() as ChirpException).code)
            assertTrue(replies.last().cursor)
            assertFalse(replies.last().changes)
            assertFalse(active.view.value.synced)
            assertFalse(signedOut.get())
            assertTrue(active.view.value.friends.isEmpty())
            assertFalse(gate.maySend(0))
            assertNull(gate.receiveEpoch(0))
            assertEquals(0L, gate.remaining())
            assertEquals(0L, trust.remaining(roster))
            assertEquals(before, history(active))
            failDenial = false
            val requests = snapshots
            val loginAgain = account(0, storage) { signedOut.set(true) }
            assertEquals("IDENTITY_BLACKLISTED", (runCatching { loginAgain.refresh() }.exceptionOrNull() as ChirpException).code)
            assertTrue(signedOut.get())
            assertEquals(requests, snapshots)
            val after = history(loginAgain)
            val pin = after.obj("checkpoints").obj(root).decode<Checkpoint>()
            assertEquals(revoked, pin.copy(receipt = null))
            requireNotNull(pin.receipt).base64Bytes(32)
            assertTrue(JsonPrimitive(device.leaf) in after.obj("localRevocations").getValue(root).jsonArray)
            assertEquals(before.getValue("bans"), after.getValue("bans"))
        }
    }

    @Test fun deniesBeforeReadingOrEnrollingAfterProcessRestart() = runBlocking<Unit> {
        val denied = account(0)
        onSnapshot = { throw IOException("fixture offline") }
        assertEquals("IDENTITY_BLACKLISTED", (runCatching { denied.refresh(force = false) }.exceptionOrNull() as ChirpException).code)
        assertEquals(0, snapshots)
        assertTrue(denied.view.value.friends.isEmpty())
        assertFalse(denied.active(denied.session.login.memberID, denied.local.device))
        val member = denied.session.login.memberID
        vault.write(IdentitySetup.scope(denied.origin, member), wireJson.encodeToString(SetupRecord(active = denied.local)))
        assertEquals("IDENTITY_BLACKLISTED", (runCatching {
            IdentitySetup.activeForLogin(vault, denied.origin, member)
        }.exceptionOrNull() as ChirpException).code)
        val grant = IdentityGrant("setup_" + base64url(randomBytes(32)), member, "Fixture", denied.origin,
            denied.local.device.accountKey, nowSeconds() + 120)
        val setup = IdentitySetup(grant, base64url(randomBytes(32)), denied.session.connection, http, vault)
        setup.load()
        assertEquals("IDENTITY_BLACKLISTED", (runCatching { setup.finish({}) }.exceptionOrNull() as ChirpException).code)
        onSnapshot = { null }
        val peer = account(1)
        peer.refresh()
        assertTrue(peer.view.value.synced)
        assertFalse(replies.last().cursor)
        assertTrue(peer.blocked(denied.session.login.memberID, denied.local.device))
        checkColdReplay(peer, replies.last().accounts.single().jsonObject)
    }

    private suspend fun checkColdReplay(peer: AccountIdentity, full: JsonObject) {
        val known = history(peer)
        val authority = randomBytes(32)
        val pin = publicKey(authority)
        val records = full.getValue("records").jsonArray
        val last = records.last().jsonObject
        val changed = JsonObject(last + ("accepted_at" to JsonPrimitive(last.long("accepted_at") + 1)))
        var issued = maxOf(nowSeconds(), changed.long("accepted_at"))
        var projected = records.dropLast(1) + changed
        onSnapshot = { chain ->
            val request = parseObject(Buffer().apply { chain.request().body!!.writeTo(this) }.readByteArray())
            val nonce = request.text("nonce")
            val payload = buildJsonObject {
                put("protocol", 5); put("origin", peer.origin); put("nonce", nonce); put("issued_at", issued)
                put("accounts", JsonArray(listOf(JsonObject(full + ("records" to JsonArray(projected))))))
            }.toString().encodeToByteArray()
            val envelope = buildJsonObject {
                put("payload", base64(payload))
                put("signature", sign(authority, message("Chirp authorization snapshot v5", peer.origin, nonce, digest(payload))))
            }
            response(chain, 200, envelope.toString().encodeToByteArray())
        }
        fun cold() = AccountIdentity(peer.session, peer.local, vault, pin, clock::get)
        assertEquals("IDENTITY_HISTORY_CHANGED", (runCatching { cold().refresh() }.exceptionOrNull() as ChirpException).code)
        assertEquals(known, history(peer))

        issued = peer.local.device.deadline
        projected = records.map { record ->
            val event = record.jsonObject.obj("event")
            val social = event["social"] as? JsonObject ?: return@map record
            val signer = event.obj("signer").decode<DeviceIdentity>()
            val hash = signedDigest("Chirp account social event digest v5", socialMessage(social, signer), social.text("signature"))
            JsonObject(record.jsonObject + ("event" to JsonObject(event - "social" + ("social_hash" to JsonPrimitive(hash)))))
        }
        val expired = cold()
        assertEquals("IDENTITY_BLACKLISTED", (runCatching { expired.refresh() }.exceptionOrNull() as ChirpException).code)
        assertEquals(0L, expired.deadline)
        assertEquals(known, history(peer))
        OriginHistoryStore(vault, peer.origin).requireAllowed(peer.local.device)
    }

    @Test fun opensPreviousClientVault() = runBlocking<Unit> {
        val owner = account(0)
        val peer = account(1)
        val roots = setOf(owner.local.device.accountKey, peer.local.device.accountKey)
        val old = history(owner)
        val social = requireNotNull(vault.read("social|${owner.origin}|${owner.local.device.accountKey}"))
        val friends = wireJson.decodeFromJsonElement<List<Friend>>(parseObject(social.encodeToByteArray()).getValue("friends"))
        assertTrue(friends.any { it.root == peer.local.device.accountKey })
        val pins = old.obj("checkpoints")
        for (root in roots) {
            assertTrue(pins.obj(root).long("version") > 0)
            assertFalse("receipt" in pins.obj(root))
        }
        owner.refresh(roots)
        assertEquals(1, replies.size)
        assertFalse(replies.single().cursor)
        assertFalse(replies.single().changes)
        val upgraded = history(owner)
        for (root in roots) {
            val pin = upgraded.obj("checkpoints").obj(root)
            assertEquals(pins.obj(root), JsonObject(pin - "receipt"))
            pin.text("receipt").base64Bytes(32)
        }
        assertEquals(old.getValue("bans"), upgraded.getValue("bans"))
        assertEquals(friends, owner.view.value.friends)
        assertFalse(owner.trusted(peer.session.login.memberID, peer.local.device))
        owner.refresh(roots)
        assertTrue(replies.last().changes)
        assertEquals(0, replies.last().count)
    }
}
