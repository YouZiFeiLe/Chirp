package cn.youzifeile.chirp.data

import android.app.KeyguardManager
import android.app.UiAutomation
import android.media.AudioRecord
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.media.*
import kotlinx.coroutines.*

internal fun UiAutomation.finishCommand(command: String) {
    ParcelFileDescriptor.AutoCloseInputStream(executeShellCommand(command)).use { output ->
        // EOF signals completion. Never copy shell output into the log.
        while (output.read() >= 0) {}
    }
}

/** Disposable emulator only. Observe the real recorder and scheduled rounds;
 * foreground changes do not create a new request or change the schedule. */
internal suspend fun verifyBackgroundCapture(
    app: ChirpApplication, host: ActivityScenario<ComponentActivity>, user: GatewayIntegrationTest.User,
    preset: AudioPreset, report: (String) -> Unit, input: () -> AudioRecord?,
    transmitting: () -> Boolean, stopped: () -> Boolean, capture: CaptureHandoff,
) = coroutineScope {
    val calls = app.calls
    val main = Dispatchers.Main.immediate
    val group = withContext(main) { checkNotNull(calls.group) }
    val power = app.getSystemService(PowerManager::class.java)
    val keyguard = app.getSystemService(KeyguardManager::class.java)
    val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
    val now = SystemClock::elapsedRealtime
    val trust = launch(main) {
        while (isActive) {
            delay(18_000)
            user.refreshTrust(group)
        }
    }
    var installed = 0L
    var changes = 0
    val previous = group.afterRotationInstall
    suspend fun window(ms: Long, lead: Long, locked: Boolean = false, muted: Boolean = false) {
        val (recorder, initial, started) = withContext(main) {
            if (!muted) {
                val target = withTimeout(5_000) {
                    while (calls.state.value.keys == null) delay(20)
                    checkNotNull(calls.state.value.keys).sample.target
                }
                // Use the observed next switch as reference. The 131 s case
                // straddles two ordinary 60 s rotations on the local fixture.
                delay((target - lead - now()).coerceAtLeast(0))
                check(transmitting() && calls.audio.state.value.reading.preset == preset)
            } else {
                calls.mute(group.place.entry)
                withTimeout(5_000) { while (!stopped()) delay(20) }
            }
            calls.foreground(false, stopped = true)
            Triple(input(), changes, now())
        }
        var checks = 0
        var wait = 0L
        var maxAge = -1L
        host.moveToState(Lifecycle.State.CREATED)
        try {
            if (locked) {
                automation.finishCommand("input keyevent KEYCODE_SLEEP")
                withTimeout(5_000) { while (power.isInteractive) delay(30) }
            }
            withContext(main) {
                // ActivityScenario waits for idle. Record the actual read age
                // separately from the gap between main-thread observations.
                var last = now()
                while (now() - started < ms) {
                    val state = calls.state.value
                    check(calls.group === group && state.failure == null && !state.held && state.permission == null) {
                        val cause = group.ending.cause
                        "Background capture elapsed=${now() - started} checks=$checks changes=${changes - initial} " +
                            "group=${calls.group === group} held=${state.held} wanted=${state.wantsMic} on=${state.micOn} " +
                            "age=${capture.sampleAgeMS ?: -1} source=${cause?.source} code=${cause?.code} error=${state.failure?.code}"
                    }
                    check(!locked || !power.isInteractive)
                    check(input() === recorder)
                    if (muted) check(stopped() && recorder == null) else {
                        check(state.wantsMic && recorder?.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                        check(calls.audio.settings.preset == preset)
                        check(capture.sameRecorder == true)
                        val age = checkNotNull(capture.sampleAgeMS)
                        check(age < 500)
                        maxAge = maxOf(maxAge, age)
                        if (transmitting()) {
                            wait = maxOf(wait, now() - last)
                            last = now()
                        }
                        check(now() - last < 500)
                    }
                    checks++
                    delay(minOf(50L, (started + ms - now()).coerceAtLeast(1)))
                }
                check(checks > 0)
                val end = now()
                val delta = changes - initial
                val since = if (installed == 0L) -1 else end - installed
                report("capture-background preset=${preset.ordinal} elapsedMs=${end - started} sinceRotationMs=$since " +
                    "changes=$delta checks=$checks maxWaitMs=$wait maxAgeMs=$maxAge locked=${if (locked) 1 else 0} " +
                    "muted=${if (muted) 1 else 0} saver=${if (power.isPowerSaveMode) 1 else 0}")
                if (muted) check(stopped()) else {
                    check(transmitting() && delta == (if (locked) 2 else 1))
                    check(kotlin.math.abs(since - (if (locked) 24_260L else 1_240L)) < 2_000)
                }
            }
        } finally {
            withContext(NonCancellable) {
                if (locked) {
                    automation.finishCommand("input keyevent KEYCODE_WAKEUP")
                    if (!keyguard.isDeviceSecure) automation.finishCommand("wm dismiss-keyguard")
                    withTimeout(8_000) { while (!power.isInteractive || keyguard.isKeyguardLocked) delay(40) }
                }
                host.moveToState(Lifecycle.State.RESUMED)
                withContext(main) { calls.foreground(true) }
            }
        }
    }
    try {
        withContext(main) {
            group.afterRotationInstall = { previous(); installed = now(); changes++ }
        }
        window(12_000, 10_760)
        window(131_000, 46_740, locked = true)
        window(12_000, 0, muted = true)
    } finally {
        withContext(NonCancellable + main) {
            group.afterRotationInstall = previous
            trust.cancelAndJoin()
        }
    }
}
