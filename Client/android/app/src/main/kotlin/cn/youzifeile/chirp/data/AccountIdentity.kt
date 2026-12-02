package cn.youzifeile.chirp.data

import android.os.SystemClock
import java.io.Closeable
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

@Serializable internal data class DeviceLabel(
    @SerialName("device_key") val key: String, val name: String, val platform: String,
    @SerialName("created_at") val created: Long, @SerialName("last_login_at") val lastLogin: Long? = null)
@Serializable internal data class Ban(val sequence: Long, val kind: String, val subject: String,
    @SerialName("account_id") val account: String, @SerialName("account_key") val root: String, val username: String,
    @SerialName("created_at") val createdAt: Long = 0) {
    fun blocks(id: String, accountKey: String, deviceKey: String = "") = when (kind) {
        "account" -> subject == id || root == accountKey
        "device" -> subject == deviceKey
        else -> false
    }

    fun preserves(prior: Ban) = this == prior || prior.createdAt == 0L && copy(createdAt = 0) == prior
}
private data class AuthorizationGrant(val accounts: Map<String, VerifiedAccount> = emptyMap(), val until: Long = 0, val localRevoked: Boolean = false)
@Serializable private data class SocialState(val pending: SocialChange? = null, val submitted: String = "",
    val revoke: String? = null, val friends: List<Friend> = emptyList())
internal data class AccountView(val friends: List<Friend> = emptyList(), val devices: Map<String, DeviceLabel?> = emptyMap(),
    val revoked: Set<String> = emptySet(), val bans: List<Ban> = emptyList(), val currentKey: String = "",
    val synced: Boolean = false, val pending: Boolean = false, val enrollingDevices: Set<String> = emptySet(), val pendingRevoke: String? = null,
    val refreshing: Boolean = false)

