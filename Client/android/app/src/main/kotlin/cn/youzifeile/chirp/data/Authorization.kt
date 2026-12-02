package cn.youzifeile.chirp.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

internal fun bundledAuthorizationKey(bytes: ByteArray): String {
    try {
        val trust = parseObject(bytes)
        verify(trust.keys == setOf("public_key"))
        return trust.text("public_key").also { it.base64Bytes(32) }
    } catch (_: ChirpException) {
        throw ChirpException("AUTHORIZATION_TRUST_INVALID")
    }
}

@Serializable internal data class Checkpoint(val version: Long, val hash: String, val receipt: String) {
    init {
        verify(version in 0..8192, "IDENTITY_HISTORY_CHANGED")
        if (version == 0L) verify(hash.isEmpty() && receipt.isEmpty(), "IDENTITY_HISTORY_CHANGED")
        else {
            hash.base64Bytes(32)
            receipt.base64Bytes(32)
        }
    }

    fun next(eventHash: String, acceptedAt: Long) = Checkpoint(version + 1, eventHash,
        digest(message("Chirp authorization receipt v5", receipt, eventHash, acceptedAt.toString())))

    fun merge(other: Checkpoint): Checkpoint {
        if (version != other.version) return if (version > other.version) this else other
        verify(this == other, "IDENTITY_HISTORY_CHANGED")
        return this
    }
}
internal data class Friend(val id: String, val root: String, val name: String, val devices: Set<String> = emptySet())
@Serializable internal data class SocialChange(val operation: String, val id: String, val root: String, val key: String, val name: String) {
    fun applyTo(list: MutableList<Friend>) {
        val index = list.indexOfFirst { it.id == id && it.root == root }
        val current = list.getOrNull(index) ?: Friend(id, root, name)
        val next = when (operation) {
            "friend" -> current.copy(name = name)
            "trust" -> current.copy(devices = current.devices + key)
            "untrust" -> if (index >= 0) current.copy(devices = current.devices - key) else return
            "remove_friend" -> { if (index >= 0) list.removeAt(index); return }
            else -> throw ChirpException("IDENTITY_INVALID")
        }
        if (index < 0) list.add(next) else list[index] = next
    }
}

internal fun socialMessage(e: JsonObject, signer: DeviceIdentity) = message("Chirp account social event v5",
    e.text("origin"), e.text("account_id"), e.long("version").toString(), e.text("previous_hash"), e.text("operation"),
    e.text("friend_id"), e.text("friend_key"), e.text("device_key"), e.text("name"), signer.hash())
private fun socialDigest(e: JsonObject, signer: DeviceIdentity) =
    signedDigest("Chirp account social event digest v5", socialMessage(e, signer), e.text("signature"))

internal fun authorizationMessage(e: JsonObject, signer: DeviceIdentity): ByteArray {
    val body = (e["social"] as? JsonObject)?.let { socialDigest(it, signer) } ?: e["social_hash"]?.jsonPrimitive?.content.orEmpty()
    return message("Chirp authorization event v5", e.text("origin"), e.long("version").toString(),
        e.text("previous_hash"), e.text("operation"), signer.hash(), e.text("target_key"), body)
}

internal data class AuthorizationReader(val origin: String, val publicKey: String, val device: DeviceIdentity, val accountId: String)

@Serializable internal data class AuthorizationCursor(val version: Long, val receipt: String, @SerialName("private") val privateView: Boolean) {
    companion object {
        fun parse(obj: JsonObject): AuthorizationCursor {
            verify(obj.keys == setOf("version", "receipt", "private"))
            val cursor = AuthorizationCursor(obj.long("version"), obj.text("receipt"), obj.bool("private"))
            verify(cursor.version in 0..8192)
            if (cursor.version == 0L) verify(cursor.receipt.isEmpty()) else cursor.receipt.base64Bytes(32)
            return cursor
        }
    }
}

