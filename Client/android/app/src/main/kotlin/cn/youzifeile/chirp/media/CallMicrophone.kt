package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.Gateway
import cn.youzifeile.chirp.data.verify

internal enum class MicProtection {
    inputList, manualInput, managerMute, systemMode, manualOutput, actualOutput, failedRoute, endpointList, currentEndpoint,
    initialHandsetInputs, initialHandsetEndpoints
}
internal enum class MicrophoneAccess { Granted, Denied, Settings, Cancelled }
internal enum class MicrophoneBridge { None, Service, Publication }
internal enum class MicBlock {
    off, wrongCall, staleButton, alreadyRequested, background, held, systemMuted, protection,
    changingPreset, changingRoute, starting, noSession, noRound, noPermit, disconnected,
    unknownMute, initialRoute, endpoint, device, service, permission, permissionPending, changed
}

/** Main dispatcher. One object per Join tap, including both switch checks.
 * Only the reservation owner may bind it, and only an ordered activation
 * supplies the session. A permission result is never itself an open command. */
internal class CallMicrophone(private val login: Gateway, private val room: String) {
    class Permission(val round: String, val automatic: Boolean) {
        var launched = false
            private set
        fun launch(): Boolean {
            if (launched) return false
            launched = true
            return true
        }
    }

    private var receipt: Admission? = null
    private var session: String? = null
    private var automatic = true
    private var started = false
    private var authorized = false
    var hadPermission = false
        private set
    var permission: Permission? = null
        private set
    var wanted = true
        private set
    var established = false
        private set
    var revision = 0L
        private set

    // Initial device discovery can only preserve an unconsumed Join choice.
    // There is no timer that re-opens a microphone after a stop.
    val awaitingInitialRoute get() = automatic && wanted && !started && !established
    fun acceptsRefresh(source: MicProtection) = awaitingInitialRoute &&
        (source == MicProtection.initialHandsetInputs || source == MicProtection.initialHandsetEndpoints)
    fun captureRequested() { started = true }

    var confirmInput = false
        private set

    fun revoke(source: MicProtection) {
        if (wanted) confirmInput = when (source) {
            MicProtection.inputList, MicProtection.actualOutput, MicProtection.failedRoute,
            MicProtection.endpointList, MicProtection.currentEndpoint -> true
            else -> false
        }
        stop()
    }

    fun bind(owner: Gateway, place: Admission) {
        verify(owner === login && place.room == room && receipt == null, "GROUP_STATE_CHANGED")
        receipt = place
    }

    fun observe(owner: Gateway, place: Admission, formalSession: String?): Boolean {
        if (owner !== login || place != receipt || formalSession.isNullOrEmpty() ||
            session != null && session != formalSession) {
            stop()
            return false
        }
        session = formalSession
        return true
    }

    fun boundTo(owner: Gateway, place: Admission, formalSession: String?) =
        owner === login && place == receipt && session != null && session == formalSession

    fun manual(expected: Long): Boolean {
        if (wanted || session == null || revision != expected) return false
        revision++
        automatic = false
        confirmInput = false
        wanted = true
        return true
    }

    fun roundChanged() {
        // A gesture drawn for the previous round cannot request the next one.
        // An already-made choice survives unless its permission is outstanding.
        if (permission != null) stop() else revision++
    }

    fun stop() {
        revision++
        wanted = false
        established = false
        authorized = false
        permission = null
    }

    fun background(stopped: Boolean) {
        if (!established && (stopped || permission?.launched != true)) stop()
    }

    // A removal retires the entire publication. Keep the existing service type
    // so the same confirmed choice can resume after a new grant, even onPause.
    // Neither bridge grants capture or starts a service in the background.
    fun bridge(round: String?, switching: Boolean, serviceActive: Boolean) = when {
        !established || !serviceActive -> MicrophoneBridge.None
        round == null -> MicrophoneBridge.Service
        switching -> MicrophoneBridge.Publication
        else -> MicrophoneBridge.None
    }

    fun result(ticket: Permission, granted: Boolean) {
        if (ticket !== permission) return
        permission = null
        if (granted) {
            authorized = true
            hadPermission = true
        } else stop()
    }

    // Observe revocation even in a rebuild gap. A later system grant cannot
    // restore an old choice or complete an outstanding permission request.
    fun checkAccess(granted: Boolean) {
        if (granted) hadPermission = true
        if (granted && permission == null) authorized = true
        if (!granted && authorized) stop()
    }

    fun ready(round: String?, foreground: Boolean, granted: Boolean): Boolean {
        checkAccess(granted)
        if (permission != null && permission?.round != round) stop()
        if (!wanted || session == null || round == null || permission != null) return false
        if (!foreground && !established) {
            stop()
            return false
        }
        if (!granted) {
            permission = Permission(round, automatic)
            return false
        }
        return true
    }

    fun captured() {
        if (wanted && authorized && session != null) established = true
    }
}
