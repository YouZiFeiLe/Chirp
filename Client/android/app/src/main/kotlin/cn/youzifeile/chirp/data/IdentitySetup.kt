package cn.youzifeile.chirp.data

import android.os.Build
import cn.youzifeile.chirp.media.MlsNative
import java.io.IOException
import java.net.ProtocolException
import java.time.Instant
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.Required
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.ConnectionPool
import okhttp3.HttpUrl

private const val SETUP_LIFETIME_SECONDS = 300L

@Serializable
internal data class IdentityGrant(
    @SerialName("setup_token") val token: String,
    @SerialName("account_id") val account: String,
    val username: String,
    @SerialName("service_origin") val origin: String,
    @SerialName("account_key") val root: String,
    @SerialName("expires_at") val expires: Long,
) {
    fun receivedAt(now: Long): IdentityGrant {
        // The server grants five minutes. A small clock difference must never extend local use.
        verify(expires in (now + 1)..(now + SETUP_LIFETIME_SECONDS + 5), "IDENTITY_INVALID")
        return copy(expires = minOf(expires, now + SETUP_LIFETIME_SECONDS))
    }
    fun validate(connection: ServerConnection) {
        verify(origin == connection.passkeyOrigin.identityOrigin && memberIDPattern.matches(account) && validName(username) &&
            token.startsWith("setup_") && tokenPattern.matches(token.removePrefix("setup_")) &&
            expires in (nowSeconds() + 1)..(nowSeconds() + SETUP_LIFETIME_SECONDS), "IDENTITY_INVALID")
        if (root.isNotEmpty()) root.base64Bytes(32)
    }
}

@Serializable
internal data class LocalDevice(val seed: String, val device: DeviceIdentity) {
    fun sign(data: ByteArray): String {
        val key = seed.base64Bytes(32)
        return try { sign(key, data) } finally { key.fill(0) }
    }
    fun validate() {
        device.validate()
        val key = seed.base64Bytes(32)
        try { verify(publicKey(key) == device.leaf, "IDENTITY_INVALID") } finally { key.fill(0) }
    }
}

@Serializable
internal data class SetupRecord(
    @Required val active: LocalDevice? = null,
    @Required val candidate: LocalDevice? = null,
    @Required val backup: String? = null,
    @Required val exported: Boolean = false,
    @Required val confirmed: Boolean = false,
    @Required val pairingSeed: String? = null,
    @Required val backupRoot: String? = null,
    @Required val confirmedDigest: String? = null,
) {
    init {
        verify((backup != null) == (backupRoot != null) && (!exported || backup != null) &&
            confirmed == (confirmedDigest != null) && (!confirmed || exported), "IDENTITY_STORAGE_INVALID")
        if (backupRoot != null) {
            backupRoot.base64Bytes(32)
            verify(candidate == null || candidate.device.accountKey == backupRoot, "IDENTITY_STORAGE_INVALID")
        }
        if (confirmed) verify(digest(requireNotNull(backup).base64Bytes(71, 65606)) == confirmedDigest, "IDENTITY_STORAGE_INVALID")
    }
}

internal enum class SetupStep { Create, Restore, Resume, Export, Saved, Confirm, Activate }

