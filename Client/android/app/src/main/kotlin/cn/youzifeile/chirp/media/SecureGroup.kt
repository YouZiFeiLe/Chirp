package cn.youzifeile.chirp.media

import android.os.SystemClock
import cn.youzifeile.chirp.data.Admission
import cn.youzifeile.chirp.data.ChirpException
import cn.youzifeile.chirp.data.SessionRepository
import cn.youzifeile.chirp.data.text
import cn.youzifeile.chirp.data.unsigned
import cn.youzifeile.chirp.data.verify
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

internal interface GroupMedia {
    val gate: MediaGate
    fun granted(index: Int)
    fun pause()
    suspend fun prepareKeys(keys: Map<String, ByteArray>, index: Int)
    suspend fun switchKeys(index: Int)
    fun retireKeys(index: Int)
    suspend fun handoff(source: String, next: GroupSnapshot, keys: Map<String, ByteArray>, permit: MediaPermit)
}

internal class SecureGroup(
    private val session: SessionRepository,
    private val admission: Admission,
    private val install: suspend (GroupSnapshot, Map<String, ByteArray>) -> GroupMedia,
    private val closeMedia: suspend () -> Unit,
    private val makeNative: (String) -> MlsClient = ::MlsNative,
    private val makeTransport: (SessionRepository, Admission, MlsClient) -> GroupServing,
    private val wall: () -> Long = System::currentTimeMillis,
    private val monotonic: () -> Long = { SystemClock.elapsedRealtime() },
    private val cryptoDispatcher: CoroutineDispatcher = Dispatchers.Default,
) {
    suspend fun run(held: StateFlow<Boolean> = MutableStateFlow(false)): Nothing {
        val committed = admission.takePrepared()
        try {
            return (committed?.native ?: makeNative(admission.identity)).use { native -> run(native, committed?.prepared, held) }
        } finally { committed?.prepared?.close() }
    }

    private suspend fun run(native: MlsClient, initialJoin: PreparedJoin?, held: StateFlow<Boolean>): Nothing {
        val transport = makeTransport(session, admission, native)
        var bootstrap = initialJoin
        var retired: GroupPosition? = null
        held.collectLatest { paused ->
            var failures = 0
            while (true) {
                try {
                    try {
                        val config = transport.config()
                        var next = transport.snapshot(config, "join")
                        if (paused) {
                            retired = next.position
                            // Keep only membership heartbeats. No MLS media leases are requested on hold.
                            while (transport.pulse(next, "heartbeat").status.position == next.position) {
                                delay(2_000)
                            }
                        } else {
                            if (next.position == retired) next = transport.snapshot(next.position, "refresh")
                            val prepared = bootstrap?.takeIf { it.target.position == next.position }
                            Round(transport, native, next, retire = { retired = it }, onReady = { failures = 0 }).run(prepared)
                        }
                    } finally {
                        bootstrap?.close()
                        bootstrap = null
                        withContext(NonCancellable) { native.clear(); closeMedia() }
                    }
                } catch (e: IOException) {
                    if (e is ChirpException && (e.status in setOf(401, 403, 404) ||
                            e.code in setOf("ADMISSION_EXPIRED", "IDENTITY_KEY_CHANGED", "ROOM_IDENTITY_REVOKED",
                                "IDENTITY_BLACKLISTED", "IDENTITY_INVALID", "IDENTITY_CONFLICT", "IDENTITY_HISTORY_CHANGED",
                                "MLS_CONFIRMATION_MISMATCH"))) throw e
                    if (++failures >= 8) throw e
                    delay((200L shl (failures - 1)).coerceAtMost(2000))
                }
            }
        }
        error("Group hold flow completed")
    }

    private inner class Round(
        val transport: GroupServing,
        val native: MlsClient,
        initial: GroupSnapshot,
        val retire: (GroupPosition) -> Unit,
        val onReady: () -> Unit,
    ) {
        var state = initial
        var media: GroupMedia? = null
        val connected get() = requireNotNull(media)
        var watching = false
        var newest = 0UL
        var newestRotation = 0UL
        var authorizedRevision: ULong? = null
        var keyStarted = 0L
        var keyDeadline = 0L
        val progress = Channel<Unit>(Channel.CONFLATED)
        val leases = MutableStateFlow(initial.position to 0UL)
        var leaseRequest: Deferred<GroupPulse>? = null
        var activationReply: CompletableDeferred<Unit>? = null
        var sendingEpoch = 0UL
        var retirement: Job? = null
        var rotation: StagedRotation? = null
        var prepared: PreparedJoin? = null
        var rejected: Pair<GroupPosition, ULong>? = null

        fun expectedJoin(generation: ULong, source: ULong) = prepared?.let {
            it.ack && it.target.base == state.position && source == state.position.generation && generation == it.target.position.generation
        } == true

        fun observe(revision: ULong, generation: ULong = 0UL, source: ULong = 0UL, rotationRevision: ULong = 0UL) {
            if (revision > newest || rotationRevision > newestRotation) progress.trySend(Unit)
            newest = maxOf(newest, revision)
            newestRotation = maxOf(newestRotation, rotationRevision)
            val active = authorizedRevision ?: return
            if (revision > active && !expectedJoin(generation, source)) {
                connected.gate.revoke()
                throw ChirpException("GROUP_CHANGED")
            }
        }

        fun observe(status: GroupStatus) =
            observe(status.revision, status.position.generation, status.joinSource, status.rotationRevision)

        suspend fun run(bootstrap: PreparedJoin?): Unit = coroutineScope {
            val watcher = launch(start = CoroutineStart.UNDISPATCHED) {
                transport.watch(state.position).collect {
                    if (!watching) progress.trySend(Unit)
                    watching = true
                    observe(it.revision, it.generation, it.joinSource, it.rotationRevision)
                }
                throw ChirpException("GROUP_EVENTS_CLOSED")
            }
            val trustWatcher = launch(start = CoroutineStart.UNDISPATCHED) {
                transport.trustReady.collect { if (it) progress.trySend(Unit) }
            }
            val heartbeats = launch { heartbeat() }
            try {
                establish(bootstrap)
                leases.value = state.position to 0UL
                val leasing = launch { renewLeases(this@coroutineScope) }
                try {
                    while (isActive) advance(this)
                } finally { leasing.cancel(); retirement?.cancel() }
            } finally {
                prepared?.close()
                media?.gate?.revoke()
                media?.pause()
                watcher.cancel()
                trustWatcher.cancel()
                heartbeats.cancel()
            }
        }

        suspend fun heartbeat() {
            while (true) {
                delay(2000)
                val requested = state
                val status = transport.pulse(requested, "heartbeat").status
                if (requested.position != state.position) continue
                if (status.suspended || status.position.session != state.position.session ||
                    authorizedRevision != null && status.position != state.position && !expectedJoin(status.position.generation, status.joinSource)) {
                    media?.gate?.revoke()
                    throw ChirpException("GROUP_CHANGED")
                }
                observe(status)
            }
        }

        suspend fun installMedia(keys: Map<String, ByteArray>) {
            try { media = withTimeout(8000) { install(state, keys) } }
            catch (_: TimeoutCancellationException) { throw ChirpException("MEDIA_CONNECT_TIMEOUT") }
        }

        suspend fun establish(bootstrap: PreparedJoin?) {
            var working: GroupPosition? = null
            var pkg = ""
            var confirmation = ""
            var sentAck = false
            var deadline = monotonic() + 25_000
            if (bootstrap != null) {
                retire(state.position)
                val joins = transport.admissions ?: throw ChirpException("GROUP_CHANGED")
                joins.validateCommit(bootstrap, state)
                joins.adoptTrust(bootstrap, state)
                working = state.position
                confirmation = bootstrap.confirmation
                keyStarted = bootstrap.keyStarted
                keyDeadline = monotonic() + native.keyLifetimeMillis()
                try { installMedia(bootstrap.keys) } finally { bootstrap.close() }
                sentAck = true
            }
            while (monotonic() < deadline) {
                verify(!state.status.suspended, "GROUP_SUSPENDED")
                if (working != state.position) {
                    media?.pause()
                    closeMedia()
                    media = null
                    native.clear()
                    working = state.position
                    retire(state.position)
                    pkg = ""; confirmation = ""; sentAck = false
                }
                try {
                    if (!transport.approve(state)) {
                        verify(media == null && confirmation.isEmpty(), "GROUP_CHANGED")
                        deadline = monotonic() + 25_000
                    } else when (state.status.phase) {
                        "collecting" -> {
                            val own = state.members.single { it.identity == admission.identity }
                            if (pkg.isEmpty()) pkg = withContext(cryptoDispatcher) { native.keyPackage() }
                            verify(own.keyPackage.isEmpty() || own.keyPackage == pkg, "MLS_PACKAGE_CHANGED")
                            if (own.keyPackage.isEmpty()) {
                                state = transport.snapshot(state.position, "package", buildJsonObject { put("key_package", pkg) })
                                continue
                            }
                        }
                        "welcoming" -> if (state.leader == admission.identity) {
                            keyStarted = monotonic()
                            val created = withContext(cryptoDispatcher) { native.create(state) }
                            confirmation = created.text("confirmation")
                            state = transport.snapshot(state.position, "publish", buildJsonObject {
                                put("welcome", created.text("welcome")); put("confirmation", confirmation)
                            })
                            continue
                        }
                        "confirming", "ready" -> {
                            if (confirmation.isEmpty()) {
                                keyStarted = monotonic()
                                confirmation = withContext(cryptoDispatcher) { native.join(state) }
                            }
                            verify(confirmation == state.confirmation, "MLS_CONFIRMATION_MISMATCH")
                            if (media == null) {
                                val keys = linkedMapOf<String, ByteArray>()
                                try {
                                    withContext(cryptoDispatcher) {
                                        keyDeadline = monotonic() + native.keyLifetimeMillis()
                                        for (member in state.members) keys[member.identity] = native.key(member.identity)
                                    }
                                    installMedia(keys)
                                } finally { keys.values.forEach { it.fill(0) } }
                            }
                            if (!sentAck) {
                                state = transport.snapshot(state.position, "ack", buildJsonObject { put("confirmation", confirmation) })
                                sentAck = true
                                continue
                            }
                            if (state.status.phase == "ready" && watching && newest <= state.status.revision) {
                                verify(connected.gate.groupID == state.position.groupID, "GROUP_CHANGED")
                                return
                            }
                        }
                    }
                } catch (e: ChirpException) { if (e.code != "GROUP_CONFLICT") throw e }
                if (newest <= state.status.revision) withTimeoutOrNull(350) { progress.receive() }
                state = transport.snapshot(state.position, "snapshot")
            }
            throw ChirpException("GROUP_TRANSITION_TIMEOUT")
        }

        fun permitFor(snapshot: GroupSnapshot, epoch: ULong, reply: GroupPulse, start: Long, mono: Long): MediaPermit {
            val status = reply.status
            verify(status.position == snapshot.position && status.revision == snapshot.status.revision &&
                status.joinSource == snapshot.status.joinSource && !status.suspended && status.phase == "ready" &&
                status.keyEpoch == epoch && newest <= status.revision && reply.leaseMillis > 0, "GROUP_LEASE_LOST")
            val duration = minOf(reply.leaseMillis.toLong(), session.login.expiresAt * 1000 - start,
                keyDeadline - mono, transport.contentMillis(snapshot.members))
            return MediaPermit(snapshot.position.groupID, start + duration, mono + duration, epoch, snapshot.firstSlot, status.revision)
        }

        fun retireLater(scope: CoroutineScope, index: Int) {
            retirement?.cancel()
            retirement = scope.launch { delay(1000); connected.retireKeys(index) }
        }

        suspend fun renewLeases(scope: CoroutineScope) {
            while (true) {
                val expected = leases.value
                val snapshot = state
                val epoch = expected.second
                val active = authorizedRevision
                val remaining = if (active != null) connected.gate.remaining() else 2500L
                verify(remaining > 0, "GROUP_LEASE_LOST")
                if (active != null && newest > active) {
                    // Only the remaining source lease may bridge a verified membership handoff.
                    withTimeoutOrNull(minOf(remaining, 100)) { leases.first { it != expected } }
                    continue
                }
                val start = wall()
                val mono = monotonic()
                try {
                    val reply = supervisorScope {
                        val request = async { withTimeout(remaining) { transport.pulse(snapshot, "lease", epoch) } }
                        leaseRequest = request
                        try { request.await() } finally { leaseRequest = null }
                    }
                    if (leases.value != expected) continue
                    observe(reply.status)
                    if (active != null && newest > active && !reply.status.suspended) continue
                    val permit = permitFor(snapshot, epoch, reply, start, mono)
                    connected.gate.grant(permit)
                    val index = snapshot.slot(epoch)
                    if (sendingEpoch != epoch) {
                        connected.switchKeys(index)
                        sendingEpoch = epoch
                        retireLater(scope, 1 - index)
                    }
                    connected.granted(index)
                    if (authorizedRevision == null) {
                        authorizedRevision = snapshot.status.revision
                        onReady()
                        progress.trySend(Unit)
                    }
                    val renewAfter = minOf(1000, (permit.remaining(wall(), monotonic()) / 3).coerceAtLeast(1))
                    withTimeoutOrNull(renewAfter) { leases.first { it != expected } }
                } catch (e: ChirpException) {
                    if (e.status != 409 || e.code != "GROUP_CHANGED") throw e
                    if (expected == leases.value) {
                        val pending = activationReply ?: throw e
                        val left = connected.gate.remaining()
                        verify(left > 0 && withTimeoutOrNull(left) { pending.await(); true } == true &&
                            expected != leases.value, "GROUP_LEASE_LOST")
                    }
                } catch (e: CancellationException) {
                    currentCoroutineContext().ensureActive()
                    if (expected == leases.value) throw ChirpException("GROUP_LEASE_LOST")
                }
            }
        }

        suspend fun receive(next: GroupSnapshot, scope: CoroutineScope) {
            observe(next.status)
            verify(!next.status.suspended, "GROUP_CHANGED")
            if (next.position != state.position) promote(next, scope)
            state = next
        }

        suspend fun promote(next: GroupSnapshot, scope: CoroutineScope) {
            val p = prepared ?: throw ChirpException("GROUP_CHANGED")
            val joins = transport.admissions ?: throw ChirpException("GROUP_CHANGED")
            joins.validateCommit(p, next)
            joins.adoptTrust(p, next)
            val mono = monotonic()
            val start = wall()
            val left = connected.gate.remaining()
            verify(left > 0, "GROUP_LEASE_LOST")
            val reply = withTimeoutOrNull(left) { transport.pulse(next, "lease", 0UL) } ?: throw ChirpException("GROUP_LEASE_LOST")
            joins.validateCommit(p, next)
            keyStarted = p.keyStarted
            keyDeadline = monotonic() + native.keyLifetimeMillis(staged = true)
            val permit = permitFor(next, 0UL, reply, start, mono)
            verify(permit.remaining(wall(), monotonic()) > 0, "GROUP_LEASE_LOST")
            native.activateStaged(next.position.groupID)
            connected.handoff(state.position.groupID, next, p.keys, permit)
            retire(next.position)
            p.close()
            prepared = null
            rotation = null
            authorizedRevision = next.status.revision
            sendingEpoch = 0UL
            state = next
            val previousRequest = leaseRequest
            leases.value = next.position to 0UL
            previousRequest?.cancel()
            retireLater(scope, 1 - next.firstSlot)
        }

        fun discardJoin() {
            val p = prepared ?: return
            try { if (p.keyPackage.isNotEmpty()) native.discardStaged() }
            finally { p.close(); prepared = null }
        }

        suspend fun prepareResident(raw: JsonObject): Boolean {
            val joins = transport.admissions ?: throw ChirpException("INVALID_GROUP")
            val target = try { raw.unsigned("generation") } catch (_: ChirpException) {
                discardJoin()
                return false
            }
            if (rejected == (state.position to target)) return false
            if (prepared?.target?.position?.generation != target) discardJoin()
            val action = try {
                val p = prepared ?: joins.start(state.position, raw, true).also { prepared = it }
                joins.step(p, raw, state)
            } catch (e: Exception) {
                if (e !is IOException && e !is SerializationException ||
                    e is ChirpException && e.sessionFailure != null) throw e
                rejected = state.position to target
                discardJoin()
                joins.abort(state.position, target)
                return true
            } ?: return false
            try { joins.act(requireNotNull(prepared).target, action) }
            catch (e: IOException) {
                if (e is ChirpException && (e.sessionFailure != null || e.code == "ADMISSION_EXPIRED")) throw e
                // Reconcile a dropped write response (including the last ACK) with a fresh full snapshot.
            }
            return true
        }

        suspend fun advance(scope: CoroutineScope) {
            val revision = authorizedRevision
            if (revision == null) { withTimeoutOrNull(100) { progress.receive() }; return }
            verify(connected.gate.remaining() > 0, "GROUP_LEASE_LOST")
            if (newest > revision) { receive(transport.snapshot(state.position, "snapshot"), scope); return }
            verify(transport.contentMillis(state.members) > 0, "GROUP_CHANGED")
            verify(monotonic() - keyStarted < 90_000, "GROUP_REKEY_REQUIRED")
            val routine = state.rotation
            val raw = state.joinCandidate
            if (routine == null) {
                verify(state.status.keyEpoch == leases.value.second, "MLS_CONFIRMATION_MISMATCH")
                rotation?.let {
                    if (!it.activated) {
                        native.discardStaged()
                        if (it.installed) connected.retireKeys(state.slot(it.epoch))
                    }
                }
                rotation = null
            }
            if (raw == null || (raw["phase"] as? JsonPrimitive)?.content == "fallback") discardJoin()
            else if ((routine != null || sendingEpoch == leases.value.second) && prepareResident(raw)) {
                receive(transport.snapshot(state.position, "snapshot"), scope)
                return
            }
            if (routine != null && advanceRotation(routine, scope)) return
            if (newestRotation <= state.status.rotationRevision) {
                withTimeoutOrNull(if (routine != null || raw != null) 250 else 1000) { progress.receive() }
                if (routine == null && raw == null && newestRotation <= state.status.rotationRevision && newest <= revision) return
            }
            receive(transport.snapshot(state.position, "snapshot"), scope)
        }

        suspend fun rotationAction(op: String, round: GroupRotation, scope: CoroutineScope,
            fields: JsonObjectBuilder.() -> Unit) {
            val next = try {
                transport.snapshot(state.position, op, buildJsonObject {
                    put("key_epoch", JsonPrimitive(round.epoch)); fields()
                })
            } catch (e: ChirpException) {
                if (e.status != 409 || op == "rotation_activate") throw e
                // A join can preempt a routine write and can itself be cancelled before this read.
                transport.snapshot(state.position, "snapshot").also {
                    if (it.rotation != null || it.position != state.position || it.status.revision != state.status.revision ||
                        it.status.keyEpoch != state.status.keyEpoch) throw e
                }
            }
            receive(next, scope)
        }

        suspend fun advanceRotation(r: GroupRotation, scope: CoroutineScope): Boolean {
            verify(transport.approve(state, r), "GROUP_CHANGED")
            val epoch = leases.value.second
            verify(r.epoch == epoch || epoch < ULong.MAX_VALUE && r.epoch == epoch + 1UL, "MLS_CONFIRMATION_MISMATCH")
            val group = state.position.groupID + "/key/" + r.epoch
            val staged = rotation
            if (staged == null || staged.epoch != r.epoch) {
                verify(r.epoch == epoch + 1UL && r.phase == "collecting", "MLS_CONFIRMATION_MISMATCH")
                retirement?.cancel()
                rotation = StagedRotation(r.epoch, monotonic())
                val pkg = withContext(cryptoDispatcher) { native.stagedKeyPackage() }
                rotationAction("rotation_package", r, scope) { put("key_package", pkg) }
                return true
            }
            verify(monotonic() - staged.started < 15_000, "GROUP_REKEY_REQUIRED")
            if (r.phase == "welcoming" && state.leader == admission.identity && staged.confirmation.isEmpty()) {
                staged.born = monotonic()
                val created = withContext(cryptoDispatcher) { native.createStaged(group, r.members) }
                staged.confirmation = created.text("confirmation")
                rotationAction("rotation_publish", r, scope) { put("welcome", created.text("welcome")); put("confirmation", staged.confirmation) }
                return true
            }
            if (r.phase in setOf("confirming", "ready", "switching") && !staged.confirmed) {
                if (staged.confirmation.isEmpty()) {
                    staged.born = monotonic()
                    staged.confirmation = withContext(cryptoDispatcher) { native.joinStaged(group, r.members, r.welcome) }
                }
                verify(staged.confirmation == r.confirmation, "MLS_CONFIRMATION_MISMATCH")
                val keys = linkedMapOf<String, ByteArray>()
                try {
                    withContext(cryptoDispatcher) {
                        staged.deadline = monotonic() + native.keyLifetimeMillis(staged = true)
                        r.members.forEach { keys[it.identity] = native.key(it.identity, staged = true) }
                    }
                    verify(connected.gate.remaining() > 0, "GROUP_LEASE_LOST")
                    connected.prepareKeys(keys, state.slot(r.epoch))
                    staged.installed = true
                } finally { keys.values.forEach { it.fill(0) } }
                rotationAction("rotation_ack", r, scope) { put("confirmation", staged.confirmation) }
                staged.confirmed = true
                return true
            }
            if (r.phase != "switching" || staged.activated) return false
            verify(staged.installed && staged.confirmed && staged.confirmation == r.confirmation, "MLS_CONFIRMATION_MISMATCH")
            verify(staged.deadline > monotonic(), "MEDIA_KEY_REJECTED")
            withContext(cryptoDispatcher) { native.activateStaged(group) }
            val pending = CompletableDeferred<Unit>()
            activationReply = pending
            try {
                rotationAction("rotation_activate", r, scope) { put("confirmation", staged.confirmation) }
                keyStarted = staged.born; keyDeadline = staged.deadline
                staged.activated = true
                val previousRequest = leaseRequest
                leases.value = state.position to r.epoch
                previousRequest?.cancel()
            } finally { activationReply = null; pending.complete(Unit) }
            return true
        }
    }

    private class StagedRotation(val epoch: ULong, val started: Long) {
        var born = 0L
        var deadline = 0L
        var confirmation = ""
        var installed = false
        var confirmed = false
        var activated = false
    }
}
