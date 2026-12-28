package cn.youzifeile.chirp.data

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeout

// The authenticated tunnel selects the account. Neither request accepts a target ID.
internal suspend fun TunnelRequests.accountDeletionChallenge(): ByteArray {
    val challenge = try { post("/account/delete/challenge") }
    catch (e: ChirpException) {
        if (e.status == 404) invalid("ACCOUNT_DELETION_UNAVAILABLE")
        throw e
    }
    return challenge.bytes(1568)
}

internal enum class DeletionReceipt { Deleted, Uncertain }

/** Once submitted, never replay the mutation. Only a complete 200 / CBOR null
 * permits local erasure. A definite refusal leaves the signed-in account intact. */
internal suspend fun TunnelRequests.submitAccountDeletion(mac: ByteArray): DeletionReceipt {
    currentCoroutineContext().ensureActive()
    val wire = Cbor.encode(fields("mac" to mac.bytes(48)))
    val reply = try {
        withTimeout(25_000) { request("/account/delete", wire) }
    } catch (e: Exception) {
        if (e is ChirpException && e.status == 404) invalid("ACCOUNT_DELETION_UNAVAILABLE")
        return DeletionReceipt.Uncertain
    } finally { wire.fill(0) }
    return when {
        reply.status == 200 && reply.body == null -> DeletionReceipt.Deleted
        reply.status == 409 && reply.body == "LAST_ADMIN" -> invalid("LAST_ADMIN")
        reply.status == 404 -> invalid("ACCOUNT_DELETION_UNAVAILABLE")
        reply.status in 400..499 -> throw reply.failure()
        else -> DeletionReceipt.Uncertain
    }
}
