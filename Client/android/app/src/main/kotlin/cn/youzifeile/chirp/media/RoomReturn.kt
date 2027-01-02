package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withTimeoutOrNull

/** Main dispatcher. The caller owns cancellation, including the handoff to a new authenticated login. */
internal suspend fun CallController.rejoin(
    session: ActiveAccount, plan: RoomRejoin, current: () -> Boolean,
): Admission? {
    val api = session.api
    val elapsed = plan.elapsed
    fun destination(): LobbyRoom {
        session.check()
        verify(current() && elapsed() < plan.deadline && admission == null, "GROUP_STATE_CHANGED")
        checkReturn(plan)
        return plan.visit.check(api, session.local.ref, session.snapshot())
    }

    suspend fun enter(ready: Deferred<Boolean>): Admission? {
        val me = api.currentIdentity(plan.visit.owner)
        verify(me.admin == session.login.admin, "IDENTITY_CHANGED")
        destination()
        session.refreshLobby()
        val room = destination()
        val attempt = RoomAttempt(api, room, null, plan.visit.secret(), elapsed, lobby = {
            verify(plan.inTime, "CLIENT_NETWORK_TIMEOUT")
            destination()
            session.snapshot().lobby
        }, current = { admission })
        val place = try {
            expectReturn(plan, attempt.microphone)
            attempt.enter(null, release = { invalid("GROUP_STATE_CHANGED") }) { checked, target ->
                join(api, session.local, checked, target, attempt.microphone, plan.visit) {
                    destination()
                    session.trust()
                }
            }
        } finally {
            forget(attempt.microphone)
            attempt.close()
        } ?: return null
        val lobby = session.snapshot().lobby
        setRoomInfo(lobby.rooms, lobby.maintenance.active)
        return place.takeIf { ready.await() }
    }

    while (plan.canTry && current()) {
        delay(plan.backoff())
        plan.checkRelease(api)
        currentCoroutineContext().ensureActive()
        destination()
        val ready = plan.begin()
        val started = elapsed()
        val epoch = LogEpoch.capture()
        var outcome = LogOutcome.failed
        var failure: String? = null
        try {
            var place: Admission? = null
            withTimeoutOrNull(minOf(20_000L, plan.deadline - started)) {
                place = enter(ready)
            } ?: invalid("CLIENT_NETWORK_TIMEOUT")
            if (place != null) {
                outcome = LogOutcome.succeeded
                return place
            }
        } catch (e: Exception) {
            failure = e.clientFailure().code
            if (!currentCoroutineContext().isActive) outcome = LogOutcome.cancelled
            currentCoroutineContext().ensureActive()
            if (!e.roomTransportFailure(api) || !api.isOpen || !plan.canTry ||
                !plan.inTime || admission != null) throw e
        } finally {
            epoch?.record(NetworkDetail.Rejoin(plan.end.source, plan.attempts,
                plan.loginRestored(api), elapsed() - started), outcome, failure)
        }
    }
    return null
}