internal class AccountIdentity(val session: SessionRepository, val local: LocalDevice,
    private val vault: IdentityStorage, publicKey: String, private val elapsed: () -> Long = SystemClock::elapsedRealtime,
    private val onRevoked: () -> Unit = {}) {
    val origin = session.connection.passkeyOrigin.identityOrigin
    private val storage = "social|$origin|${local.device.accountKey}"
    private val historyStore = OriginHistoryStore(vault, origin)
    @Volatile private var history = OriginHistory()
    @Volatile private var stored = SocialState()
    private val mutable = MutableStateFlow(AccountView(currentKey = local.device.leaf))
    val view = mutable.asStateFlow()
    @Volatile private var grant = AuthorizationGrant()
    private val verified get() = grant.accounts
    val deadline get() = grant.until
    private val reader = AuthorizationReader(origin, publicKey, local.device, session.login.memberID)
    private var observed = emptySet<String>()
    private val pendingRooms = ConcurrentHashMap<Any, Set<String>>()
    val version get() = verified[local.device.accountKey]?.socialHashes?.size ?: 0
    val trustWritePending get() = stored.pending?.operation == "trust"
    private val base = session.connection.authorizationBase
    init { publicKey.base64Bytes(32) }

    private suspend fun load() {
        val latest = vault.readRecord<SocialState>(storage) ?: SocialState()
        if (latest != stored) {
            stored = latest
            publish()
        }
    }
    private suspend fun persistSocial(next: SocialState) {
        if (stored != next) vault.writeConfirmed(storage, wireJson.encodeToString(next))
    }
    private suspend fun save(next: SocialState) {
        persistSocial(next)
        stored = next
        publish()
    }
    private fun publish(labels: List<DeviceLabel> = mutable.value.devices.values.filterNotNull()) {
        val own = verified[local.device.accountKey]
        val synced = deadline > elapsed() && own?.active(local.device) == true
        val friends = if (synced) own.friends.toMutableList() else mutableListOf()
        stored.pending?.takeIf { it.operation in setOf("untrust", "remove_friend") }?.applyTo(friends)
        mutable.value = AccountView(friends, own?.devices?.keys.orEmpty().associateWith { k -> labels.find { it.key == k } },
            own?.revoked.orEmpty() + listOfNotNull(stored.revoke, local.device.leaf.takeIf { grant.localRevoked }), history.bans, local.device.leaf,
            synced, stored.pending != null || stored.revoke != null,
            own?.devices.orEmpty().filterValues { it.certificates.last().canEnroll }.keys, stored.revoke, mutable.value.refreshing)
    }

    fun observePendingRoom(roots: Set<String>): Closeable {
        val reservation = Any()
        pendingRooms[reservation] = roots
        return Closeable { pendingRooms.remove(reservation) }
    }

    suspend fun refresh(roots: Set<String>? = null, force: Boolean = true) = OriginHistoryStore.historyLock.withLock {
        mutable.value = mutable.value.copy(refreshing = true)
        try { refreshLocked(roots, force) }
        catch (e: Exception) {
            if (e is ChirpException && (e.status in setOf(401,403) || e.code in setOf(
                    "IDENTITY_BLACKLISTED","IDENTITY_INVALID","IDENTITY_HISTORY_CHANGED","IDENTITY_STORAGE_INVALID","INVALID_RESPONSE"))) {
                grant = grant.copy(until = 0)
            }
            publish()
            throw e
        } finally { mutable.value = mutable.value.copy(refreshing = false) }
    }
    private suspend fun rememberHistory(value: OriginHistory) {
        history = historyStore.save(history, value)
    }

    private suspend fun rejectRevoked(): Nothing {
        grant = AuthorizationGrant(localRevoked = true)
        val eraseFriends = stored.friends.isNotEmpty()
        stored = stored.copy(friends = emptyList())
        publish()
        withContext(NonCancellable) {
            history = historyStore.persistRevocation(history)
            if (eraseFriends) vault.writeConfirmed(storage, wireJson.encodeToString(stored))
            onRevoked()
        }
        throw ChirpException("IDENTITY_BLACKLISTED")
    }

    private suspend fun refreshLocked(roots: Set<String>?, force: Boolean) {
        load()
        val device = local.device
        history = historyStore.read()
        if (grant.localRevoked || historyStore.denies(history, device)) rejectRevoked()
        history = historyStore.persistRevocation(history)
        if (roots != null) observed = roots
        val requested = (observed + pendingRooms.values.flatten() + device.accountKey + listOfNotNull(stored.pending?.root)).sorted()
        if (verified.any { (root, state) -> history.checkpoints[root] != state.checkpoint }) {
            grant = grant.copy(until = 0)
            publish()
        } else if (mutable.value.bans != history.bans) publish()
        if (!force && deadline - elapsed() > 40_000 && verified.keys.containsAll(requested) &&
            verified[device.accountKey]?.active(device) == true) return
        var prior = verified
        val until = elapsed() + 60_000
        repeat(4) {
            val result = mutableMapOf<String, VerifiedAccount>()
            for (batch in requested.chunked(2)) {
                verify(until > elapsed(), "AUTHORIZATION_STALE")
                result += snapshotBatch(batch, prior)
            }
            verify(until > elapsed(), "AUTHORIZATION_STALE")
            val own = result.getValue(device.accountKey)
            val checkpoints = history.checkpoints + result.mapValues { it.value.checkpoint }
            prior = result
            if (!own.active(device)) {
                grant = AuthorizationGrant()
                publish()
                rememberHistory(history.copy(checkpoints = checkpoints))
                verify(device.leaf !in own.devices, "IDENTITY_BLACKLISTED")
                device.validate()
                append(own, "enroll")
                return@repeat
            }
            val committed = stored.submitted.isNotEmpty() && stored.submitted in own.socialHashes
            rememberHistory(history.copy(checkpoints = checkpoints))
            var next = stored.copy(friends = emptyList(), pending = stored.pending.takeUnless { committed },
                submitted = if (committed) "" else stored.submitted)
            next.revoke?.let { target ->
                if (target !in own.revoked) { append(own, "revoke", target); return@repeat }
                val url = session.api("identity","devices",base64url(target.base64Bytes(32)))
                session.http.json(url.request(session.login.credential).delete().build(), setOf(204, 200), operation = LogEvent.deleteDevice)
                next = next.copy(revoke = null)
            }
            next.pending?.let { change ->
                val social = buildJsonObject {
                    put("origin", origin); put("account_id",session.login.memberID); put("version",own.socialHashes.size + 1)
                    put("previous_hash",own.socialHashes.lastOrNull().orEmpty()); put("operation",change.operation)
                    put("friend_id",change.id); put("friend_key",change.root); put("device_key",change.key)
                    put("name",change.name); put("signer",local.device.toWire())
                }
                val msg = socialMessage(social, local.device)
                val signature = local.sign(msg)
                save(stored.copy(submitted = signedDigest("Chirp account social event digest v5", msg, signature)))
                append(own, "social", social = JsonObject(social + ("signature" to JsonPrimitive(signature))))
                return@repeat
            }
            val bans = session.list<Ban>("identity","blacklist")
            for (ban in bans) {
                verify(ban.sequence > 0 && ban.kind in setOf("account","device") && memberIDPattern.matches(ban.account))
                if (ban.root.isNotEmpty()) ban.root.base64Bytes(32)
                if (ban.kind == "device") ban.subject.base64Bytes(32) else verify(ban.subject == ban.account)
            }
            val bySequence = bans.associateBy(Ban::sequence)
            verify(bySequence.size == bans.size && history.bans.all { bySequence[it.sequence]?.preserves(it) == true },
                "IDENTITY_HISTORY_CHANGED")
            rememberHistory(history.copy(bans = bans))
            val labels = session.list<DeviceLabel>("identity","devices")
            persistSocial(next)
            verify(until > elapsed(), "AUTHORIZATION_STALE")
            verify(own.active(device), "IDENTITY_BLACKLISTED")
            stored = next
            grant = AuthorizationGrant(result, until)
            publish(labels)
            return
        }
        throw ChirpException("IDENTITY_HISTORY_CHANGED")
    }

    private suspend fun snapshotBatch(roots: List<String>, prior: Map<String, VerifiedAccount>): Map<String, VerifiedAccount> {
        val read = AuthorizationBatch(roots, reader, history.checkpoints, prior)
        val device = local.device
        val nonce = base64(randomBytes(32))
        val time = nowSeconds()
        val signature = local.sign(message("Chirp authorization read v5", origin, nonce, device.hash(), time.toString(), *roots.toTypedArray()))
        val body = buildJsonObject {
            put("origin", origin); put("nonce", nonce); put("roots", JsonArray(roots.map(::JsonPrimitive)))
            put("signed_at", time); put("device", device.toWire()); put("signature", signature)
        }
        val request = base.path("snapshot").request().jsonPost(body)
        read.cursorHeader?.let { request.header("Chirp-Authorization-Cursors", it) }
        val envelope = try {
            session.http.json(request.build(), limit = 9L * 1024 * 1024, operation = LogEvent.identitySnapshot).second
        } catch (e: ChirpException) {
            if (e.status == 409) throw ChirpException("IDENTITY_HISTORY_CHANGED", 409)
            throw e
        }
        return withContext(Dispatchers.Default) {
            val accounts = read.verifySnapshot(envelope, nonce)
            val own = accounts[device.accountKey]
            if (own != null && device.leaf in own.revoked) {
                historyStore.confirmRevocation(device, own.checkpoint)
                rejectRevoked()
            }
            accounts
        }
    }

    private suspend fun append(own: VerifiedAccount, op: String, target: String = "", social: JsonObject? = null) {
        val event = buildJsonObject {
            put("origin",origin); put("version",own.checkpoint.version + 1); put("previous_hash",own.checkpoint.hash)
            put("operation",op); put("signer",local.device.toWire()); put("target_key",target)
            social?.let { put("social",it) }
        }
        val signed = JsonObject(event + ("signature" to JsonPrimitive(local.sign(authorizationMessage(event,local.device)))))
        session.http.json(base.path("append").request().jsonPost(signed).build(), setOf(204), operation = LogEvent.identityAppend)
    }
    fun blocked(id: String, device: DeviceIdentity): Boolean =
        (grant.localRevoked && device == local.device) || device.leaf in history.localRevocations[device.accountKey].orEmpty() ||
            verified[device.accountKey]?.revoked?.contains(device.leaf) == true ||
            (device.accountKey == local.device.accountKey && stored.revoke == device.leaf) ||
            history.bans.any { it.blocks(id, device.accountKey, device.leaf) }

    fun active(id: String, device: DeviceIdentity): Boolean = active(grant, id, device)
    private fun active(current: AuthorizationGrant, id: String, device: DeviceIdentity) =
        elapsed() < current.until && current.accounts[local.device.accountKey]?.active(local.device) == true &&
            current.accounts[device.accountKey]?.active(device) == true && !blocked(id, device) && grant === current
    fun trusted(id: String, device: DeviceIdentity): Boolean {
        val current = grant
        val own = current.accounts[local.device.accountKey] ?: return false
        if (!active(current, id, device)) return false
        val pending = stored.pending
        if (pending?.id == id && pending.root == device.accountKey &&
            (pending.operation == "remove_friend" || pending.operation == "untrust" && pending.key == device.leaf)) return false
        return own.friends.any { it.id == id && it.root == device.accountKey && device.leaf in it.devices }
    }
    fun authorizationHash(roots: List<String>): String {
        val current = grant
        verify(current.until > elapsed(), "AUTHORIZATION_STALE")
        val fields = roots.distinct().sorted().flatMap { root ->
            val head = current.accounts[root]?.checkpoint ?: throw ChirpException("AUTHORIZATION_STALE")
            listOf(root, head.version.toString(), head.hash)
        }
        return digest(message("Chirp approved authorization v5", *fields.toTypedArray()))
    }
    suspend fun change(change: SocialChange) = socialLogEvent(change.operation).measure(started = true) {
        OriginHistoryStore.historyLock.withLock {
            load()
            if (change.operation == "trust" || change.operation == "friend") {
                verify(history.bans.none { it.blocks(change.id, change.root, change.key) } &&
                    change.key !in verified[change.root]?.revoked.orEmpty(), "PEER_IDENTITY_REVOKED")
            }
            verify(stored.pending == null || stored.pending == change, "IDENTITY_CHANGE_PENDING")
            save(stored.copy(pending = change))
        }
        refresh()
    }
    suspend fun rename(key: String, name: String) = LogEvent.renameDevice.measure(started = true) {
        val url = session.api("identity","devices",base64url(key.base64Bytes(32)))
        val body = buildJsonObject { put("name",name) }
        session.http.json(url.request(session.login.credential).patch(body.jsonBody()).build(), setOf(200,204), operation = LogEvent.updateDevice)
        refresh()
    }
    suspend fun revoke(key: String) = LogEvent.revokeDevice.measure(started = true) {
        OriginHistoryStore.historyLock.withLock {
            load()
            verify(key != local.device.leaf && key in view.value.devices && local.device.certificates.last().canEnroll &&
                (stored.revoke == null || stored.revoke == key), "IDENTITY_INVALID")
            save(stored.copy(revoke = key))
        }
        refresh()
    }
}

internal suspend inline fun <reified T> SessionRepository.list(vararg parts: String): List<T> =
    wireJson.decodeFromString(http.binary(api(*parts).request(login.credential).build(), 4L * 1024 * 1024, operation = when (parts.getOrNull(1)) {
        "devices" -> LogEvent.listDevices
        "blacklist" -> LogEvent.listBlacklist
        else -> LogEvent.identitySignals
    }).decodeToString())

private fun socialLogEvent(operation: String) = when (operation) {
    "trust" -> LogEvent.trustDevice
    "untrust" -> LogEvent.untrustDevice
    "friend" -> LogEvent.addFriend
    "remove_friend" -> LogEvent.removeFriend
    else -> LogEvent.identityChange
}
