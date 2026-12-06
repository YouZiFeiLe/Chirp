package cn.youzifeile.chirp.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

internal const val MAX_TIMESTAMP = 253402300799L

@Serializable
internal data class Maintenance(
    val revision: Long,
    val active: Boolean,
    @SerialName("started_at") val startedAt: Long,
    @SerialName("deadline_at") val deadlineAt: Long,
) {
    fun validate() {
        verify(revision >= 0 && if (active) revision > 0 && startedAt in 1 until deadlineAt && deadlineAt <= MAX_TIMESTAMP
            else startedAt == 0L && deadlineAt == 0L)
    }

    companion object { val Off = Maintenance(0, false, 0, 0) }
}

// Display only. Never feed this clock into the identity, signature or media lease checks.
internal data class ServerSample(val seconds: Long, val elapsedMS: Long) {
    fun now(elapsed: Long): Long = seconds + (elapsed - elapsedMS).coerceAtLeast(0) / 1000
}

internal enum class AttachmentConnection { Connected, Grace, Disconnected, Unavailable, Unknown }

internal data class EntryDiagnostics(
    val room: String, val entry: String, val expires: Long, val stream: AttachmentConnection,
    val uploads: Int, val paused: Int, val pending: Int,
)

internal data class PersonalDiagnostics(
    val time: ServerSample, val loginExpires: Long, val deviceExpires: Long, val admission: EntryDiagnostics?,
) {
    fun current(room: String?, entry: String?, now: Long): EntryDiagnostics? =
        admission?.takeIf { it.room == room && it.entry == entry && now < minOf(it.expires, loginExpires, deviceExpires) }
}

internal fun parseDiagnostics(value: JsonObject, elapsedMS: Long, loginExpires: Long, deviceExpires: Long): PersonalDiagnostics {
    val now = value.long("server_time")
    verify(now in 1..MAX_TIMESTAMP && value.long("credential_expires_at") == loginExpires &&
        value.long("device_expires_at") == deviceExpires && loginExpires in (now + 1)..MAX_TIMESTAMP &&
        deviceExpires in (now + 1)..MAX_TIMESTAMP)
    val entry = if (value["admission"] == JsonNull) null else value.obj("admission").let { a ->
        val stream = when (a.text("attachment_stream")) {
            "connected" -> AttachmentConnection.Connected
            "grace" -> AttachmentConnection.Grace
            "disconnected" -> AttachmentConnection.Disconnected
            "unavailable" -> AttachmentConnection.Unavailable
            else -> AttachmentConnection.Unknown
        }
        EntryDiagnostics(a.text("room_id"), a.text("entry_id"), a.long("admission_expires_at"), stream,
            a.int("uploads"), a.int("paused_uploads"), a.int("pending_downloads")).also {
            verify(roomIDPattern.matches(it.room) && entryIDPattern.matches(it.entry) && it.expires in (now + 1)..loginExpires &&
                listOf(it.uploads, it.paused, it.pending).all { n -> n in 0..4096 })
        }
    }
    return PersonalDiagnostics(ServerSample(now, elapsedMS), loginExpires, deviceExpires, entry)
}

internal enum class ExpiryKind(val early: Long, val urgent: Long) {
    Login(30 * 60, 5 * 60), Device(7 * 86400, 86400),
}

internal data class ExpiryReminder(val kind: ExpiryKind, val deadline: Long, val threshold: Long) {
    fun fingerprint(origin: String, identity: String): String =
        digest(message("Chirp local expiry reminder", origin, identity, kind.name, deadline.toString(), threshold.toString()))
}

internal fun ExpiryKind.reminder(deadline: Long, now: Long): ExpiryReminder? {
    val left = deadline - now
    if (left > early) return null
    return ExpiryReminder(this, deadline, when {
        left <= 0 -> 0L
        left <= urgent -> urgent
        else -> early
    })
}

internal sealed interface JoinProgress {
    data object Preparing : JoinProgress
    data class Waiting(val position: Int, val expiresAt: Long) : JoinProgress
    data class Full(val retrySeconds: Long, val expiresAt: Long) : JoinProgress
    data object ConfirmFallback : JoinProgress
}
