package cn.youzifeile.chirp.media

import android.os.SystemClock
import cn.youzifeile.chirp.data.*
import java.io.Closeable
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

@Serializable
internal data class JoinConsent(
    @SerialName("base_generation") val base: ULong,
    @SerialName("group_id") val group: String,
    @SerialName("roster_hash") val roster: String,
    val entrant: String,
    @SerialName("first_slot") val firstSlot: Int,
    val identity: String,
    val version: Long,
    @SerialName("expires_at") val expires: Long,
    val approved: Boolean,
    val signature: String = "",
) {
    fun message() = message("Chirp smooth join consent v1", base.toString(), group, roster, entrant,
        firstSlot.toString(), identity, version.toString(), expires.toString(), approved.toString())

    fun validate(target: JoinTarget, signer: String, leaf: String, now: Long) {
        verify(base == target.base.generation && group == target.position.groupID && roster == target.roster &&
            entrant == target.entrant && firstSlot == target.slot && identity == signer && version >= 0 &&
            expires > now && expires <= now + 120, "IDENTITY_INVALID")
        verifySignature(leaf, signature, message())
    }
}

internal data class JoinTarget(val base: GroupPosition, val position: GroupPosition, val entrant: String,
    val roster: String, val slot: Int)

internal data class AdmissionReply(val status: String, val base: GroupPosition? = null, val candidate: JsonObject? = null,
    val revision: ULong = 0UL, val committed: GroupSnapshot? = null, val wait: QueueWait? = null)

internal data class QueueWait(val position: Int, val retryMS: Long, val idleMS: Long) {
    companion object {
        fun parse(value: JsonObject) = QueueWait(value.int("queue_position"), value.long("retry_after_ms"),
            value.long("queue_idle_ms")).also {
            verify(it.position in 1..64 && it.idleMS in 1..30_000 && it.retryMS in 100 until it.idleMS, "INVALID_GROUP")
        }
    }
}

// Only prepare can be queued. Each attempt builds a new signed request with
// the original entry and binding. A position is never used as a group snapshot.
internal suspend fun awaitJoinTurn(deadline: Long, progress: (JoinProgress) -> Unit,
    now: () -> Long = ::nowSeconds, pause: suspend (Long) -> Unit = { delay(it) },
    prepare: suspend () -> AdmissionReply): AdmissionReply {
    while (true) {
        currentCoroutineContext().ensureActive()
        verify(now() < deadline, "JOIN_WAIT_TIMEOUT")
        val reply = try { prepare() } catch (e: ChirpException) {
            if (e.status != 429 || e.code != "JOIN_QUEUE_FULL") throw e
            val seconds = e.retryAfterSeconds ?: 1L
            currentCoroutineContext().ensureActive()
            if (seconds !in 1 until (deadline - now())) throw e
            progress(JoinProgress.Full(seconds, deadline))
            pause(seconds * 1000)
            continue
        }
        currentCoroutineContext().ensureActive()
        if (reply.status != "busy") return reply
        val wait = reply.wait ?: throw ChirpException("INVALID_GROUP")
        progress(JoinProgress.Waiting(wait.position, deadline))
        pause(wait.retryMS)
    }
}

internal data class JoinAction(val name: String, val fields: JsonObject = JsonObject(emptyMap()))

/** Owned by one coordinator and one reservation. These keys are never installed during preparation. */
internal class PreparedJoin(val target: JoinTarget, val resident: Boolean) : Closeable {
    var observedAccounts: Closeable? = null
    var consent: JoinConsent? = null
    var consents: Map<String, JoinConsent> = emptyMap()
    var keyPackage = ""
    var welcome = ""
    var confirmation = ""
    var keyStarted = 0L
    val keys = mutableMapOf<String, ByteArray>()
    var ack = false
    val expires = SystemClock.elapsedRealtime() + 18_000

    override fun close() {
        observedAccounts?.close()
        observedAccounts = null
        keys.values.forEach { it.fill(0) }
        keys.clear()
    }
}

/** Ownership passes from the room selector to the call worker, or to exact-entry cleanup on cancellation. */
internal class CommittedJoin(val native: MlsClient, val prepared: PreparedJoin) : Closeable {
    override fun close() { prepared.close(); native.close() }
}