internal class VerifiedAccount private constructor(val reader: AuthorizationReader, val root: String, private val issued: Long,
    prefix: VerifiedAccount?) {
    var checkpoint: Checkpoint = prefix?.checkpoint ?: Checkpoint(0, "", "")
        private set
    private var lastAcceptedAt: Long = prefix?.lastAcceptedAt ?: 0L
    val devices: MutableMap<String, DeviceIdentity> = prefix?.devices.orEmpty().toMutableMap()
    val revoked: MutableSet<String> = prefix?.revoked.orEmpty().toMutableSet()
    val friends: MutableList<Friend> = prefix?.friends.orEmpty().toMutableList()
    val socialHashes: MutableList<String> = prefix?.socialHashes.orEmpty().toMutableList()
    val privateView get() = reader.device.accountKey == root && activeAt(reader.device, issued)
    val cursor get() = AuthorizationCursor(checkpoint.version, checkpoint.receipt, privateView)

    fun active(device: DeviceIdentity, now: Long = nowSeconds()) = activeAt(device, maxOf(issued, now))
    private fun activeAt(device: DeviceIdentity, now: Long) =
        devices[device.leaf] == device && device.leaf !in revoked && now < device.deadline &&
            device.certificates.all { it.notBefore <= now + 60 }

    private fun applySocial(event: JsonObject, signer: DeviceIdentity) {
        if ("social" !in event) {
            val hash = event.text("social_hash")
            hash.base64Bytes(32)
            socialHashes.add(hash)
            return
        }
        val social = event.obj("social")
        verify("social_hash" !in event && social.obj("signer").decode<DeviceIdentity>() == signer &&
            social.text("origin") == reader.origin && social.long("version") == socialHashes.size + 1L &&
            social.text("previous_hash") == socialHashes.lastOrNull().orEmpty())
        val accountId = social.text("account_id")
        val change = SocialChange(social.text("operation"), social.text("friend_id"), social.text("friend_key"),
            social.text("device_key"), social.text("name"))
        verify(reader.device.accountKey == root && reader.accountId == accountId && accountId.encodeToByteArray().size in 1..128 &&
            change.id.encodeToByteArray().size in 1..128 && change.name.encodeToByteArray().size <= 320)
        change.root.base64Bytes(32)
        if (change.operation in setOf("trust", "untrust")) change.key.base64Bytes(32) else verify(change.key.isEmpty())
        verifySignature(signer.leaf, social.text("signature"), socialMessage(social, signer))
        change.applyTo(friends)
        socialHashes.add(socialDigest(social, signer))
    }

    private fun apply(event: JsonObject, at: Long) {
        val version = event.long("version")
        val signer = event.obj("signer").decode<DeviceIdentity>()
        verify(at > 0 && at in lastAcceptedAt..issued && event.text("origin") == reader.origin && signer.accountKey == root &&
            version == checkpoint.version + 1 && event.text("previous_hash") == checkpoint.hash, "IDENTITY_HISTORY_CHANGED")
        signer.validate(at)
        val msg = authorizationMessage(event, signer)
        val signature = event.text("signature")
        verifySignature(signer.leaf, signature, msg)
        val target = event.text("target_key")
        val operation = event.text("operation")
        verify(operation == "revoke" || version <= 4096)
        if (operation != "social") verify("social" !in event && "social_hash" !in event)
        when (operation) {
            "enroll" -> {
                verify(target.isEmpty() && devices.size < 128 && signer.leaf !in devices && signer.leaf !in revoked)
                if (signer.certificates.size > 1) {
                    val parent = signer.copy(certificates = signer.certificates.dropLast(1))
                    verify(activeAt(parent, at) && parent.certificates.last().canEnroll)
                }
                devices[signer.leaf] = signer
            }
            "revoke" -> verify(activeAt(signer, at) && signer.certificates.last().canEnroll &&
                target in devices && revoked.add(target))
            "social" -> {
                verify(target.isEmpty() && activeAt(signer, at))
                applySocial(event, signer)
            }
            else -> throw ChirpException("IDENTITY_INVALID")
        }
        checkpoint = checkpoint.next(signedDigest("Chirp authorization event digest v5", msg, signature), at)
        lastAcceptedAt = at
    }

    companion object {
        fun replay(account: JsonObject, reader: AuthorizationReader, issued: Long, known: Checkpoint?,
            previous: VerifiedAccount?, changes: Boolean): VerifiedAccount {
            val root = account.text("root")
            val records = account.getValue("records").jsonArray
            verify(records.size <= 8192 && issued >= (previous?.issued ?: 0), "IDENTITY_HISTORY_CHANGED")
            val prefix = if (changes) requireNotNull(previous) else null
            val head = prefix?.let {
                val base = AuthorizationCursor.parse(account.obj("base"))
                val head = AuthorizationCursor.parse(account.obj("head"))
                verify(base == it.cursor && head.privateView == base.privateView && head.version >= base.version &&
                    head.version - base.version == records.size.toLong(), "IDENTITY_HISTORY_CHANGED")
                head
            }
            val state = VerifiedAccount(reader, root, issued, prefix)
            val pins = if (changes) emptyList() else listOfNotNull(known, previous?.checkpoint).distinct()
            for (pin in pins) {
                verify(pin.version in 0..records.size.toLong(), "IDENTITY_HISTORY_CHANGED")
                if (pin.version == 0L) state.checkpoint.merge(pin)
            }
            // A full response can contain redactions before the event that revokes this reader.
            var socialView = prefix?.privateView
            for (record in records) {
                val event = record.jsonObject.obj("event")
                if (event.text("operation") == "social") {
                    val hasBody = "social" in event
                    verify(socialView == null || hasBody == socialView, "IDENTITY_HISTORY_CHANGED")
                    socialView = hasBody
                }
                state.apply(event, record.jsonObject.long("accepted_at"))
                for (pin in pins) if (pin.version == state.checkpoint.version) state.checkpoint.merge(pin)
            }
            verify(socialView == null || state.privateView == socialView, "IDENTITY_HISTORY_CHANGED")
            verify(head == null || head == state.cursor, "IDENTITY_HISTORY_CHANGED")
            return state
        }
    }
}

