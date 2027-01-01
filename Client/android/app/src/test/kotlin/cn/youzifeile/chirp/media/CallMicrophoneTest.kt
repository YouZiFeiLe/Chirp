package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import org.junit.Assert.*
import org.junit.Test

class CallMicrophoneTest {
    private val api = TestGateway()
    private val place = Admission("friends", hexId(5))
    private fun joined() = CallMicrophone(api, place.room).also {
        it.bind(api, place)
        assertTrue(it.observe(api, place, "session"))
    }

    @Test fun initialHandsetEnumerationOnlyPreservesOneUnconsumedForegroundJoin() {
        for (listFirst in listOf(false, true)) repeat(30) {
            val mic = joined()
            val media = MicrophoneRequest()
            var listed = false
            var endpoint = false
            fun synchronize() {
                val ready = listed && endpoint
                media.update(mic.ready("round".takeIf { ready }, true, true), "round", ready)
                if (ready) mic.captureRequested()
            }
            // Replay the 0 / 11 / 31 ms observation order without a grace timer.
            assertTrue(mic.acceptsRefresh(MicProtection.initialHandsetInputs))
            synchronize()
            if (listFirst) listed = true else endpoint = true
            synchronize()
            assertNull(media.current)
            assertTrue(mic.acceptsRefresh(MicProtection.initialHandsetEndpoints))
            listed = true
            endpoint = true
            synchronize()
            val attempt = checkNotNull(media.current)
            repeat(3) { synchronize(); assertSame(attempt, media.current) }
            assertFalse(mic.acceptsRefresh(MicProtection.initialHandsetInputs))
            mic.captured()
            assertTrue(mic.established)
            mic.stop()
            assertFalse(mic.acceptsRefresh(MicProtection.initialHandsetEndpoints))
            assertTrue(mic.manual(mic.revision))
            assertFalse(mic.acceptsRefresh(MicProtection.initialHandsetInputs))
        }
    }

    @Test fun aLaterHandsetEndpointCannotUndoAnUnrelatedProtectionOrRevocation() {
        for (cause in MicProtection.entries - setOf(MicProtection.initialHandsetInputs, MicProtection.initialHandsetEndpoints)) {
            val mic = joined()
            assertFalse(mic.acceptsRefresh(cause))
            mic.stop()
            assertFalse(mic.acceptsRefresh(MicProtection.initialHandsetInputs))
            assertFalse(mic.ready("earpiece", true, true))
            assertFalse(mic.ready("speaker", true, true))
        }
        val mic = joined()
        mic.checkAccess(true)
        mic.checkAccess(false)
        assertFalse(mic.acceptsRefresh(MicProtection.initialHandsetEndpoints))
        assertFalse(mic.ready("round", true, true))
    }

    @Test fun lostInputBeforePreflightRequiresAFreshManualChoiceAfterJoining() {
        val mic = CallMicrophone(api, place.room)
        mic.revoke(MicProtection.inputList)
        mic.bind(api, place)
        assertTrue(mic.observe(api, place, "session"))
        assertTrue(mic.confirmInput)
        assertFalse(mic.ready("round", true, true))
        assertTrue(mic.manual(mic.revision))
        assertFalse(mic.confirmInput)
        assertTrue(mic.ready("round", true, true))
    }

    @Test fun onlyTheOriginalLoginTargetAndReceiptCanBindOnce() {
        val mic = CallMicrophone(api, place.room)
        assertFalse(mic.boundTo(api, place, null))
        assertFalse(mic.ready("a", true, true))
        for ((owner, target) in listOf(TestGateway() to place, api to place.copy(room = "studio"))) {
            assertThrows(ChirpException::class.java) { mic.bind(owner, target) }
        }
        mic.bind(api, place)
        assertThrows(ChirpException::class.java) { mic.bind(api, place) }
        assertFalse(mic.ready("a", true, true))
        assertTrue(mic.observe(api, place, "session"))
        assertTrue(mic.boundTo(api, place, "session"))
        assertFalse(mic.boundTo(TestGateway(), place, "session"))
        assertFalse(mic.boundTo(api, place.copy(entry = hexId(6)), "session"))
        assertFalse(mic.boundTo(api, place, null))
        assertFalse(mic.boundTo(api, place, "replacement"))
        assertTrue(mic.wanted)
        assertTrue(mic.ready("a", true, true))
        for (invalid in listOf<(CallMicrophone) -> Boolean>(
            { it.observe(TestGateway(), place, "session") },
            { it.observe(api, place.copy(entry = hexId(6)), "session") },
            { it.observe(api, place, "other") },
            { it.observe(api, place, null) },
        )) {
            val call = joined()
            assertFalse(invalid(call))
            assertFalse(call.wanted || call.ready("b", true, true))
        }
    }

