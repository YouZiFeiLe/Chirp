package cn.youzifeile.chirp.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AuthorizationHistoryTest {
    private val origin = "https://history.test:443"
    private val nonce = base64(randomBytes(32))
    private val authority = randomBytes(32)
    private val rootSeed = randomBytes(32)
    private val seed = randomBytes(32)
    private val owner = LocalDevice(base64(seed), DeviceIdentity.issue(rootSeed, publicKey(seed)))
    private val root = owner.device.accountKey
    private val peer = publicKey(randomBytes(32))
    private val reader = AuthorizationReader(origin, publicKey(authority), owner.device, "me")
    private val at = nowSeconds()
    private val empty = Checkpoint(0, "", "")

    private data class Entry(val record: JsonObject, val checkpoint: Checkpoint)

    private fun event(previous: Checkpoint = empty, operation: String = "enroll", time: Long = at,
        target: String = "", social: JsonObject? = null, signer: LocalDevice = owner, socialHash: String? = null): Entry {
        val event = buildJsonObject {
            put("origin", origin); put("version", previous.version + 1); put("previous_hash", previous.hash)
            put("operation", operation); put("target_key", target); put("signer", signer.device.toWire())
            social?.let { put("social", it) }
            socialHash?.let { put("social_hash", it) }
        }
        val msg = authorizationMessage(event, signer.device)
        val signature = signer.sign(msg)
        return Entry(buildJsonObject {
            put("accepted_at", time); put("event", JsonObject(event + ("signature" to JsonPrimitive(signature))))
        }, previous.next(signedDigest("Chirp authorization event digest v5", msg, signature), time))
    }

    private fun social(id: String = reader.accountId, version: Long = 1, previous: String = ""): JsonObject {
        val body = buildJsonObject {
            put("origin", origin); put("account_id", id); put("version", version); put("previous_hash", previous)
            put("operation", "friend"); put("friend_id", "peer"); put("friend_key", peer)
            put("device_key", ""); put("name", "Peer"); put("signer", owner.device.toWire())
        }
        return JsonObject(body + ("signature" to JsonPrimitive(owner.sign(socialMessage(body, owner.device)))))
    }

    private fun redacted(entry: Entry): JsonObject {
        val event = entry.record.obj("event")
        val body = event.obj("social")
        val hash = signedDigest("Chirp account social event digest v5", socialMessage(body, owner.device), body.text("signature"))
        return JsonObject(entry.record + ("event" to JsonObject(event - "social" + ("social_hash" to JsonPrimitive(hash)))))
    }

    private fun full(vararg records: JsonObject, key: String = root) = buildJsonObject {
        put("root", key); put("records", JsonArray(records.toList()))
    }
    private fun Checkpoint.cursor(privateView: Boolean) = AuthorizationCursor(version, receipt, privateView)
    private fun changes(base: AuthorizationCursor, head: AuthorizationCursor, vararg records: JsonObject, key: String = root) =
        JsonObject(full(*records, key = key) + mapOf("base" to base.toWire(), "head" to head.toWire()))

    private fun signed(vararg accounts: JsonObject, delta: Boolean = false, issued: Long = at + 10,
        domain: String = if (delta) "Chirp authorization changes v5" else "Chirp authorization snapshot v5"): JsonObject {
        val payload = buildJsonObject {
            put("origin", origin); put("nonce", nonce); put("issued_at", issued); put("protocol", 5)
            put("accounts", JsonArray(accounts.toList()))
        }.toString().encodeToByteArray()
        return buildJsonObject {
            if (delta) put("kind", "changes")
            put("payload", base64(payload)); put("signature", sign(authority, message(domain, origin, nonce, digest(payload))))
        }
    }
    private fun batch(prior: Map<String, VerifiedAccount> = emptyMap(), roots: List<String> = listOf(root),
        known: Map<String, Checkpoint> = prior.mapValues { it.value.checkpoint }, scope: AuthorizationReader = reader) =
        AuthorizationBatch(roots, scope, known, prior)

    @Test fun receiptsMatchBothGoVectorsAndEqualVersionsMustMatchExactly() {
        val first = empty.next("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=", 1700000000)
        assertEquals("ViuGgjSVoK+Aj1FPYzzDJj8nZ0C0xE78xp1kWgM/Vls=", first.receipt)
        assertEquals("x55MwOP47cTIRGiSg6PV4uLAItjzrKa23WfOZvCsmTA=",
            first.next("ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8=", 1700000001).receipt)
        assertEquals(first, first.merge(first))
        assertThrows(ChirpException::class.java) { first.merge(first.copy(receipt = peer)) }
        assertThrows(ChirpException::class.java) { first.merge(first.copy(hash = peer)) }
    }

    @Test fun incompleteStoredHistoryIsRejectedWithoutWriting() = kotlinx.coroutines.test.runTest {
        val pin = event().checkpoint
        val valid = OriginHistory(mapOf(root to pin)).toWire()
        val noReceipt = JsonObject(pin.toWire() - "receipt")
        val records = listOf(JsonObject(valid - "localRevocations"), JsonObject(valid - "checkpoints"),
            JsonObject(valid - "bans"), JsonObject(valid + ("checkpoints" to JsonObject(mapOf(root to noReceipt)))))
        for (record in records) {
            val vault = object : IdentityStorage {
                override suspend fun read(scope: String) = record.toString()
                override suspend fun write(scope: String, contents: String) { error("Unexpected history write") }
            }
            val failure = runCatching { OriginHistoryStore(vault, origin).requireAllowed(owner.device) }.exceptionOrNull()
            assertEquals("IDENTITY_STORAGE_INVALID", (failure as? ChirpException)?.code)
        }
    }

    @Test fun onlyMatchingCompleteBatchesResumeAndBothAccountsRemainIsolatedOnFailure() {
        val enroll = event()
        val roots = listOf(root, peer)
        val initial = signed(full(enroll.record), full(key = peer))
        val prior = batch(roots = roots).verifySnapshot(initial, nonce)
        val read = batch(prior, roots)
        val cursors = parseObject(requireNotNull(read.cursorHeader).base64Bytes(1, 2048))
        val ownBase = prior.getValue(root).cursor
        val publicBase = prior.getValue(peer).cursor
        assertEquals(ownBase, AuthorizationCursor.parse(cursors.obj(root)))
        assertEquals(publicBase, AuthorizationCursor.parse(cursors.obj(peer)))
        assertTrue(ownBase.privateView)
        assertFalse(publicBase.privateView)
        assertNull(batch(prior - peer, roots).cursorHeader)
        assertNull(batch(prior, roots, mapOf(root to enroll.checkpoint)).cursorHeader)
        assertNull(batch(prior, scope = reader.copy(origin = "https://other.test:443")).cursorHeader)
        assertNull(batch(prior, scope = reader.copy(publicKey = peer)).cursorHeader)
        assertNull(batch(prior, scope = reader.copy(accountId = "different")).cursorHeader)
        assertNull(batch(prior, scope = reader.copy(device = DeviceIdentity.issue(rootSeed, publicKey(randomBytes(32))))).cursorHeader)
        val added = event(enroll.checkpoint, "social", social = social())
        val suffix = changes(ownBase, added.checkpoint.cursor(true), added.record)
        val unchanged = changes(publicBase, publicBase, key = peer)
        val bad = changes(publicBase, publicBase.copy(privateView = true), key = peer)
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(suffix, bad, delta = true), nonce) }
        assertTrue(prior.getValue(root).friends.isEmpty())
        assertTrue(prior.getValue(root).socialHashes.isEmpty())
        val next = read.verifySnapshot(signed(suffix, unchanged, delta = true), nonce)
        val fullResponse = signed(full(enroll.record, added.record), full(key = peer))
        assertThrows(ChirpException::class.java) { read.verifySnapshot(fullResponse, nonce) }
        val fromFull = batch(roots = roots).verifySnapshot(fullResponse, nonce)
        for (key in roots) {
            val state = next.getValue(key)
            val replayed = fromFull.getValue(key)
            assertEquals(replayed.cursor, state.cursor)
            assertEquals(replayed.friends, state.friends)
            assertEquals(replayed.devices, state.devices)
            assertEquals(replayed.socialHashes, state.socialHashes)
        }
        val head = next.getValue(root).cursor
        val response = signed(changes(head, head), unchanged, delta = true, issued = at + 11)
        assertEquals(head, batch(next, roots).verifySnapshot(response, nonce).getValue(root).cursor)
        assertThrows(ChirpException::class.java) { batch(next - peer, roots).verifySnapshot(response, nonce) }
        assertThrows(ChirpException::class.java) { batch(next, roots).verifySnapshot(response, base64(randomBytes(32))) }
    }

    @Test fun signedFullResponsesVerifyEveryKnownPrefixAndCannotMoveTheClockBack() {
        val first = event()
        val second = event(first.checkpoint, "social", at + 2, social = social())
        val prior = batch(known = mapOf(root to first.checkpoint)).verifySnapshot(signed(full(first.record)), nonce)
        assertEquals(first.checkpoint, prior.getValue(root).checkpoint)
        val read = batch(prior, known = mapOf(root to second.checkpoint))
        assertNull(read.cursorHeader)
        assertEquals(second.checkpoint, read.verifySnapshot(signed(full(first.record, second.record)), nonce).getValue(root).checkpoint)
        val changedTime = JsonObject(first.record + ("accepted_at" to JsonPrimitive(at + 1)))
        val altered = signed(full(changedTime, second.record))
        for (verifier in listOf(read, batch(known = mapOf(root to first.checkpoint)))) {
            assertEquals("IDENTITY_HISTORY_CHANGED", assertThrows(ChirpException::class.java) { verifier.verifySnapshot(altered, nonce) }.code)
        }
        val multi = batch(prior, listOf(root, peer))
        assertNull(multi.cursorHeader)
        assertThrows(ChirpException::class.java) { multi.verifySnapshot(signed(full(first.record), full(key = peer), issued = at + 9), nonce) }
        assertThrows(ChirpException::class.java) { multi.verifySnapshot(signed(full(first.record), full(first.record)), nonce) }
        assertThrows(ChirpException::class.java) { multi.verifySnapshot(signed(full(first.record)), nonce) }
        assertThrows(ChirpException::class.java) { empty.copy(version = -1) }
        assertThrows(ChirpException::class.java) { empty.copy(hash = peer) }
        assertThrows(ChirpException::class.java) { empty.copy(receipt = peer) }
        assertThrows(ChirpException::class.java) { first.checkpoint.copy(receipt = "") }
        assertThrows(ChirpException::class.java) {
            batch(known = mapOf(root to first.checkpoint.copy(hash = peer))).verifySnapshot(signed(full(first.record)), nonce)
        }
    }

    @Test fun rejectsMalformedSignedChangesAndChecksTimeAcrossTheBatchBoundary() {
        val enroll = event(time = at + 2)
        val prior = batch().verifySnapshot(signed(full(enroll.record)), nonce)
        val read = batch(prior)
        val base = prior.getValue(root).cursor
        val next = event(enroll.checkpoint, "social", at + 3, social = social())
        val head = next.checkpoint.cursor(true)
        val normal = changes(base, head, next.record)
        val wrongType = JsonObject(normal + ("base" to JsonObject(base.toWire() + ("private" to JsonPrimitive("true")))))
        for (invalid in listOf(changes(head, head), changes(base, head), changes(base, base, next.record),
            changes(base, head.copy(receipt = peer), next.record), changes(base.copy(receipt = peer), head, next.record),
            changes(base, head.copy(privateView = false), next.record), changes(base, head.copy(version = 8193), next.record),
            changes(base, head.copy(receipt = head.receipt.trimEnd('=')), next.record), changes(base, head, redacted(next)),
            changes(base, head, JsonObject(next.record + ("accepted_at" to JsonPrimitive(at + 1)))),
            changes(base, head, JsonObject(next.record + ("accepted_at" to JsonPrimitive(at + 11)))), wrongType)) {
            assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(invalid, delta = true), nonce) }
        }
        val signedEmpty = signed(changes(base, base), delta = true)
        for (invalid in listOf(JsonObject(signedEmpty - "kind"), JsonObject(signedEmpty + ("kind" to JsonPrimitive("other"))),
            signed(normal, delta = true, domain = "Chirp authorization snapshot v5"),
            signed(changes(base, base), delta = true, issued = at + 9),
            JsonObject(signedEmpty + ("payload" to JsonPrimitive(signedEmpty.text("payload") + "\n"))),
            JsonObject(signedEmpty + ("payload" to JsonPrimitive("A".repeat(8 * 1024 * 1024 + 4)))))) {
            assertThrows(ChirpException::class.java) { read.verifySnapshot(invalid, nonce) }
        }
        val oversized = JsonObject(full() + ("records" to JsonArray(List(8193) { JsonNull })))
        assertThrows(ChirpException::class.java) { batch().verifySnapshot(signed(oversized), nonce) }
    }

    @Test fun redactedOwnSocialHistoryCanProveRevocationAndPublicViewsNeverKeepFriends() {
        val first = event()
        val friend = event(first.checkpoint, "social", social = social())
        val revocation = event(friend.checkpoint, "revoke", target = owner.device.leaf)
        val prior = batch().verifySnapshot(signed(full(first.record, friend.record)), nonce)
        val read = batch(prior)
        val public = signed(full(first.record, redacted(friend), revocation.record))
        val revoked = read.verifySnapshot(public, nonce).getValue(root)
        assertEquals(revocation.checkpoint, revoked.checkpoint)
        assertTrue(owner.device.leaf in revoked.revoked)
        assertFalse(revoked.privateView)
        assertTrue(revoked.friends.isEmpty())
        assertEquals(prior.getValue(root).socialHashes, revoked.socialHashes)
        assertEquals(1, prior.getValue(root).friends.size)

        val base = prior.getValue(root).cursor
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(
            changes(base, revocation.checkpoint.cursor(true), revocation.record), delta = true), nonce) }
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(full(first.record, redacted(friend))), nonce) }
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(full(first.record, friend.record, revocation.record)), nonce) }
        val atExpiry = signed(full(first.record, redacted(friend)), issued = owner.device.deadline)
        val expired = read.verifySnapshot(atExpiry, nonce).getValue(root)
        assertFalse(expired.active(owner.device, at))
        assertTrue(expired.revoked.isEmpty())
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(changes(base, base), delta = true, issued = owner.device.deadline), nonce) }

        val foreign = batch(scope = reader.copy(device = DeviceIdentity.issue(randomBytes(32), publicKey(randomBytes(32)))))
        val forPeer = foreign.verifySnapshot(signed(full(first.record, redacted(friend))), nonce).getValue(root)
        assertFalse(forPeer.privateView)
        assertTrue(forPeer.friends.isEmpty())
        for (body in listOf(social(id = "wrong"), social(version = 2), social(previous = peer),
            JsonObject(social() + ("signature" to JsonPrimitive(base64(ByteArray(64))))))) {
            val invalid = event(first.checkpoint, "social", social = body)
            assertThrows(ChirpException::class.java) { batch().verifySnapshot(signed(full(first.record, invalid.record)), nonce) }
        }
    }

    @Test fun suffixCannotExceedTheDeviceLimitOrReuseARevokedDevice() {
        val records = mutableListOf(event())
        val devices = List(128) {
            val childSeed = randomBytes(32)
            LocalDevice(base64(childSeed), DeviceIdentity.issue(seed, publicKey(childSeed), owner.device, canEnroll = false))
        }
        for (child in devices.take(127)) records.add(event(records.last().checkpoint, signer = child))
        val prior = batch().verifySnapshot(signed(full(*records.map { it.record }.toTypedArray())), nonce)
        val state = prior.getValue(root)
        assertEquals(128, state.devices.size)
        val read = batch(prior)
        fun suffix(entry: Entry) = signed(changes(state.cursor, entry.checkpoint.cursor(true), entry.record), delta = true)
        val excess = event(state.checkpoint, signer = devices.last())
        assertThrows(ChirpException::class.java) { read.verifySnapshot(suffix(excess), nonce) }
        val leaf = devices.first().device.leaf
        val unauthorized = event(state.checkpoint, "revoke", target = leaf, signer = devices.first())
        assertThrows(ChirpException::class.java) { read.verifySnapshot(suffix(unauthorized), nonce) }
        val revoked = event(state.checkpoint, "revoke", target = leaf)
        val after = read.verifySnapshot(suffix(revoked), nonce)
        assertTrue(after.getValue(root).revoked.contains(leaf))
        assertTrue(state.revoked.isEmpty())
        val repeat = event(revoked.checkpoint, signer = devices.first())
        assertThrows(ChirpException::class.java) { batch(after).verifySnapshot(signed(
            changes(after.getValue(root).cursor, repeat.checkpoint.cursor(true), repeat.record), delta = true), nonce) }
    }

    @Test fun ordinaryVersionLimitAcrossSuffixesStillAllowsRevocation() {
        val foreign = reader.copy(device = DeviceIdentity.issue(randomBytes(32), publicKey(randomBytes(32))))
        val first = event()
        var head = first.checkpoint
        var accounts = batch(scope = foreign).verifySnapshot(signed(full(first.record)), nonce)
        while (head.version < 4096) {
            val base = accounts.getValue(root).cursor
            val records = List(minOf(256, 4096 - head.version).toInt()) {
                val record = event(head, "social", socialHash = digest(message("test", head.version.toString())))
                head = record.checkpoint
                record.record
            }
            val delta = signed(changes(base, head.cursor(false), *records.toTypedArray()), delta = true)
            accounts = batch(accounts, scope = foreign).verifySnapshot(delta, nonce)
        }
        val read = batch(accounts, scope = foreign)
        val excess = event(head, "social", socialHash = peer)
        assertThrows(ChirpException::class.java) { read.verifySnapshot(signed(
            changes(head.cursor(false), excess.checkpoint.cursor(false), excess.record), delta = true), nonce) }
        val revoked = event(head, "revoke", target = owner.device.leaf)
        val result = read.verifySnapshot(signed(changes(head.cursor(false), revoked.checkpoint.cursor(false), revoked.record), delta = true), nonce)
        assertEquals(setOf(owner.device.leaf), result.getValue(root).revoked)
    }
}
