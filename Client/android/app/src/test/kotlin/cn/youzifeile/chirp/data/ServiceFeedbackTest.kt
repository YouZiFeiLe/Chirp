package cn.youzifeile.chirp.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class ServiceFeedbackTest {
    private val entry = "entry_" + "a".repeat(32)
    private val admission = buildJsonObject {
        put("room_id", "garden")
        put("entry_id", entry)
        put("admission_expires_at", 150)
        put("attachment_stream", "grace")
        put("uploads", 4)
        put("paused_uploads", 2)
        put("pending_downloads", 3)
    }

    private fun report(a: JsonElement = admission, login: Long = 200, device: Long = 300) =
        parseDiagnostics(buildJsonObject {
            put("server_time", 100)
            put("credential_expires_at", 200)
            put("device_expires_at", 300)
            put("admission", a)
        }, 7_000, login, device)

    @Test fun onlyTheExactLiveAdmissionGetsRemoteStatistics() {
        val d = report()
        assertEquals(100L, d.time.now(6_000))
        assertEquals(149L, d.time.now(56_999))
        assertEquals(EntryDiagnostics("garden", entry, 150, AttachmentConnection.Grace, 4, 2, 3),
            d.current("garden", entry, 149))
        assertNull(d.current("another", entry, 149))
        assertNull(d.current("garden", entry.reversed(), 149))
        assertNull(d.current("garden", entry, d.time.now(57_000)))
        assertNull(report(JsonNull).admission)
        assertThrows(ChirpException::class.java) { report(login = 201) }
        assertThrows(ChirpException::class.java) { report(device = 301) }
        assertThrows(ChirpException::class.java) { report(JsonObject(admission + ("uploads" to JsonPrimitive(-1)))) }
        assertEquals(AttachmentConnection.Unknown, report(JsonObject(admission +
            ("attachment_stream" to JsonPrimitive("future")))).admission?.stream)
    }

    @Test fun remindersAreScopedToIdentityOriginDeadlineAndThreshold() {
        for (kind in ExpiryKind.entries) {
            val end = 2_000_000L
            assertNull(kind.reminder(end, end - kind.early - 1))
            val early = requireNotNull(kind.reminder(end, end - kind.early))
            val urgent = requireNotNull(kind.reminder(end, end - kind.urgent))
            assertEquals(early, kind.reminder(end, end - kind.urgent - 1))
            assertEquals(urgent, kind.reminder(end, end - 1))
            val key = early.fingerprint("server", "identity")
            assertNotEquals(key, urgent.fingerprint("server", "identity"))
            assertNotEquals(key, early.fingerprint("other", "identity"))
            assertNotEquals(key, early.fingerprint("server", "other"))
            assertNotEquals(key, early.copy(deadline = end + 1).fingerprint("server", "identity"))
            assertFalse(key.contains("identity"))
        }
    }

    @Test fun maintenanceRequiresExplicitReleaseEvenWhenOverdue() {
        val active = Maintenance(2, true, 100, 200)
        active.validate()
        assertTrue(ServerSample(250, 5).now(100) > active.deadlineAt && active.active)
        Maintenance.Off.validate()
        assertThrows(ChirpException::class.java) { active.copy(active = false).validate() }
        assertThrows(ChirpException::class.java) { active.copy(deadlineAt = 99).validate() }
        assertFalse(ChirpException("MAINTENANCE_ACTIVE", 503).temporaryAttachmentError())
        assertTrue(ChirpException("SERVER_UNAVAILABLE", 503).temporaryAttachmentError())
    }

    @Test fun missingSummaryIsHiddenAndOnlyTerminalDetailReportsCleanup() {
        fun delivery(pending: Int?, received: Int = 1, skipped: Int = 2, state: String = "completed", copy: String? = null) =
            readDelivery(buildJsonObject {
                if (pending != null) putJsonObject("delivery") {
                    put("pending", pending)
                    put("received", received)
                    put("skipped", skipped)
                }
                if (copy != null) put("server_copy", copy)
            }, state, 7UL, 1234)
        assertNull(delivery(null, copy = "removed"))
        assertEquals(0, delivery(0, 0, 0)?.counts?.total)
        assertEquals(6, delivery(3)?.counts?.total)
        assertNull(delivery(3, copy = "removed")?.copyState)
        assertNull(delivery(0, state = "delivered")?.copyState)
        assertEquals(ServerCopy.Removed, delivery(0, state = "delivered", copy = "removed")?.copyState)
        assertEquals(ServerCopy.Pending, delivery(0, state = "expired", copy = "cleanup_pending")?.copyState)
        assertEquals(ServerCopy.Unknown, delivery(0, state = "cancelled", copy = "unknown")?.copyState)
        assertThrows(ChirpException::class.java) { delivery(-1) }
        assertThrows(ChirpException::class.java) { delivery(255) }
        assertThrows(ChirpException::class.java) { delivery(1, state = "expired") }
    }
}