    @Test fun firstGrantWaitsForOneForegroundActionAndTheMatchingRound() {
        val mic = joined()
        assertFalse(mic.ready(null, true, false))
        assertNull(mic.permission)
        assertFalse(mic.ready("a", true, false))
        val ticket = checkNotNull(mic.permission)
        assertTrue(ticket.automatic && ticket.launch())
        assertFalse(ticket.launch())
        mic.background(false) // the permission dialog
        assertFalse(mic.ready("a", false, true))
        assertSame(ticket, mic.permission)
        mic.result(ticket, true)
        assertTrue(mic.ready("a", true, true))
        mic.captured()
        mic.background(true)
        assertTrue(mic.ready("a", false, true))
        mic.checkAccess(false)
        assertFalse(mic.established || mic.wanted || mic.ready("a", true, true))
    }

    @Test fun denialAndCancellationCannotAskAgainOrConsumeTheNextManualResult() {
        for (revoke in listOf<(CallMicrophone) -> Unit>(
            { it.result(checkNotNull(it.permission), false) }, { it.stop() },
            { it.background(true) }, { it.ready("b", true, false) }, { it.ready(null, true, false) },
        )) {
            val mic = joined()
            assertFalse(mic.ready("a", true, false))
            val original = checkNotNull(mic.permission)
            assertTrue(original.launch())
            val old = mic.revision
            revoke(mic)
            assertFalse(mic.manual(old))
            assertFalse(mic.ready("a", true, false))
            assertNull(mic.permission)
            assertTrue(mic.manual(mic.revision))
            assertFalse(mic.ready("a", true, false))
            val retry = checkNotNull(mic.permission)
            assertFalse(retry.automatic)
            mic.result(original, true)
            assertSame(retry, mic.permission)
            assertFalse(mic.ready("a", true, true))
            mic.result(retry, true)
            assertTrue(mic.ready("a", true, true))
        }
    }

    @Test fun anInterruptedJoinNeverOpensAtAdmissionOrAfterReturningFromBackground() {
        for (stage in 0..3) {
            val mic = CallMicrophone(api, place.room)
            if (stage == 0) mic.stop()
            mic.bind(api, place)
            if (stage == 1) mic.background(false)
            assertTrue(mic.observe(api, place, "session"))
            if (stage == 2) mic.background(true)
            assertEquals(stage == 3, mic.ready("a", true, true))
            mic.background(false)
            assertFalse(mic.ready("a", true, true))
            mic.captured()
            assertFalse(mic.established || mic.wanted)
        }
    }

    @Test fun screenOffKeepsConfirmedCaptureAcrossRoundsAndMuteSurvivesWake() {
        val mic = joined()
        assertTrue(mic.ready("a", true, true))
        mic.captured()
        val revision = mic.revision
        mic.background(stopped = true)
        assertTrue(mic.established && mic.ready("a", false, true))
        assertEquals(revision, mic.revision)
        mic.roundChanged()
        assertTrue(mic.ready("b", false, true))
        mic.stop() // Notification mute while locked.
        mic.background(stopped = true)
        assertFalse(mic.ready("b", false, true))
        assertFalse(mic.ready("b", true, true))
        assertFalse(mic.established || mic.wanted)
    }

    @Test fun obsoleteManualGestureAndPermissionCannotFollowARoundChange() {
        val mic = joined()
        mic.stop()
        val old = mic.revision
        mic.roundChanged()
        assertFalse(mic.manual(old))
        assertTrue(mic.manual(mic.revision))
        assertFalse(mic.ready("a", true, false))
        val ticket = checkNotNull(mic.permission)
        mic.roundChanged()
        mic.result(ticket, true)
        assertFalse(mic.ready("b", true, true))
    }

