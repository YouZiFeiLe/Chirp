package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.media.EntryBinding
import cn.youzifeile.chirp.media.GroupMember
import cn.youzifeile.chirp.media.rosterHash
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Test

class IdentityVectorTest {
    private fun vector(name: String) = javaClass.getResourceAsStream("/$name")!!.use { parseObject(it.readBytes()) }

    @Test fun incompleteRecoveryRecordsAreNeverRebuiltOrOverwritten() = kotlinx.coroutines.test.runTest {
        val backup = ByteArray(71)
        val current = SetupRecord(backup = base64(backup), backupRoot = base64(ByteArray(32)),
            exported = true, confirmed = true, confirmedDigest = digest(backup))
        val record = current.toWire()
        val vault = object : IdentityStorage {
            var contents = record.toString()
            override suspend fun read(scope: String) = contents
            override suspend fun write(scope: String, contents: String) { error("Unexpected identity write") }
        }
        assertEquals(current, IdentitySetup.loadRecord(vault, "test"))
        for (field in listOf("backupRoot", "confirmedDigest", "active", "candidate")) {
            vault.contents = kotlinx.serialization.json.JsonObject(record - field).toString()
            val error = runCatching { IdentitySetup.loadRecord(vault, "test") }.exceptionOrNull()
            assertEquals("IDENTITY_STORAGE_INVALID", (error as? ChirpException)?.code)
        }
        assertThrows(ChirpException::class.java) { current.copy(backupRoot = null) }
        assertThrows(ChirpException::class.java) { current.copy(confirmedDigest = "wrong") }
    }

    @Test fun serverClockSkewDoesNotExtendDeviceActivation() {
        val now = 10_000L
        val grant = IdentityGrant("token", "account", "name", "origin", "", now + 302)
        assertEquals(now + 300, grant.receivedAt(now).expires)
        assertEquals(now + 290, grant.copy(expires = now + 290).receivedAt(now).expires)
        assertThrows(ChirpException::class.java) { grant.copy(expires = now + 306).receivedAt(now) }
        assertThrows(ChirpException::class.java) { grant.copy(expires = now).receivedAt(now) }
    }

    @Test fun certificateBindingAndRosterMatchSharedV5Vector() {
        val sample = vector("v5.json")
        val identity = sample.obj("device").decode<DeviceIdentity>()
        identity.validate(sample.long("now"))
        val hashes = sample.obj("hashes")
        assertEquals(hashes.text("certificate"), identity.certificates.last().hash())
        assertEquals(hashes.text("device"), identity.hash())
        val binding = sample.obj("binding").decode<EntryBinding>()
        verifySignature(identity.leaf, binding.signature, binding.message())
        assertEquals(hashes.text("binding"), binding.hash())
        assertEquals(hashes.text("roster"), rosterHash(listOf(GroupMember(binding.identity,"",binding.mls,"",binding))))
        assertThrows(ChirpException::class.java) { verifySignature(identity.leaf,binding.signature,binding.copy(room = "other").message()) }
    }

    @Test fun pairingTranscriptMatchesSharedVector() {
        val sample = vector("device-pairing-v1.json")
        val fields = sample.obj("request")
        assertThrows(kotlinx.serialization.SerializationException::class.java) {
            kotlinx.serialization.json.JsonObject(fields - "version").decode<PairRequest>()
        }
        val request = fields.decode<PairRequest>()
        verifySignature(request.key,request.signature,request.message())
        assertEquals(sample.text("context"),request.context())
        assertEquals(sample.text("request_digest"),request.hash())
        assertThrows(ChirpException::class.java) { verifySignature(request.key,request.signature,request.copy(origin = "https://other.test:443").message()) }
    }

    @Test fun androidLoginResumptionMatchesGoVector() {
        val device = vector("v5.json").obj("device").decode<DeviceIdentity>()
        val origin = "https://keys.example.test/".toHttpUrl()
        val connection = ServerConnection(origin, origin, origin, null, origin, origin, origin, origin, "main", null)
        val token = "resume-v1_AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        val saved = SavedLogin(token, connection, "member_fixture", "member_fixture.login_fixture", device.hash(), 1000)
        assertEquals("bFSEn41asLYKn+esux2icvSTGymvnfv4xXqjZU5Nhe0=", digest(token.encodeToByteArray()))
        assertEquals("nOrZz5uNpOPV7sgnW/wGZ26KFdcd0z3Z4+6I2reXpr8=",
            digest(saved.proofMessage("ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8")))
        saved.checkDeadline(999)
        assertThrows(ChirpException::class.java) { saved.checkDeadline(1000) }
        assertThrows(ChirpException::class.java) { saved.proofMessage("x".repeat(43)) }
    }
}
