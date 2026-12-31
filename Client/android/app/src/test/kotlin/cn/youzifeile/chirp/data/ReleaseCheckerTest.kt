package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.BuildConfig
import com.sun.net.httpserver.HttpServer
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ReleaseCheckerTest {
    private val installed = checkNotNull(ReleaseVersion.parse(BuildConfig.VERSION_NAME + "." + BuildConfig.CLIENT_BUILD))
    private val newer = installed.copy(build = installed.build + 1)

    @Test fun comparesAllFourNumbersAndRejectsNonReleaseVersions() {
        val version = checkNotNull(ReleaseVersion.parse("2026.12.30.10"))
        assertEquals("2026.12.30 (10)", version.display)
        assertTrue(version > ReleaseVersion(2026, 12, 30, 9))
        assertTrue(version > ReleaseVersion(2026, 12, 9, 99))
        assertTrue(version > ReleaseVersion(2026, 9, 30, 99))
        assertTrue(version < ReleaseVersion(2027, 1, 1, 1))
        for (bad in listOf("", "1.2.3", "1.2.3.4.5", ".2.3.4", "1..3.4", "1.2.3.-1",
            "1.2.3.+1", "1.2.3.4-beta", "1.2.3.4\n", "1.2.3.４", "1.2.3.2147483648")) {
            assertNull(bad, ReleaseVersion.parse(bad))
        }
    }

    @Test fun publicGetOnlyAcceptsBoundedAndroidMetadataAndHasAFixedBrowserDestination() = runBlocking {
        val valid = """{"windows":{"version":"2099.1.1.1"},"android":{"version":"2026.12.30.10","downloadUrl":"https://example.invalid/bad"}}"""
        var reply = valid
        var code = 200
        lateinit var request: Request
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            request = chain.request()
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1)
                .code(code).message("fixture").body(reply.toResponseBody()).build()
        }).outer
        assertEquals(ReleaseVersion(2026, 12, 30, 10), http.androidRelease())
        assertEquals("https://getchirp.youzifeile.com/", DOWNLOAD_PAGE)
        assertEquals("https://getchirp.youzifeile.com/api/releases", request.url.toString())
        assertEquals("GET", request.method)
        assertNull(request.body)
        assertEquals(0, request.headers.size)
        assertSame(CookieJar.NO_COOKIES, http.cookieJar)
        assertFalse(http.followRedirects)
        assertFalse(http.retryOnConnectionFailure)
        code = 302
        assertNull(http.androidRelease())
        code = 200
        for (invalid in listOf("<html>", "[]", """{"windows":{"version":"2099.1.1.1"}}""",
            """{"android":null}""", """{"android":{"version":123}}""", """{"android":{"version":"1.2.3"}}""")) {
            reply = invalid
            assertNull(http.androidRelease())
        }
        reply = valid + " ".repeat(64 * 1024)
        assertTrue(runCatching { http.androidRelease() }.exceptionOrNull() is ChirpException)
    }

    @Test fun immediateRetryHeaderCannotGenerateAnExtraGet() = runBlocking {
        val requests = AtomicInteger()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            exchange.use {
                requests.incrementAndGet()
                it.responseHeaders.add("Retry-After", "0")
                it.sendResponseHeaders(503, -1)
            }
        }
        server.start()
        try {
            val http = ChirpHttp(OkHttpClient.Builder().proxy(Proxy.NO_PROXY).addInterceptor { chain ->
                chain.proceed(chain.request().newBuilder().url("http://127.0.0.1:${server.address.port}/").build())
            }).outer
            assertTrue(runCatching { http.androidRelease() }.exceptionOrNull() is IOException)
            assertEquals(1, requests.get())
        } finally { server.stop(0) }
    }

    @Test fun launchRetriesShareOneBudgetWithTapsAndNeverRestartOnRecreation() = runTest {
        val attempts = mutableListOf<Long>()
        val updates = ReleaseChecker(this) {
            attempts += testScheduler.currentTime
            when (attempts.size) {
                1 -> throw IOException()
                2 -> awaitCancellation()
                3 -> newer
                else -> installed
            }
        }
        updates.check(automatic = true)
        runCurrent()
        assertNull(updates.status.value)
        updates.check(automatic = true)
        updates.check(automatic = false)
        updates.check(automatic = false)
        assertEquals(UpdateStatus.Checking, updates.status.value)
        advanceUntilIdle()
        assertEquals(listOf(0L, 2_000L, 12_000L), attempts)
        assertEquals(UpdateStatus.Available(newer, automatic = true), updates.status.value)
        updates.dismiss(UpdateStatus.Available(newer, automatic = true))
        updates.check(automatic = true)
        advanceUntilIdle()
        assertNull(updates.status.value)
        updates.check(automatic = false)
        advanceUntilIdle()
        assertEquals(UpdateStatus.Current, updates.status.value)
        assertEquals(4, attempts.size)
    }

    @Test fun launchOnlyAnnouncesNewerBuilds() = runTest {
        for (version in listOf(installed, installed.copy(year = installed.year - 1), newer)) {
            val updates = ReleaseChecker(this) { version }
            updates.check(automatic = true)
            advanceUntilIdle()
            assertEquals(if (version == newer) UpdateStatus.Available(newer, automatic = true) else null, updates.status.value)
        }
    }

    @Test fun silentFailureRecordsOnlyOneEventAndManualFailureDoesNotRetryOrLog() = runTest {
        var attempts = 0
        val updates = ReleaseChecker(this) { attempts++; null }
        val events = mutableListOf<LogEvent>()
        val previous = EventRecorder.current
        EventRecorder.current = object : EventRecorder {
            override val generation = 1L
            override fun recordEvent(event: LogEvent, outcome: LogOutcome?, error: String?, duration: Long?,
                                     status: Int?, expected: Long) {
                assertEquals(LogOutcome.failed, outcome)
                assertEquals(LogTable.network, event.table)
                assertNull(error)
                assertNull(status)
                assertNull(duration)
                events += event
            }
        }
        try {
            updates.check(automatic = true)
            advanceUntilIdle()
            assertEquals(3, attempts)
            assertNull(updates.status.value)
            updates.check(automatic = false)
            advanceUntilIdle()
            assertEquals(4, attempts)
            assertEquals(UpdateStatus.Failed, updates.status.value)
            assertEquals(listOf(LogEvent.automaticUpdateCheck), events)
        } finally { EventRecorder.current = previous }
    }

    @Test fun closingTheTaskCancelsThePendingCallAndItsRetries() = runTest {
        var attempts = 0
        var cancelled = false
        val task = CoroutineScope(coroutineContext + Job())
        val updates = ReleaseChecker(task) {
            attempts++
            try { awaitCancellation() } finally { cancelled = true }
        }
        updates.check(automatic = true)
        runCurrent()
        task.cancel()
        advanceUntilIdle()
        assertTrue(cancelled)
        assertEquals(1, attempts)
        assertNull(updates.status.value)
    }
}