    @Test fun onlyLatestChoiceSurvivesRotationAdditionAndRemovalAndPausesAreCancellable() {
        for (mute in listOf("before", "during", "never")) {
            val mic = joined()
            val request = MicrophoneRequest()
            fun update(round: String?, permitted: Boolean) {
                assertTrue(mic.observe(api, place, "session"))
                request.update(mic.ready(round.takeIf { permitted }, true, true), round, permitted)
            }
            update("a", true)
            val old = checkNotNull(request.current)
            assertTrue(request.confirm(old))
            mic.captured()
            update("a", true)
            assertSame(old, request.current)
            if (mute == "before") mic.stop()
            update("a", false)
            assertFalse(request.confirmed || request.confirm(old))
            update("b", false)
            assertNull(request.current)
            if (mute == "during") mic.stop()
            for (round in listOf("b", "c", "d")) {
                update(round, true)
                assertFalse(request.reject(old))
                assertEquals(mute == "never", request.current?.round == round)
                update(null, false)
                assertNull(request.current)
            }
        }
    }

    @Test fun removalKeepsOnlyAnExistingServiceUntilTheNextPermittedRound() {
        val mic = joined()
        val request = MicrophoneRequest()
        assertTrue(mic.ready("a", true, true))
        assertEquals(MicrophoneBridge.None, mic.bridge(null, false, true))
        mic.captured()
        mic.background(stopped = false)
        for (round in listOf("b", "c", "d")) {
            mic.roundChanged()
            request.update(mic.ready(null, false, true), null, false)
            assertNull(request.current)
            assertEquals(MicrophoneBridge.None, mic.bridge(null, false, false))
            assertEquals(MicrophoneBridge.Service, mic.bridge(null, false, true))
            mic.roundChanged()
            assertFalse(mic.ready(null, false, true))
            assertEquals(MicrophoneBridge.Publication, mic.bridge(round, true, true))
            request.update(mic.ready(round, false, true), round, true)
            assertTrue(request.confirm(checkNotNull(request.current)))
            assertEquals(MicrophoneBridge.None, mic.bridge(round, false, true))
        }
    }

    @Test fun removalCannotReviveAnInterruptedOrUnboundChoice() {
        for (stop in listOf<(CallMicrophone) -> Unit>(
            { it.stop() }, { it.checkAccess(false) }, { it.observe(api, place, null) },
            { it.observe(api, place, "replacement") },
        )) {
            val mic = joined()
            assertTrue(mic.ready("before", true, true))
            mic.captured()
            mic.background(stopped = true)
            mic.roundChanged()
            stop(mic)
            assertEquals(MicrophoneBridge.None, mic.bridge(null, false, true))
            assertEquals(MicrophoneBridge.None, mic.bridge("after", true, true))
            assertFalse(mic.ready("after", false, true))
            assertFalse(mic.ready("after", true, true))
        }
    }

    @Test fun protectionWinsAtEveryStageOfAnEstablishedHandoff() {
        for (stage in 0..2) for (permissionLost in listOf(false, true)) {
            val mic = joined()
            val request = MicrophoneRequest()
            fun update(round: String) = request.update(mic.ready(round, true, true), round, true, "old")
            update("old")
            val original = checkNotNull(request.current)
            assertTrue(request.confirm(original))
            mic.captured()
            val gesture = mic.revision
            mic.roundChanged()
            update("new")
            val next = checkNotNull(request.current)
            if (stage > 0) request.preparing()
            assertTrue(request.handingOff)
            assertFalse(request.confirm(original))
            if (stage > 1) assertTrue(request.confirm(next))
            // System hold, input change and notification mute all stop
            // the choice. A restored runtime permission is not a new gesture.
            if (permissionLost) mic.checkAccess(false) else mic.stop()
            update("new")
            assertFalse(mic.established || mic.wanted || mic.manual(gesture))
            assertFalse(request.handingOff || request.confirm(next) || request.reject(original))
            assertNull(request.current)
            assertTrue(mic.manual(mic.revision))
            update("new")
            assertFalse(request.confirm(next) || request.reject(next))
            assertTrue(request.confirm(checkNotNull(request.current)))
        }
    }
}