internal class IdentitySetup(
    val grant: IdentityGrant,
    private val verifier: String,
    val connection: ServerConnection,
    private val http: ChirpHttp,
    private val vault: IdentityVault,
    private val monotonic: () -> Long = android.os.SystemClock::elapsedRealtime,
) {
    var record = SetupRecord()
        private set
    private val scope = scope(grant.origin, grant.account)
    private var locked = false
    private var confirmingBackup = false
    private var visibleSince: Long? = null
    private var visibleMillis = 0L
    var backupVerified = false
        private set
    val filename get() = grant.username.map { if (it.isLetterOrDigit() || it in "_-") it else '_' }
        .joinToString("").take(64) + "_${java.time.LocalDate.now()}_Android.chirpkey"
    private val candidateForLogin get() = record.candidate?.takeIf { grant.root.isEmpty() || it.device.accountKey == grant.root }
    val usesActiveDevice get() = step == SetupStep.Activate && candidateForLogin == null
    val step: SetupStep get() = when {
        locked -> SetupStep.Resume
        candidateForLogin != null ->
            if (record.backup != null && !record.confirmed) {
                when {
                    !record.exported -> SetupStep.Export
                    confirmingBackup -> SetupStep.Confirm
                    else -> SetupStep.Saved
                }
            } else SetupStep.Activate
        grant.root.isEmpty() -> SetupStep.Create
        record.active?.device?.accountKey == grant.root -> SetupStep.Activate
        else -> SetupStep.Restore
    }

    suspend fun load() {
        record = loadRecord(vault, scope)
        locked = record.backup != null && (grant.root.isEmpty() || grant.root == record.backupRoot)
        record.active?.let { rememberIdentity(it) }
    }

    private suspend fun rememberIdentity(local: LocalDevice) {
        vault.rememberIdentity(SavedIdentity(grant.origin, grant.account, grant.username, local.device.accountKey, connection.origin.toString()))
    }
    private suspend fun save(value: SetupRecord) {
        try { vault.write(scope, wireJson.encodeToString(value)) }
        catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (_: java.io.IOException) { throw ChirpException("RECOVERY_STATE_WRITE_FAILED") }
        catch (_: java.security.GeneralSecurityException) { throw ChirpException("RECOVERY_STATE_WRITE_FAILED") }
        record = value
    }
    suspend fun create(password: String, confirmation: String) = LogEvent.createIdentity.measure(started = true) {
        grant.validate(connection)
        verify(step == SetupStep.Create && grant.root.isEmpty(), "IDENTITY_INVALID")
        verify(password == confirmation && validRecoveryPassword(password), "RECOVERY_PASSWORD_INVALID")
        val next = withContext(Dispatchers.Default) {
            val root = randomBytes(32)
            val deviceSeed = randomBytes(32)
            try {
                val device = DeviceIdentity.issue(root, publicKey(deviceSeed))
                val payload = buildJsonObject {
                    put("payload_version", 1); put("identity_protocol", GROUP_PROTOCOL); put("root_algorithm", "Ed25519")
                    put("root_seed", base64(root)); put("root_public_key", device.accountKey)
                    put("service_origin", grant.origin); put("account_id", grant.account); put("username", grant.username)
                    put("created_at", Instant.now().toString()); put("source_platform", "Android")
                }
                val backup = MlsNative("recovery-file").use {
                    LogEvent.recoveryEncrypt.measure { it.security("encrypt", "password" to password, "payload" to payload.toString()).text("file") }
                }
                record.copy(candidate = LocalDevice(base64(deviceSeed), device), backupRoot = device.accountKey,
                    backup = backup, exported = false, confirmed = false, confirmedDigest = null)
            } finally { root.fill(0); deviceSeed.fill(0) }
        }
        save(next)
    }
    fun backupBytes() = requireNotNull(record.backup).base64Bytes(71, 65606)
    suspend fun exported() {
        verify(step == SetupStep.Export || step == SetupStep.Saved)
        save(record.copy(exported = true, confirmed = false, confirmedDigest = null))
        backupVerified = false
        backToSave()
    }

    fun showConfirmation() {
        verify(step == SetupStep.Saved, "RECOVERY_INVALID")
        confirmingBackup = true
        visibleMillis = 0
        visibleSince = null
    }

    fun backToSave() {
        confirmingBackup = false
        visibleMillis = 0
        visibleSince = null
    }

    fun setConfirmationVisible(visible: Boolean) {
        val now = monotonic()
        visibleSince?.let { visibleMillis += (now - it).coerceAtLeast(0) }
        visibleSince = if (visible && step == SetupStep.Confirm) now else null
    }

    fun confirmationSeconds(): Int {
        val elapsed = visibleMillis + (visibleSince?.let { monotonic() - it } ?: 0)
        return ((5_000 - elapsed).coerceAtLeast(0) + 999).toInt() / 1000
    }

    suspend fun confirmBackup() = LogEvent.confirmBackup.measure(started = true) {
        verify(step == SetupStep.Confirm && record.exported && confirmationSeconds() == 0)
        save(record.copy(confirmed = true, confirmedDigest = digest(backupBytes())))
    }

    private suspend fun <T> unlock(file: ByteArray, password: String, expectedRoot: String, use: (ByteArray) -> T): T =
        withContext(Dispatchers.Default) {
            grant.validate(connection)
            verify(file.size <= 65606, "RECOVERY_TOO_LARGE")
            verify(file.size >= 71, "RECOVERY_INVALID")
            val payload = try {
                MlsNative("recovery-file").use {
                    LogEvent.recoveryDecrypt.measure { it.security("decrypt", "password" to password, "file" to base64(file)).text("payload") }
                }.let { parseObject(it.encodeToByteArray()) }
            } catch (e: ChirpException) {
                if (e.code == "MLS_FAILED") throw ChirpException("RECOVERY_INVALID")
                throw e
            }
            val rootKey = payload.text("root_public_key")
            verify(payload.text("service_origin") == grant.origin && payload.text("account_id") == grant.account &&
                rootKey == expectedRoot, "RECOVERY_ACCOUNT_MISMATCH")
            verify(payload.int("payload_version") == 1 && payload.text("identity_protocol") == GROUP_PROTOCOL &&
                payload.text("root_algorithm") == "Ed25519" && payload.text("source_platform") in setOf("Android", "iOS", "macOS", "Windows"),
                "RECOVERY_INVALID")
            Instant.parse(payload.text("created_at"))
            val root = payload.text("root_seed").base64Bytes(32)
            try { verify(publicKey(root) == rootKey, "RECOVERY_INVALID"); use(root) } finally { root.fill(0) }
        }

    private fun newCandidate(root: ByteArray): LocalDevice {
        val seed = randomBytes(32)
        return try { LocalDevice(base64(seed), DeviceIdentity.issue(root, publicKey(seed))) } finally { seed.fill(0) }
    }

    suspend fun resume(password: String) = LogEvent.resumeSetup.measure(started = true) {
        verify(step == SetupStep.Resume, "RECOVERY_INVALID")
        val file = backupBytes()
        val candidate = unlock(file, password, requireNotNull(record.backupRoot)) { root ->
            record.candidate?.takeIf { it.device.accountKey == publicKey(root) && runCatching { it.validate() }.isSuccess }
                ?: newCandidate(root)
        }
        save(record.copy(candidate = candidate))
        locked = false
    }

    fun clearBackupVerification() { backupVerified = false }

    suspend fun verifyBackup(file: ByteArray, password: String) = LogEvent.verifyBackup.measure(started = true) {
        backupVerified = false
        verify(step == SetupStep.Saved, "RECOVERY_INVALID")
        unlock(file, password, requireNotNull(record.backupRoot)) {}
        backupVerified = true
    }

    suspend fun restore(file: ByteArray, password: String) = LogEvent.restoreIdentity.measure(started = true) {
        verify(grant.root.isNotEmpty(), "RECOVERY_INVALID")
        val candidate = unlock(file, password, grant.root, ::newCandidate)
        save(record.copy(candidate = candidate, backup = null, backupRoot = null, confirmedDigest = null, exported = false, confirmed = false))
    }

    suspend fun pairingKey(): String {
        verify(grant.root.isNotEmpty(), "IDENTITY_INVALID")
        record.pairingSeed?.let { return it }
        val seed = base64(randomBytes(32))
        save(record.copy(pairingSeed = seed))
        return seed
    }

    suspend fun paired(device: DeviceIdentity) {
        val next = LocalDevice(requireNotNull(record.pairingSeed), device)
        next.validate()
        verify(device.accountKey == grant.root, "IDENTITY_INVALID")
        save(record.copy(candidate = next, backup = null, backupRoot = null, confirmedDigest = null, exported = false, confirmed = false))
    }

    suspend fun finish(requireClock: () -> Unit, requestResumption: Boolean = false): ActivatedLogin {
        requireClock()
        grant.validate(connection)
        verify(step == SetupStep.Activate, "IDENTITY_INVALID")
        val local = candidateForLogin ?: requireNotNull(record.active)
        local.validate()
        OriginHistoryStore(vault, grant.origin).requireAllowed(local.device)
        verify(grant.root.isNotEmpty() || (record.confirmed && record.exported && record.backup != null &&
            record.confirmedDigest == digest(backupBytes())), "RECOVERY_SAVE_REQUIRED")
        val body = buildJsonObject {
            put("setup_token", grant.token); put("code_verifier", verifier); put("device", local.device.toWire())
        }
        val response = http.completeIdentityLogin(connection.passkeyOrigin, body, requestResumption, checkLogin = {
            requireClock()
            grant.validate(connection)
        }) { challenge ->
            val proof = message("Chirp identity activation v1", grant.origin, grant.account, "chirp-android",
                digest(grant.token.encodeToByteArray()), digest(verifier.encodeToByteArray()), challenge,
                local.device.accountKey, local.device.hash())
            buildJsonObject {
                body.forEach { (k,v) -> put(k,v) }; put("signature", local.sign(proof)); put("device_name", Build.MODEL.take(64))
            }
        }
        val login = Login.fromResponse(response, grant.account, local.device)
        val saved = if (requestResumption) SavedLogin.fromActivation(response, login, connection) else null
        rememberIdentity(local)
        save(SetupRecord(active = local))
        return ActivatedLogin(login, saved)
    }
    suspend fun pairingStart(request: JsonObject): JsonObject = http.json(connection.passkeyOrigin.path("api","client","identity","pairing","start")
        .request().clientVersion().jsonPost(buildJsonObject {
            put("setup_token", grant.token); put("code_verifier", verifier); put("request", request)
        }).build(), operation = LogEvent.pairingStart).second

    companion object {
        fun scope(origin: String, account: String) = "device|$origin|$account"
        suspend fun loadRecord(vault: IdentityStorage, scope: String): SetupRecord =
            vault.readRecord<SetupRecord>(scope) ?: SetupRecord()
        suspend fun activeForLogin(vault: IdentityVault, origin: String, account: String): LocalDevice? =
            loadRecord(vault, scope(origin, account)).active?.also { OriginHistoryStore(vault, origin).requireAllowed(it.device) }
    }
}