internal class SmoothJoinProtocol(
    private val account: AccountIdentity,
    private val native: MlsClient,
    private val policy: MutualRoom,
    private val binding: EntryBinding,
    private val trust: RoomTrust?,
    private val post: suspend (GroupPosition, String, JsonObject) -> AdmissionReply,
) {
    fun start(base: GroupPosition, raw: JsonObject, resident: Boolean): PreparedJoin {
        val generation = raw.unsigned("generation")
        val members = readGroupMembers(raw, raw.text("phase"))
        val slot = raw.int("first_slot")
        verify(generation > base.generation && slot in 0..1, "INVALID_GROUP")
        val target = JoinTarget(base, base.copy(generation = generation), raw.text("entrant"), rosterHash(members), slot)
        validateMembers(target, members, raw.text("leader"), resident)
        return PreparedJoin(target, resident)
    }

    private fun validateMembers(target: JoinTarget, members: List<GroupMember>, leader: String, resident: Boolean) {
        val ids = members.map { it.identity }
        verify(ids.size >= 2 && ids == ids.distinct().sorted() && leader == ids.first() && target.entrant in ids &&
            (binding.identity != target.entrant) == resident && rosterHash(members) == target.roster &&
            members.map { it.publicKey }.distinct().size == ids.size &&
            members.singleOrNull { it.identity == binding.identity }?.binding == binding, "IDENTITY_CONFLICT")
    }

    private fun locallyTrusted(members: List<GroupMember>): Boolean {
        for (member in members) {
            verify(account.active(member.identity.substringBefore('.'), member.requireBinding().device), "ROOM_IDENTITY_REVOKED")
        }
        return members.all { it.identity == binding.identity || account.trusted(it.identity.substringBefore('.'), it.requireBinding().device) }
    }

    suspend fun step(p: PreparedJoin, raw: JsonObject, current: GroupSnapshot?): JoinAction? {
        val target = p.target
        val phase = raw.text("phase")
        verify(SystemClock.elapsedRealtime() < p.expires && raw.unsigned("generation") == target.position.generation &&
            raw.text("entrant") == target.entrant && raw.int("first_slot") == target.slot &&
            phase in setOf("trust", "finishing_rotation", "collecting", "welcoming", "confirming", "ready"), "INVALID_GROUP")
        val members = readGroupMembers(raw, phase)
        val leader = raw.text("leader")
        validateMembers(target, members, leader, p.resident)
        if (current != null) {
            val rotating = current.rotation?.takeIf { it.phase == "switching" }
            verify(target.base == current.position && target.slot == (current.slot(rotating?.epoch ?: current.status.keyEpoch) xor 1) &&
                members.filter { it.identity != target.entrant }.associate { it.identity to it.binding } ==
                    current.members.associate { it.identity to it.binding }, "IDENTITY_CONFLICT")
        }
        val confirmation = if ("confirmation" in raw) raw.text("confirmation") else ""
        if (phase in setOf("confirming", "ready")) confirmation.base64Bytes(32) else verify(confirmation.isEmpty())
        val group = target.position.groupID
        val votes = (if ("consents" in raw) raw.obj("consents") else null).orEmpty().mapValues { (_, wire) ->
            (wire as? JsonObject ?: throw ChirpException("IDENTITY_INVALID")).decode<JoinConsent>()
        }
        val now = nowSeconds()
        withContext(Dispatchers.Default) {
            validateRoster(policy, group, 0UL, members, confirmation.takeIf(String::isNotEmpty), phase == "ready")
            verify(votes.keys.all { id -> members.any { it.identity == id } } &&
                (phase == "trust" || votes.size == members.size), "IDENTITY_INVALID")
            for (peer in members) votes[peer.identity]?.let {
                it.validate(target, peer.identity, peer.requireBinding().device.leaf, now)
                verify(it.approved, "IDENTITY_INVALID")
            }
        }
        if (p.observedAccounts == null) {
            // Background history refreshes must keep both the current room and this candidate verified.
            p.observedAccounts = account.observePendingRoom(members.map { it.requireBinding().device.accountKey }.toSet())
            account.refresh()
        }
        val approved = locallyTrusted(members)
        var ownVote = p.consent
        if (ownVote == null || ownVote.approved != approved) {
            val vote = JoinConsent(target.base.generation, group, target.roster, target.entrant, target.slot, binding.identity,
                account.version.toLong(), now + 90, approved)
            ownVote = vote.copy(signature = account.local.sign(vote.message()))
            p.consent = ownVote
        }
        if (votes[binding.identity] != ownVote) {
            return JoinAction("admit_consent", buildJsonObject { put("join_consent", ownVote.toWire()) })
        }
        if (!approved || phase == "trust" || phase == "finishing_rotation" || current?.rotation != null) return null
        p.consents = votes
        val self = members.single { it.identity == binding.identity }
        if (phase == "collecting") {
            if (p.keyPackage.isEmpty()) p.keyPackage = withContext(Dispatchers.Default) {
                if (p.resident) native.stagedKeyPackage() else native.keyPackage()
            }
            if (self.keyPackage.isNotEmpty()) {
                verify(self.keyPackage == p.keyPackage, "MLS_PACKAGE_CHANGED")
                return null
            }
            return JoinAction("admit_package", buildJsonObject {
                put("key_package", p.keyPackage)
                put("offer", roundProof(false, group, 0UL, policy.hash, target.roster,
                    digest(p.keyPackage.base64Bytes(32, 16_384)), native::sign))
            })
        }
        if (phase == "welcoming" && leader != self.identity) return null
        if (p.confirmation.isEmpty()) {
            verify(p.keyPackage.isNotEmpty(), "MLS_PACKAGE_CHANGED")
            val welcome = if ("welcome" in raw) raw.text("welcome") else ""
            val targetState = GroupSnapshot(GroupStatus(target.position, 1UL, phase, false), leader, members, welcome, confirmation)
            val authority = account.authorizationHash(members.map { it.requireBinding().device.accountKey })
            withContext(Dispatchers.Default) {
                native.approve(group, members, authority)
                p.keyStarted = SystemClock.elapsedRealtime()
                if (phase == "welcoming") {
                    val result = if (p.resident) native.createStaged(group, members) else native.create(targetState)
                    p.confirmation = result.text("confirmation")
                    p.welcome = result.text("welcome")
                } else {
                    welcome.base64Bytes(32, 131_072)
                    p.confirmation = if (p.resident) native.joinStaged(group, members, welcome) else native.join(targetState)
                }
            }
        }
        if (phase == "welcoming") return JoinAction("admit_publish", buildJsonObject {
            put("confirmation", p.confirmation); put("welcome", p.welcome)
        })
        verify(p.confirmation == confirmation, "MLS_CONFIRMATION_MISMATCH")
        if (!p.ack) {
            withContext(Dispatchers.Default) {
                native.keyLifetimeMillis(p.resident)
                for (member in members) p.keys[member.identity] = native.key(member.identity, p.resident).also {
                    verify(it.size == 32, "MEDIA_KEY_REJECTED")
                }
            }
            p.ack = true
        }
        if (self.ready == null) return JoinAction("admit_ack", buildJsonObject {
            put("confirmation", confirmation)
            put("ready", roundProof(true, group, 0UL, policy.hash, target.roster, confirmation, native::sign))
        })
        return if (!p.resident && phase == "ready") JoinAction("admit_commit") else null
    }

    fun validateCommit(p: PreparedJoin, state: GroupSnapshot) {
        val target = p.target
        verify(p.ack && state.position == target.position && state.status.joinSource == target.base.generation &&
            state.status.phase == "ready" && !state.status.suspended && state.status.keyEpoch == 0UL &&
            state.firstSlot == target.slot && state.confirmation == p.confirmation && p.confirmation.isNotEmpty() &&
            p.keys.keys == state.members.map { it.identity }.toSet(), "MLS_CONFIRMATION_MISMATCH")
        validateMembers(target, state.members, state.leader, p.resident)
        validateRoster(policy, target.position.groupID, 0UL, state.members, state.confirmation)
        val now = nowSeconds()
        verify(locallyTrusted(state.members) && p.consents.size == state.members.size, "IDENTITY_INVALID")
        for (member in state.members) {
            val consent = p.consents[member.identity] ?: throw ChirpException("IDENTITY_INVALID")
            consent.validate(target, member.identity, member.requireBinding().device.leaf, now)
            verify(consent.approved, "IDENTITY_INVALID")
        }
        native.keyLifetimeMillis(p.resident)
    }

    suspend fun adoptTrust(p: PreparedJoin, state: GroupSnapshot) {
        requireNotNull(trust).update(state.members, p.consents)
    }

    suspend fun act(target: JoinTarget, action: JoinAction): AdmissionReply =
        post(target.base, action.name, JsonObject(action.fields + ("join_generation" to JsonPrimitive(target.position.generation))))

    suspend fun abort(base: GroupPosition, generation: ULong) {
        try { post(base, "admit_abort", buildJsonObject { put("join_generation", JsonPrimitive(generation)) }) }
        catch (e: IOException) { if (e is ChirpException && e.sessionFailure != null) throw e }
    }

    suspend fun prepareEntry(config: GroupPosition, deadline: Long, progress: (JoinProgress) -> Unit): PreparedJoin? {
        var prepared: PreparedJoin? = null
        var reservation: Pair<GroupPosition, ULong>? = null
        var transferred = false
        var waiting = true
        var full = false
        try {
            val now = nowSeconds()
            val waitUntil = minOf(deadline, now + 20)
            val result = withTimeout((waitUntil - now) * 1000L) {
                var reply = awaitJoinTurn(waitUntil, {
                    full = it is JoinProgress.Full
                    progress(it)
                }) { post(config, "admit_prepare", JsonObject(emptyMap())) }
                waiting = false
                progress(JoinProgress.Preparing)
                while (reply.status != "committed") {
                    when (reply.status) {
                        "fallback" -> return@withTimeout null
                        "pending" -> {
                            val base = requireNotNull(reply.base)
                            val raw = requireNotNull(reply.candidate)
                            val position = base to raw.unsigned("generation")
                            verify(reservation == null || reservation == position, "GROUP_CHANGED")
                            reservation = position
                            if (raw.text("phase") == "fallback") return@withTimeout null
                            val p = prepared ?: start(base, raw, false).also { prepared = it }
                            verify(base == p.target.base, "GROUP_CHANGED")
                            val next = step(p, raw, null) ?: JoinAction("admit_status", buildJsonObject {
                                put("revision", JsonPrimitive(reply.revision))
                            })
                            while (true) {
                                try { reply = act(p.target, next); break } catch (e: IOException) {
                                    if (next.name != "admit_commit" || e is ChirpException &&
                                        (e.code == "MAINTENANCE_ACTIVE" || e.status !in 500..599 && e.status != 408)) throw e
                                    // The commit may have succeeded. Retry the exact target with a fresh request nonce.
                                    delay(250)
                                }
                            }
                        }
                        "aborted" -> throw ChirpException("ADMISSION_EXPIRED")
                        else -> throw ChirpException("GROUP_CHANGED")
                    }
                }
                val p = prepared ?: throw ChirpException("GROUP_CHANGED")
                validateCommit(p, requireNotNull(reply.committed))
                p
            }
            transferred = result != null
            return result
        } catch (_: TimeoutCancellationException) {
            currentCoroutineContext().ensureActive()
            throw ChirpException(if (!waiting) "GROUP_TRANSITION_TIMEOUT" else if (full) "JOIN_QUEUE_FULL" else "JOIN_WAIT_TIMEOUT")
        } finally {
            if (!transferred) {
                try {
                    (reservation ?: if (waiting) config to 0UL else null)?.let { (base, generation) ->
                        withContext(NonCancellable) {
                            kotlinx.coroutines.withTimeoutOrNull(1_000) {
                                try { post(base, "admit_cancel", buildJsonObject { put("join_generation", JsonPrimitive(generation)) }) }
                                catch (_: IOException) { /* SessionRepository also releases the exact entry. */ }
                            }
                        }
                    }
                } finally { prepared?.close() }
            }
        }
    }
}
