package cn.youzifeile.chirp.data

import java.io.IOException
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.buildJsonObject
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.SocketEffect
import org.junit.Assert.*
import org.junit.Test

class IdentityLoginConnectionTest {
    private val empty = buildJsonObject {}
    private val challenge = MockResponse(body = """{"challenge":"test"}""")
    private fun disconnect() = MockResponse.Builder().onResponseStart(SocketEffect.CloseSocket()).build()

    private suspend fun ChirpHttp.finish(server: MockWebServer, check: () -> Unit = {}) =
        completeIdentityLogin(server.url("/"), empty, requestResumption = true, checkLogin = check) {
            assertEquals("test", it)
            empty
        }

    @Test fun returningFromBrowserUsesAFreshConnectionForBothIdentityRequests() = runTest {
        MockWebServer().use { server ->
            server.start()
            val http = ChirpHttp()
            server.enqueue(MockResponse(body = "{}"))
            server.enqueue(challenge)
            server.enqueue(MockResponse(body = "{}"))
            http.json(server.url("/discovery").request().build())
            http.finish(server)
            val earlier = server.takeRequest()
            val first = server.takeRequest()
            val last = server.takeRequest()
            assertEquals("/api/client/identity/challenge", first.url.encodedPath)
            assertEquals("/api/client/identity/complete", last.url.encodedPath)
            assertNotEquals(earlier.connectionIndex, first.connectionIndex)
            assertEquals(first.connectionIndex, last.connectionIndex)
            assertNull(first.headers["X-Chirp-Login-Resumption"])
            assertEquals("1", last.headers["X-Chirp-Login-Resumption"])
        }
    }

    @Test fun lostChallengeIsRetriedOnceOnANewConnectionBeforeCompleting() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(disconnect())
            server.enqueue(challenge)
            server.enqueue(MockResponse(body = "{}"))
            var checks = 0
            ChirpHttp().finish(server) { checks++ }
            assertEquals(2, checks)
            assertEquals(3, server.requestCount)
            val requests = List(3) { server.takeRequest() }
            assertEquals(listOf("challenge", "challenge", "complete"), requests.map { it.url.pathSegments.last() })
            assertNotEquals(requests[0].connectionIndex, requests[1].connectionIndex)
        }
    }

    @Test fun persistentDisconnectStopsAfterOneRetry() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(disconnect())
            server.enqueue(disconnect())
            server.enqueue(MockResponse(code = 400))
            assertTrue(runCatching { ChirpHttp().finish(server) }.exceptionOrNull() is IOException)
            assertEquals(2, server.requestCount)
        }
    }

    @Test fun invalidatedLoginStopsBeforeRetry() = runTest {
        MockWebServer().use { server ->
            server.start()
            server.enqueue(disconnect())
            server.enqueue(MockResponse(code = 400))
            val failure = runCatching {
                ChirpHttp().finish(server) { throw ChirpException("NETWORK_TIME_REQUIRED") }
            }.exceptionOrNull()
            assertEquals("NETWORK_TIME_REQUIRED", (failure as? ChirpException)?.code)
            assertEquals(1, server.requestCount)
        }
    }

    @Test fun serverDenialOrInvalidChallengeIsNeverRetried() = runTest {
        for (response in listOf(MockResponse(code = 403), MockResponse(body = "{}"),
            MockResponse.Builder().code(503).addHeader("Retry-After", "0").build())) {
            MockWebServer().use { server ->
                server.start()
                server.enqueue(response)
                server.enqueue(MockResponse(code = 400))
                assertTrue(runCatching { ChirpHttp().finish(server) }.exceptionOrNull() is ChirpException)
                assertEquals(1, server.requestCount)
            }
        }
    }

    @Test fun completionIsNeverAutomaticallyRepeated() = runTest {
        for (response in listOf(disconnect(), MockResponse.Builder().code(503).addHeader("Retry-After", "0").build())) {
            MockWebServer().use { server ->
                server.start()
                server.enqueue(challenge)
                server.enqueue(response)
                server.enqueue(MockResponse(code = 400))
                assertTrue(runCatching { ChirpHttp().finish(server) }.exceptionOrNull() is IOException)
                assertEquals(2, server.requestCount)
            }
        }
    }
}