internal suspend fun ChirpHttp.completeIdentityLogin(
    origin: HttpUrl,
    body: JsonObject,
    requestResumption: Boolean,
    checkLogin: () -> Unit,
    complete: (String) -> JsonObject,
): JsonObject {
    // The browser can outlive the discovery socket. Share a fresh connection only within this attempt.
    fun newTransport() = client.newBuilder().connectionPool(ConnectionPool(1, 5, TimeUnit.SECONDS)).build()
    var transport = newTransport()
    suspend fun post(action: String, value: JsonObject, event: LogEvent): JsonObject {
        val request = origin.path("api", "client", "identity", action).request().clientVersion()
            .header("Cache-Control", "no-store")
        if (action == "complete" && requestResumption) request.header("X-Chirp-Login-Resumption", "1")
        return json(request.post(OneShotJsonBody(value)).build(), operation = event, transport = transport).second
    }
    val response = try {
        post("challenge", body, LogEvent.identityChallenge)
    } catch (e: IOException) {
        // The server returns the same challenge for the same pending device. Completion consumes it.
        if (e is ChirpException || e is SSLException || e is ProtocolException) throw e
        delay(250)
        checkLogin()
        transport = newTransport()
        post("challenge", body, LogEvent.identityChallenge)
    }
    val challenge = response.text("challenge")
    checkLogin()
    return post("complete", complete(challenge), LogEvent.identityComplete)
}

internal fun validRecoveryPassword(password: String) = password.codePointCount(0, password.length) >= 16 &&
    password.length <= 1024 && password.toByteArray(Charsets.UTF_8).size <= 1024
