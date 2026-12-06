package cn.youzifeile.chirp.data

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.floatPreferencesKey
import cn.youzifeile.chirp.media.AudioPreset
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.settings by preferencesDataStore("chirp")
private val serverKey = stringPreferencesKey("confirmed_server")
private val connectionKey = stringPreferencesKey("confirmed_connection_v5")
private val presetKey = stringPreferencesKey("audio_preset")
private val activationKey = booleanPreferencesKey("voice_activation")
private val thresholdKey = floatPreferencesKey("voice_threshold")
private val dynamicColorKey = booleanPreferencesKey("dynamic_color")
private val reminderKey = stringPreferencesKey("dismissed_expiry")

internal class LocalSettings(private val context: Context) {
    // Keep only recent, opaque acknowledgements across account switches.
    val dismissedReminders = context.settings.data.map { prefs ->
        prefs[reminderKey].orEmpty().lines().filter(String::isNotBlank).toSet()
    }.catch { error ->
        if (error !is java.io.IOException) throw error
        emit(emptySet())
    }.distinctUntilChanged()

    suspend fun dismissReminder(fingerprint: String) {
        context.settings.edit { prefs ->
            val recent = prefs[reminderKey].orEmpty().lines().filter { it.isNotBlank() && it != fingerprint }
            prefs[reminderKey] = (recent.takeLast(63) + fingerprint).joinToString("\n")
        }
    }
    val dynamicColorFlow = context.settings.data.map { it[dynamicColorKey] ?: false }.distinctUntilChanged()

    suspend fun saveDynamicColor(enabled: Boolean) {
        context.settings.edit { it[dynamicColorKey] = enabled }
    }
    suspend fun audioSettings(): Triple<AudioPreset, Boolean, Float> {
        val saved = context.settings.data.first()
        val preset = saved[presetKey]?.let { runCatching { AudioPreset.valueOf(it) }.getOrNull() }
            ?: AudioPreset.RNNoise
        return Triple(preset, saved[activationKey] ?: false, (saved[thresholdKey] ?: -45f).coerceIn(-80f, -10f))
    }
    suspend fun saveAudioSettings(preset: AudioPreset, activation: Boolean, threshold: Float) {
        context.settings.edit { it[presetKey] = preset.name; it[activationKey] = activation; it[thresholdKey] = threshold.coerceIn(-80f, -10f) }
    }

    suspend fun clearServer() {
        context.settings.edit { prefs ->
            prefs.remove(serverKey)
            prefs.remove(connectionKey)
            prefs.remove(reminderKey)
        }
    }

    suspend fun savedConnection(): ServerConnection? {
        val saved = context.settings.data.first()
        val address = saved[serverKey]
        val encoded = saved[connectionKey]
        if (address == null && encoded == null) return null
        if (address == null || encoded == null) throw ChirpException("SERVER_CONFIGURATION_CHANGED")
        val connection = try {
            wireJson.decodeFromString<ServerConnection>(encoded)
        } catch (_: IllegalArgumentException) {
            throw ChirpException("SERVER_CONFIGURATION_CHANGED")
        }
        connection.validateSaved(address)
        return connection
    }

    suspend fun saveServer(connection: ServerConnection) {
        val origin = connection.origin.toString()
        connection.validateSaved(origin)
        context.settings.edit {
            it[serverKey] = origin
            it[connectionKey] = wireJson.encodeToString(connection)
        }
    }
}