internal class AuthorizationBatch(private val roots: List<String>, private val reader: AuthorizationReader,
    private val known: Map<String, Checkpoint>, prior: Map<String, VerifiedAccount>) {
    init {
        verify(roots.size in 1..2 && roots.toSet().size == roots.size)
        roots.forEach { it.base64Bytes(32) }
    }
    private val previous = buildMap {
        for (root in roots) {
            val state = prior[root]
            if (state != null && state.root == root && state.reader == reader) put(root, state)
        }
    }
    val cursorHeader: String? = if (roots.all { it in previous && previous.getValue(it).checkpoint == known[it] }) {
        base64(wireJson.encodeToString(previous.mapValues { it.value.cursor }).encodeToByteArray()).also { verify(it.length <= 2048) }
    } else null

    fun verifySnapshot(envelope: JsonObject, nonce: String): Map<String, VerifiedAccount> = try {
        val changes = when (if ("kind" in envelope) envelope.text("kind") else null) {
            null -> false
            "changes" -> true
            else -> throw ChirpException("INVALID_RESPONSE")
        }
        val bytes = envelope.text("payload").base64Bytes(1, 6 * 1024 * 1024)
        val domain = if (changes) "Chirp authorization changes v5" else "Chirp authorization snapshot v5"
        verifySignature(reader.publicKey, envelope.text("signature"), message(domain, reader.origin, nonce, digest(bytes)))
        verify(!changes || cursorHeader != null, "IDENTITY_HISTORY_CHANGED")
        val snapshot = parseObject(bytes)
        val accounts = snapshot.getValue("accounts").jsonArray
        val issued = snapshot.long("issued_at")
        verify(snapshot.int("protocol") == 5 && snapshot.text("origin") == reader.origin && snapshot.text("nonce") == nonce &&
            issued > 0 && accounts.size == roots.size && accounts.map { it.jsonObject.text("root") }.toSet() == roots.toSet())
        val result = accounts.associate {
            val root = it.jsonObject.text("root")
            root to VerifiedAccount.replay(it.jsonObject, reader, issued, known[root], previous[root], changes)
        }
        // The authority returns a full batch with cursors only when a reader gains or loses private access.
        verify(changes || cursorHeader == null || result.any { (root, state) ->
            state.privateView != previous.getValue(root).privateView
        })
        result
    } catch (_: RuntimeException) {
        throw ChirpException("INVALID_RESPONSE")
    }
}
