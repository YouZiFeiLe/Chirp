package cn.youzifeile.chirp.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Required

@kotlinx.serialization.Serializable
internal data class SavedIdentity(
    val origin: String, val account: String, val name: String, val root: String, val discovery: String,
) {
    val scope get() = IdentitySetup.scope(origin, account)
}

internal interface IdentityStorage {
    suspend fun read(scope: String): String?
    suspend fun write(scope: String, contents: String)
}

internal inline fun <T> checkedIdentityStorage(operation: () -> T): T = try {
    operation()
} catch (e: CancellationException) { throw e }
catch (e: Exception) { throw ChirpException("IDENTITY_STORAGE_INVALID").apply { initCause(e) } }

internal suspend inline fun <reified T> IdentityStorage.readRecord(scope: String): T? = checkedIdentityStorage {
    read(scope)?.let { wireJson.decodeFromString<T>(it) }
}

internal suspend fun IdentityStorage.writeConfirmed(scope: String, encoded: String) = checkedIdentityStorage {
    write(scope, encoded)
    // AtomicFile.finishWrite may only log a failed rename. Check what a new reader will see.
    verify(read(scope) == encoded, "IDENTITY_STORAGE_INVALID")
}

@kotlinx.serialization.Serializable
internal data class OriginHistory(
    @Required val checkpoints: Map<String, Checkpoint> = emptyMap(),
    @Required val bans: List<Ban> = emptyList(),
    @Required val localRevocations: Map<String, Set<String>> = emptyMap(),
)

internal class OriginHistoryStore(private val vault: IdentityStorage, origin: String) {
    private val key = "history|$origin"
    private data class Revocation(val root: String, val leaf: String, val checkpoint: Checkpoint)

    suspend fun read(): OriginHistory = vault.readRecord<OriginHistory>(key) ?: OriginHistory()

    suspend fun save(previous: OriginHistory, next: OriginHistory): OriginHistory {
        if (next != previous) vault.writeConfirmed(key, wireJson.encodeToString(next))
        return next
    }

    fun confirmRevocation(device: DeviceIdentity, checkpoint: Checkpoint) {
        pending[key] = Revocation(device.accountKey, device.leaf, checkpoint)
    }

    fun denies(history: OriginHistory, device: DeviceIdentity): Boolean {
        val revoked = pending[key]
        return device.leaf in history.localRevocations[device.accountKey].orEmpty() ||
            revoked?.root == device.accountKey && revoked.leaf == device.leaf
    }

    suspend fun persistRevocation(history: OriginHistory): OriginHistory {
        val revoked = pending[key] ?: return history
        val root = revoked.root
        val checkpoint = history.checkpoints[root]?.merge(revoked.checkpoint) ?: revoked.checkpoint
        val next = save(history, history.copy(checkpoints = history.checkpoints + (root to checkpoint),
            localRevocations = history.localRevocations + (root to (history.localRevocations[root].orEmpty() + revoked.leaf))))
        pending.remove(key)
        return next
    }

    suspend fun requireAllowed(device: DeviceIdentity) = historyLock.withLock {
        val history = persistRevocation(read())
        verify(!denies(history, device), "IDENTITY_BLACKLISTED")
    }

    companion object {
        // All accounts on this installation share checkpoints and pending writes for the same origin.
        val historyLock = Mutex()
        private val pending = mutableMapOf<String, Revocation>()
    }
}

internal class IdentityVault(context: Context) : IdentityStorage {
    private val directory = File(context.noBackupFilesDir, "identity-v5")
    private val alias = "chirp-identity-v5"
    private val store get() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    private fun file(scope: String) = AtomicFile(File(directory, sha256(scope.encodeToByteArray()).toHexString()))

    private fun key(create: Boolean): SecretKey = synchronized(keyLock) {
        (store.getKey(alias, null) as? SecretKey)?.let { return@synchronized it }
        verify(create, "IDENTITY_STORAGE_INVALID")
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    override suspend fun read(scope: String): String? = withContext(Dispatchers.IO) {
        val file = file(scope)
        val bytes = try { file.readFully() } catch (e: java.io.FileNotFoundException) {
            if (file.baseFile.exists()) throw e
            return@withContext null
        }
        verify(bytes.size >= 28, "IDENTITY_STORAGE_INVALID")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, bytes, 0, 12))
        cipher.updateAAD(scope.encodeToByteArray())
        val clear = cipher.doFinal(bytes, 12, bytes.size - 12)
        try { clear.decodeToString(throwOnInvalidSequence = true) } finally { clear.fill(0) }
    }
    override suspend fun write(scope: String, contents: String) = withContext(Dispatchers.IO) {
        verify(directory.isDirectory || directory.mkdirs() || directory.isDirectory, "IDENTITY_STORAGE_INVALID")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        cipher.updateAAD(scope.encodeToByteArray())
        val plaintext = contents.encodeToByteArray()
        val ciphertext = try { cipher.doFinal(plaintext) } finally { plaintext.fill(0) }
        val file = file(scope)
        val stream = file.startWrite()
        try { stream.write(cipher.iv); stream.write(ciphertext); file.finishWrite(stream) }
        catch (e: Throwable) { file.failWrite(stream); throw e }
    }
    suspend fun savedIdentities(): List<SavedIdentity> = indexLock.withLock {
        indexed().filter { entry ->
            IdentitySetup.loadRecord(this, entry.scope).active?.device?.accountKey == entry.root
        }
    }

    suspend fun rememberIdentity(entry: SavedIdentity) = indexLock.withLock {
        val current = indexed()
        if (current.firstOrNull { it.scope == entry.scope } != entry) {
            write(INDEX, wireJson.encodeToString(current.filterNot { it.scope == entry.scope } + entry))
        }
    }

    suspend fun pendingLogin(): NativeLogin? = pendingLock.withLock {
        val stored = read(NativeLogin.PENDING)?.let { wireJson.decodeFromString<NativeLogin>(it) } ?: return@withLock null
        if (stored.expires <= nowSeconds()) {
            withContext(Dispatchers.IO) { file(NativeLogin.PENDING).delete() }
            throw ChirpException("DEVICE_AUTHORIZATION_EXPIRED")
        }
        stored
    }

    suspend fun savePendingLogin(login: NativeLogin) = pendingLock.withLock {
        write(NativeLogin.PENDING, wireJson.encodeToString(login))
    }

    suspend fun removePendingLogin(state: String): Boolean = pendingLock.withLock {
        val encoded = read(NativeLogin.PENDING) ?: return@withLock false
        if (wireJson.decodeFromString<NativeLogin>(encoded).state != state) return@withLock false
        withContext(Dispatchers.IO) { file(NativeLogin.PENDING).delete() }
        // AtomicFile.delete() does not report failures. A recoverable record must never authorize a second POST.
        verify(read(NativeLogin.PENDING) == null, "IDENTITY_STORAGE_INVALID")
        true
    }

    private suspend fun indexed(): List<SavedIdentity> =
        read(INDEX)?.let { wireJson.decodeFromString<List<SavedIdentity>>(it) }.orEmpty()

    private companion object {
        const val INDEX = "saved-account-identities-v1"
        val keyLock = Any()
        val pendingLock = kotlinx.coroutines.sync.Mutex()
        val indexLock = kotlinx.coroutines.sync.Mutex()
    }
}
