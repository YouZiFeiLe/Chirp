package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.BuildConfig
import java.net.ProtocolException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Request

internal const val DOWNLOAD_PAGE = "https://getchirp.youzifeile.com/"

internal data class ReleaseVersion(val year: Int, val month: Int, val day: Int, val build: Int) : Comparable<ReleaseVersion> {
    val display get() = "$year.$month.$day ($build)"

    override fun compareTo(other: ReleaseVersion) =
        compareValuesBy(this, other, { it.year }, { it.month }, { it.day }, { it.build })

    companion object {
        fun parse(text: String): ReleaseVersion? {
            val parts = text.split('.', limit = 5)
            if (parts.size != 4 || parts.any { part -> part.any { it !in '0'..'9' } }) return null
            val (year, month, day, build) = parts.map { it.toIntOrNull() ?: return null }
            return ReleaseVersion(year, month, day, build)
        }
    }
}

// Use the public, cookie-free transport without a site, session, or diagnostic request trace.
internal suspend fun OkHttpClient.androidRelease(): ReleaseVersion? {
    val request = Request.Builder().url(DOWNLOAD_PAGE + "api/releases").build()
    // OkHttp can resend a 503 with Retry-After: 0 even when connection retries are off.
    // Reject errors before the follow-up interceptor so only the checker decides when to retry.
    val singleAttempt = newBuilder().addNetworkInterceptor { chain ->
        val response = chain.proceed(chain.request())
        if (response.code != 200) {
            response.close()
            throw ProtocolException("Unexpected release status")
        }
        response
    }.build()
    return singleAttempt.fetch(request) { response ->
        if (response.code != 200 || response.request.url != request.url) return@fetch null
        val text = response.body.source().limited(64 * 1024).textUtf8()
        val releases = Json.parseToJsonElement(text) as? JsonObject
        val android = releases?.get("android") as? JsonObject
        val version = android?.get("version") as? JsonPrimitive
        if (version?.isString == true) ReleaseVersion.parse(version.content) else null
    }
}

internal sealed interface UpdateStatus {
    data object Checking : UpdateStatus
    data object Current : UpdateStatus
    data object Failed : UpdateStatus
    data class Available(val version: ReleaseVersion, val automatic: Boolean) : UpdateStatus
}

/** Owned by the main task. Only a manual check exposes progress or a negative result. */
internal class ReleaseChecker(
    private val scope: CoroutineScope,
    private val fetch: suspend () -> ReleaseVersion?,
) {
    private val installed = ReleaseVersion.parse(BuildConfig.VERSION_NAME + "." + BuildConfig.CLIENT_BUILD)
    private val mutable = MutableStateFlow<UpdateStatus?>(null)
    val status = mutable.asStateFlow()
    private var pending: Job? = null

    fun check(automatic: Boolean) {
        // A recreated activity must not start a second check. A tap joins any check in progress.
        if (automatic && pending != null) return
        if (!automatic) mutable.value = UpdateStatus.Checking
        if (pending?.isActive == true) return
        pending = scope.launch {
            val attempts = if (automatic) 3 else 1
            for (attempt in 0 until attempts) {
                if (attempt > 0) delay(2_000L * attempt)
                val version = try {
                    withTimeoutOrNull(6_000) { fetch() }
                } catch (_: Exception) {
                    ensureActive()
                    null
                }
                if (version == null || installed == null) continue
                val manual = mutable.value == UpdateStatus.Checking
                if (version > installed && (automatic || manual)) mutable.value = UpdateStatus.Available(version, automatic)
                else if (manual) mutable.value = UpdateStatus.Current
                return@launch
            }
            if (automatic) LogEvent.automaticUpdateCheck.record(LogOutcome.failed)
            mutable.compareAndSet(UpdateStatus.Checking, UpdateStatus.Failed)
        }
    }

    fun dismiss(status: UpdateStatus) {
        mutable.compareAndSet(status, null)
    }
}
