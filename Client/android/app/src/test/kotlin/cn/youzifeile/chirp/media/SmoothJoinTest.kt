package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.yield
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class SmoothJoinTest {
    private val source = Admission("friends", hexId(1))
    private val room = LobbyRoom("day", "晨光", "露台", true, false, emptyList(), 0, false)
    private val lobby = Lobby(Profile(alice.account, "Alice", 1, null), listOf(room), emptyList(), Maintenance.Off)

    @Test fun adminSearchFoldsDisplayNamesButNeverIdentityText() {
        assertTrue(DirectorySearch("  elodie　").label("Élodie"))
        assertTrue(DirectorySearch("CAFE\u0301").label("Book café"))
        assertTrue(DirectorySearch("readING").label("Reading"))
        assertFalse(DirectorySearch("\u0301").label("Tea"))
        assertFalse(DirectorySearch("a").identifier("á"))
        assertTrue(DirectorySearch("a").identifier("A"))
    }

    @Test fun onlyExactFormalPositionsAndBothFingerprintsCanJoin() {
        val target = RoomVerification(fixture, source.room, hexId(31), source.entry, hexId(32), alice, bob, VerificationLogin())
        val invitation = Invitation(hexId(33), bob.account, bob.id, bob.fingerprint, target.incoming)
        val open = target.openBody()
        assertEquals(setOf("target", "target_device", "room_context"), open.keys)
        assertEquals(bob.account, open.bin("target").hex())
        assertEquals(bob.id, open.bin("target_device").hex())
        assertEquals(target.outgoing, SasRoomContext.parse(open["room_context"]))
        val accepted = target.join(invitation)
        assertEquals(target.incoming, SasRoomContext.parse(accepted.body()["room_context"]))
        assertEquals(invitation.id, accepted.id.hex())
        for (stale in listOf(target.copy(room = "other"), target.copy(localEntry = hexId(39)),
            target.copy(peerEntry = hexId(40)), target.copy(session = hexId(41)),
            target.copy(peer = bob.copy(fingerprint = hexId(42, 48))),
            target.copy(local = alice.copy(fingerprint = hexId(43, 48))))) {
            rejects("VERIFICATION_ENDED") { stale.join(invitation) }
        }
        rejects("VERIFICATION_ENDED") { target.join(invitation.copy(device = hexId(35))) }
        rejects("VERIFICATION_ENDED") { target.join(invitation.copy(account = hexId(36))) }
        rejects { invitation.copy(fingerprint = hexId(37, 48)) }
    }

    @Test fun invitationsCannotOmitContextOrSilentlyPickBetweenOffers() {
        val target = RoomVerification(fixture, source.room, hexId(45), source.entry, hexId(46), alice, bob, VerificationLogin())
        val context = target.incoming.wire()
        val row = fields("room_context" to context, "id" to hexId(47).unhex(), "account" to bob.account.unhex(),
            "device" to bob.id.unhex(), "fingerprint" to bob.fingerprint.unhex(48))
        val one = Invitation.parse(row)
        val both = listOf(one, one.copy(id = hexId(48)))
        assertNull(both.singleOrNull(target::matches))
        assertNotEquals(target.join(one).id.hex(), target.join(both.last()).id.hex())
        for (key in row.keys) rejects { Invitation.parse(row - key) }
        for (key in context.keys) rejects { Invitation.parse(row + ("room_context" to (context - key))) }
        for (bad in listOf(null, context + ("extra" to true), context + ("session" to ByteArray(31)),
            context + ("from_entry" to source.entry), context + ("to_entry" to "bad"), context + ("room" to " "),
            context + ("from_hash" to ByteArray(48)), context + ("to_hash" to ByteArray(47)))) {
            rejects { Invitation.parse(row + ("room_context" to bad)) }
        }
        rejects { Invitation.parse(row + ("hash" to ByteArray(48))) }
    }

    @Test fun validatesTheSameSourceAndDestinationAtConfirmation() {
        val pending = RoomSwitch(source, room)
        pending.validate(source, lobby)
        rejects("GROUP_STATE_CHANGED") { pending.validate(source.copy(entry = hexId(2)), lobby) }
        rejects("GROUP_STATE_CHANGED") { pending.validate(null, lobby) }
        for (other in listOf(room.copy(name = "晚风"), room.copy(passwordRequired = false), room.copy(hasPlace = true))) {
            rejects("GROUP_STATE_CHANGED") { pending.validate(source, lobby.copy(rooms = listOf(other))) }
        }
        rejects("ROOM_FULL") { pending.validate(source, lobby.copy(rooms = listOf(room.copy(waiting = 10)))) }
        rejects("MAINTENANCE") { pending.validate(source, lobby.copy(maintenance = Maintenance(5, true, 5, 60))) }
    }

    @Test fun aKnownReservationCanBeRetriedEvenAtCapacityAndSwitchesInvalidateLive() {
        val held = room.copy(hasPlace = true, waiting = 10)
        val seats = lobby.copy(rooms = listOf(held))
        assertTrue(held.full)
        assertTrue(held.canRequestPlace)
        assertSame(held, held.destinationIn(seats))
        val request = RoomSwitch(source, room)
        assertNull(request.invalidReason(source, lobby))
        assertEquals("GROUP_STATE_CHANGED", request.invalidReason(source, seats))
        assertEquals("GROUP_STATE_CHANGED", request.invalidReason(null, lobby))
        assertEquals("ROOM_FULL", request.invalidReason(source, lobby.copy(rooms = listOf(held.copy(hasPlace = false)))))
        assertEquals("MAINTENANCE", request.invalidReason(source, lobby.copy(maintenance = Maintenance(3, true, 5, 60))))
    }

    @Test fun destinationIsRecheckedAfterReleasingTheSource() {
        val picked = RoomSwitch(source, room)
        picked.validate(source, lobby)
        val latest = room.copy(waiting = 2)
        assertSame(latest, picked.target.reservationIn(lobby.copy(rooms = listOf(latest))))
        for (list in listOf(emptyList(), listOf(room.copy(name = "晚风")), listOf(room.copy(passwordRequired = false)),
                listOf(room, room))) {
            rejects("GROUP_STATE_CHANGED") { picked.target.reservationIn(lobby.copy(rooms = list)) }
        }
        rejects("MAINTENANCE") { picked.target.reservationIn(lobby.copy(maintenance = Maintenance(6, true, 5, 60))) }
    }

    @Test fun afterPreflightTheServerCanReuseTheLastSeatDespiteLobbyLag() {
        for (hasPlace in listOf(false, true)) {
            val latest = room.copy(waiting = 10, hasPlace = hasPlace)
            val seats = lobby.copy(rooms = listOf(latest))
            assertTrue(latest.full)
            assertSame(latest, room.reservationIn(seats))
            rejects(if (hasPlace) "GROUP_STATE_CHANGED" else "ROOM_FULL") { room.destinationIn(seats) }
        }
    }

    @Test fun denialHasTheSamePasswordHintBeforeAndAfterPreflight() = runTest {
        for (step in listOf("/room/preflight", "/room/reserve")) {
            val api = TestGateway { path, _, _ ->
                if (path == step) Reply(403, "DENIED") else Reply(200, fields())
            }
            rejects("CLIENT_ROOM_ENTRY_DENIED") { api.reserve(api.preflight(room.id, "demo-room")) }
            rejects("DENIED") { api.reserve(api.preflight(room.id, "")) }
        }
        val full = TestGateway { path, _, _ ->
            if (path == "/room/reserve") Reply(409, "ROOM_FULL") else Reply(200, fields())
        }
        rejects("ROOM_FULL") { full.reserve(full.preflight(room.id, "demo-room")) }
    }

    @Test fun cancellationDuringReserveStillReleasesTheExactPlace() = runTest {
        val posted = CompletableDeferred<Unit>()
        val reply = CompletableDeferred<Unit>()
        val log = mutableListOf<String>()
        val api = TestGateway { path, wire, _ ->
            val body = Cbor.decode(wire).obj()
            log.add(path)
            when (path) {
                "/room/preflight", "/room/reserve" -> {
                    assertEquals(fields("room" to room.id, "password" to "private", "voice_profile" to VOICE_PROFILE), body)
                    if (path == "/room/reserve") { posted.complete(Unit); reply.await() }
                    Reply(200, if (path == "/room/reserve") hexId(3) else fields())
                }
                "/room/leave" -> {
                    assertEquals(Admission(room.id, hexId(3)).fields, body)
                    Reply(200, fields("entry_id" to hexId(3), "released" to "reservation"))
                }
                else -> error(path)
            }
        }
        val request = api.preflight(room.id, "private")
        rejects("GROUP_STATE_CHANGED") { TestGateway().reserve(request) }
        val work = launch { api.reserve(request); fail("cancelled reservation returned") }
        posted.await()
        val exit = RoomExit(work, null)
        work.cancel()
        val draining = launch { exit.awaitRelease() }
        yield()
        assertFalse(draining.isCompleted)
        reply.complete(Unit)
        draining.join()
        assertTrue(work.isCompleted)
        assertEquals(listOf("/room/preflight", "/room/reserve", "/room/leave"), log)
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun taskExitWaitsForOnlyItsOwnJobsWithinASingleDeadline() = runTest {
        val reservation = launch { delay(2_500) }
        val withdrawal = launch { delay(6_000) }
        val next = launch { delay(5_000) }
        RoomExit(reservation, withdrawal).awaitRelease()
        assertEquals(3_000L, testScheduler.currentTime)
        assertTrue(reservation.isCompleted)
        assertTrue(withdrawal.isActive)
        assertTrue(next.isActive)
        withdrawal.cancel()
        next.cancel()
    }

    @Test fun cancelledReservationRequiresAMatchingReleaseReceipt() = runTest {
        val posted = CompletableDeferred<Unit>()
        val reply = CompletableDeferred<Unit>()
        val api = TestGateway { path, _, _ ->
            when (path) {
                "/room/preflight" -> Reply(200, fields())
                "/room/reserve" -> { posted.complete(Unit); reply.await(); Reply(200, hexId(9)) }
                "/room/leave" -> Reply(200, fields("entry_id" to hexId(10), "released" to "reservation"))
                else -> error(path)
            }
        }
        val request = api.preflight(room.id, "private")
        var failure: String? = null
        val work = launch {
            try { api.reserve(request) } catch (e: ChirpException) { failure = e.code }
        }
        posted.await()
        work.cancel()
        reply.complete(Unit)
        RoomExit(work, null).awaitRelease()
        assertEquals("RESERVATION_RELEASE_UNKNOWN", failure)
    }

    @Test fun releaseRetriesOnlyUncertainTransportAndRequiresMatchingReceipt() = runTest {
        var count = 0
        val gateway = TestGateway { _, _, _ ->
            if (++count == 1) throw IOException()
            Reply(200, fields("entry_id" to source.entry, "released" to "absent"))
        }
        assertEquals(ReleasedPlace.absent, gateway.leaveRoom(source))
        assertEquals(2, count)
        rejects { gateway.leaveRoom(source.copy(entry = hexId(10))) }
        var denied = 0
        rejects("DENIED") { TestGateway { _, _, _ -> denied++; Reply(403, "DENIED") }.leaveRoom(source) }
        assertEquals(1, denied)
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun foregroundConfirmationSharesExistingWorkAcrossTheFiveSecondBoundary() = runTest {
        val clock = { testScheduler.currentTime }
        for (latency in listOf(0L, 1_060L, 3_210L, 3_870L, 4_999L, 5_000L, 11_230L)) {
            repeat(30) {
                var posts = 0
                val statuses = mutableListOf<ExitStatus>()
                val login = TestGateway { path, wire, _ ->
                    assertEquals("/room/leave", path)
                    assertEquals(source.fields, Cbor.decode(wire).obj())
                    posts++
                    delay(latency)
                    Reply(200, fields("entry_id" to source.entry, "released" to "admission"))
                }
                val start = clock()
                val exit = RoomWithdrawal(login, source, EndObservation(EndSource.leaseExpired, null, start, false),
                    this, clock) { statuses.add(it.status) }
                val release = exit.begin()
                assertEquals(ExitStatus.Confirming, exit.status)
                val confirmed = exit.confirm(login)
                assertEquals(latency < 5_000, confirmed)
                assertEquals(minOf(5_000L, latency), clock() - start)
                if (latency > 5_000) {
                    assertEquals(ExitStatus.Unknown, exit.status)
                    assertFalse(release.isCompleted)
                    assertFalse(exit.confirm(login))
                    assertEquals(10_000, clock() - start)
                }
                assertEquals(ReleasedPlace.admission, release.await().getOrThrow())
                assertTrue(exit.settled)
                assertTrue(exit.confirm(login))
                assertEquals(1, posts)
                assertEquals(1, statuses.count { it == ExitStatus.Confirmed })
            }
        }
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun lostMismatchedAndMalformedRepliesNeedANewTapOnTheSameOpenLogin() = runTest {
        for (kind in ReleasedPlace.entries) {
            var count = 0
            var open = true
            val sent = CompletableDeferred<Unit>()
            val again = CompletableDeferred<Unit>()
            val login = object : Gateway by TestGateway() {
                override val isOpen get() = open
                override suspend fun post(path: String, body: Fields): Any? {
                    assertEquals("/room/leave", path)
                    assertEquals(source.fields, body)
                    return when (++count) {
                        1, 2 -> throw IOException()
                        3 -> fields("entry_id" to hexId(3), "released" to "absent")
                        4 -> fields("released" to "admission")
                        5 -> fields("entry_id" to source.entry, "released" to "other")
                        6 -> { sent.complete(Unit); again.await(); fields("entry_id" to source.entry, "released" to kind.name) }
                        else -> error("additional release")
                    }
                }
            }
            val exit = RoomWithdrawal(login, source, EndObservation(EndSource.roomStream, null, 0, false),
                this, { testScheduler.currentTime })
            exit.begin()
            assertFalse(exit.confirm(login)) // Joined the first call, including its one transport retry.
            assertEquals(2, count)
            assertFalse(exit.confirm(TestGateway()))
            open = false
            assertFalse(exit.confirm(login))
            open = true
            assertEquals(2, count)
            repeat(3) {
                assertFalse(exit.confirm(login))
                assertEquals(ExitStatus.Unknown, exit.status)
                assertFalse(exit.settled)
            }
            val cancelled = launch { exit.confirm(login); fail("cancelled check continued") }
            sent.await()
            cancelled.cancel()
            val waiters = List(8) { async { exit.confirm(login) } }
            yield()
            assertEquals(6, count)
            open = false
            again.complete(Unit)
            waiters.forEach { assertFalse(it.await()) }
            assertTrue(exit.settled)
            assertFalse(exit.confirm(TestGateway()))
            assertEquals(6, count)
        }
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun lateRepliesCannotAdmitTheWaiterOrOverrideANewLogin() = runTest {
        val login = TestGateway()
        val other = TestGateway()
        val history = RoomHistory(login, alice)
        val next = RoomHistory(other, alice)
        val drain = CompletableDeferred<Unit>()
        val end = EndObservation(EndSource.roomStream, null, 0, false)
        val exit = RoomWithdrawal(login, source, end, this, { testScheduler.currentTime }, drain)
        history.last = exit
        exit.begin { delay(3_870); ReleasedPlace.reservation }
        assertFalse(exit.confirm(login))
        assertEquals(5_000L, testScheduler.currentTime)
        assertFalse(exit.settled)
        drain.complete(Unit)
        assertTrue(exit.settled)
        assertTrue(exit.confirm(login))
        assertNull(next.last)
        assertFalse(next.matches(login, alice))
        assertFalse(history.matches(login, bob))
        assertFalse(exit.confirm(other))

        // Sleep can advance elapsedRealtime without dispatching the timeout runnable.
        var now = 0L
        val stalled = RoomWithdrawal(login, source, end, this, { now })
        stalled.begin { now = 5_000; ReleasedPlace.absent }
        assertFalse(stalled.confirm(login))
        assertTrue(stalled.confirm(login))
    }

    @Test fun reservationRejectsAnyOldIdentifierAndOnlyReleasesTheReturnedPlace() = runTest {
        var posts = 0
        val login = TestGateway { path, _, _ ->
            posts++
            Reply(200, if (path == "/room/reserve") source.entry else fields())
        }
        val history = RoomHistory(login, alice)
        assertTrue(history.remember(source))
        assertTrue(history.remember(Admission(room.id, hexId(12))))
        val abandoned = mutableListOf<Admission>()
        rejects("GROUP_STATE_CHANGED") {
            login.reserve(login.preflight(room.id, ""), history::remember) { abandoned.add(it) }
        }
        assertEquals(listOf(Admission(room.id, source.entry)), abandoned)
        assertEquals(2, posts)
    }

    @Test fun microphoneRestrictionSurvivesUnsuccessfulReentryButNeverChangesLogins() {
        val login = TestGateway()
        val saved = RoomHistory(login, alice)
        for (source in listOf(EndSource.roomStream, EndSource.leaseExpired, EndSource.signal)) {
            saved.stopped(room.id, true, source, confirmedMic = true)
            assertNull(saved.mutedRoom)
            saved.stopped(room.id, true, source, confirmedMic = false)
            assertEquals(room.id, saved.mutedRoom)
            saved.entered(room.id)
            saved.stopped(room.id, false, EndSource.user, confirmedMic = false)
            assertEquals(room.id, saved.mutedRoom)
        }
        for (source in listOf(EndSource.systemAudio, EndSource.service, EndSource.unknown, EndSource.media)) {
            saved.stopped(room.id, true, source, confirmedMic = true)
            assertEquals(room.id, saved.mutedRoom)
        }
        assertNull(RoomHistory(TestGateway(), alice).mutedRoom)
        saved.entered("elsewhere")
        assertNull(saved.mutedRoom)
        for (source in listOf(EndSource.user, EndSource.switching, EndSource.logout, EndSource.identity)) {
            saved.stopped(room.id, true, EndSource.permit, confirmedMic = false)
            saved.stopped(room.id, true, source, confirmedMic = false)
            assertNull(saved.mutedRoom)
        }
    }

    @Test fun aHeldPlaceOnlyAppliesToTheSameRoomEvenWithDuplicateNames() {
        val full = room.copy(id = "Day-1", waiting = 10)
        val held = full.copy(id = "Day-2", hasPlace = true)
        assertFalse(full.canRequestPlace)
        assertTrue(held.canRequestPlace)
        rejects("GROUP_STATE_CHANGED") { full.reservationIn(lobby.copy(rooms = listOf(held))) }
    }

    @Test fun firstEntryChecksOnceAndConsumesOnlyThisLoginsPreflight() = runTest {
        val log = mutableListOf<String>()
        val api = TestGateway { path, wire, _ ->
            log += path
            assertEquals(room.id, Cbor.decode(wire).obj().text("room"))
            Reply(200, if (path == "/room/reserve") hexId(7) else fields())
        }
        val plan = RoomAttempt(api, room, null, "isolated", { 0 }, { lobby }, { null })
        val place = plan.enter(null, { error("no source") }) { check, destination ->
            assertEquals(room, destination())
            rejects("GROUP_STATE_CHANGED") { TestGateway().reserve(check) }
            val result = api.reserve(check)
            rejects("GROUP_STATE_CHANGED") { api.reserve(check) }
            result
        }
        assertEquals(Admission(room.id, hexId(7)), place)
        assertEquals(listOf("/room/preflight", "/room/reserve"), log)
        rejects("GROUP_STATE_CHANGED") { plan.enter(null, { error("release") }) { _, _ -> error("reserve") } }
    }

    @Test fun oneSwitchChoiceSpansBothChecksReleaseAndReservation() = runTest {
        for (interrupt in listOf("none", "first", "second", "release", "reserve")) {
            var current: Admission? = source
            val order = mutableListOf<String>()
            lateinit var plan: RoomAttempt
            fun stage(name: String) {
                order += name
                if (interrupt == name) plan.microphone.stop()
                assertFalse(plan.microphone.ready(null, true, true))
                assertNull(plan.microphone.permission)
            }
            val api = TestGateway { path, _, _ ->
                if (path == "/room/preflight") {
                    stage(if (order.isEmpty()) "first" else "second")
                    Reply(200, fields())
                } else {
                    assertEquals("/room/reserve", path)
                    stage("reserve")
                    Reply(200, hexId(8))
                }
            }
            plan = RoomAttempt(api, room, source, "isolated", { 0 }, { lobby }, { current })
            val mic = plan.microphone
            val preview = plan.inspect()
            val place = plan.enter(preview, {
                assertEquals(source, it)
                stage("release")
                current = null
                true
            }) { check, destination ->
                assertEquals(room, destination())
                api.reserve(check).also { mic.bind(api, it) }
            }
            assertEquals(listOf("first", "second", "release", "reserve"), order)
            assertTrue(mic.observe(api, checkNotNull(place), "target"))
            assertEquals(interrupt == "none", mic.ready("a", true, true))
        }
    }

    @Test fun previewRecheckOrSelectionFailureCannotReleaseTheOriginalCall() = runTest {
        for (fault in listOf("denied", "full", "replaced", "login", "renamed", "maintenance", "expired", "cancelled")) {
            var now = 100L
            var current: Admission? = source
            var rooms = lobby
            var loggedIn = true
            var count = 0
            lateinit var plan: RoomAttempt
            val api = TestGateway { path, _, _ ->
                assertEquals("/room/preflight", path)
                if (++count == 2) when (fault) {
                    "denied" -> return@TestGateway Reply(403, "DENIED")
                    "full" -> rooms = lobby.copy(rooms = listOf(room.copy(waiting = 10)))
                    "replaced" -> rooms = lobby.copy(rooms = listOf(room.copy(id = "same-name")))
                    "login" -> loggedIn = false
                    "renamed" -> rooms = lobby.copy(rooms = listOf(room.copy(name = "same-id")))
                    "maintenance" -> rooms = lobby.copy(maintenance = Maintenance(8, true, 15, 90))
                    "expired" -> now += 60_000
                    "cancelled" -> plan.close()
                }
                Reply(200, fields())
            }
            plan = RoomAttempt(api, room, source, "isolated", { now }, {
                verify(loggedIn, "SESSION_ENDED")
                rooms
            }, { current })
            val preview = plan.inspect()
            assertEquals(1, count)
            rejects("GROUP_STATE_CHANGED") {
                plan.enter(RoomSwitch(source, room), { error("release") }) { _, _ -> error("reserve") }
            }
            val reason = when (fault) {
                "denied" -> "CLIENT_ROOM_ENTRY_DENIED"
                "full" -> "ROOM_FULL"
                "expired" -> "CONFIRMATION_EXPIRED"
                "maintenance" -> "MAINTENANCE"
                "login" -> "SESSION_ENDED"
                else -> "GROUP_STATE_CHANGED"
            }
            rejects(reason) {
                plan.enter(preview, { current = null; true }) { _, _ -> error("reserve") }
            }
            assertEquals(2, count)
            assertEquals(source, current)
            assertFalse(plan.releasing || plan.released)
        }
    }

    @Test fun previewExpiresAtSixtySecondsAndCannotSurviveAReentryOrCancellation() = runTest {
        for (end in listOf("clock", "cancel", "reentry")) {
            var time = 90L
            var current = source
            var checks = 0
            val api = TestGateway { path, _, _ ->
                assertEquals("/room/preflight", path)
                checks++
                Reply(200, fields())
            }
            val plan = RoomAttempt(api, room, source, "isolated", { time }, { lobby }, { current })
            val preview = plan.inspect()
            time += 59_999L
            assertNull(plan.invalidReason(lobby))
            when (end) {
                "clock" -> time++
                "cancel" -> plan.close()
                else -> current = source.copy(entry = hexId(88))
            }
            rejects(if (end == "clock") "CONFIRMATION_EXPIRED" else "GROUP_STATE_CHANGED") {
                plan.enter(preview, { error("stale release") }) { _, _ -> error("reserve") }
            }
            assertEquals(1, checks)
        }
    }

    @Test fun cancelDuringRecheckDoesNotWithdrawEvenIfTheCheckArrivesLate() = runTest {
        val sent = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        var checks = 0
        val api = TestGateway { path, _, _ ->
            assertEquals("/room/preflight", path)
            if (++checks == 2) {
                sent.complete(Unit)
                kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) { gate.await() }
            }
            Reply(200, fields())
        }
        val plan = RoomAttempt(api, room, source, "isolated", { 0 }, { lobby }, { source })
        val preview = plan.inspect()
        val task = launch {
            plan.enter(preview, { error("release") }) { _, _ -> error("reserve") }
        }
        sent.await()
        task.cancel()
        gate.complete(Unit)
        task.join()
        assertTrue(task.isCancelled)
        assertFalse(plan.releasing)
    }

    @Test fun switchWaitsForExactReleaseAndNeverReservesAfterCancellationOrAnUnknownReceipt() = runTest {
        for (outcome in listOf("absent", "reservation", "admission", "wrong", "unknown", "cancel", "changed", "full")) {
            val sent = CompletableDeferred<Unit>()
            val gate = CompletableDeferred<Unit>()
            var current: Admission? = source
            var rooms = lobby
            val order = mutableListOf<String>()
            val api = TestGateway { path, wire, _ ->
                val body = Cbor.decode(wire).obj()
                order += path
                if (path != "/room/leave") {
                    assertEquals(room.id, body.text("room"))
                    assertEquals("isolated", body.text("password"))
                }
                when (path) {
                    "/room/preflight" -> Reply(200, fields())
                    "/room/leave" -> {
                        assertEquals(source.fields, body)
                        sent.complete(Unit)
                        gate.await()
                        if (outcome == "changed") rooms = lobby.copy(rooms = listOf(room.copy(id = "duplicate")))
                        val released = when (outcome) {
                            "unknown" -> "other"
                            "reservation", "absent" -> outcome
                            else -> "admission"
                        }
                        Reply(200, fields("entry_id" to if (outcome == "wrong") hexId(2) else source.entry,
                            "released" to released))
                    }
                    "/room/reserve" -> if (outcome == "full") Reply(409, "ROOM_FULL") else Reply(200, hexId(6))
                    else -> error(path)
                }
            }
            val plan = RoomAttempt(api, room, source, "isolated", { 0 }, { rooms }, { current })
            val preview = plan.inspect()
            var result: Admission? = null
            val task = launch {
                suspend fun perform() {
                    result = plan.enter(preview, { from ->
                        current = null
                        runCatching { api.leaveRoom(from) }.isSuccess
                    }) { check, destination ->
                        destination()
                        api.reserve(check)
                    }
                }
                when (outcome) {
                    "changed" -> rejects("GROUP_STATE_CHANGED") { perform() }
                    "full" -> rejects("ROOM_FULL") { perform() }
                    else -> perform()
                }
            }
            sent.await()
            assertNull(current)
            assertFalse(plan.released)
            val expected = listOf("/room/preflight", "/room/preflight", "/room/leave")
            assertEquals(expected, order)
            if (outcome == "cancel") task.cancel()
            gate.complete(Unit)
            task.join()
            val confirmed = outcome !in setOf("wrong", "unknown")
            assertEquals(confirmed, plan.released)
            val reserved = confirmed && outcome !in setOf("cancel", "changed")
            assertEquals(if (reserved) expected + "/room/reserve" else expected, order)
            assertEquals(if (reserved && outcome != "full") Admission(room.id, hexId(6)) else null, result)
        }
    }
}
