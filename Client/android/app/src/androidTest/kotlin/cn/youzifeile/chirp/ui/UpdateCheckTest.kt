package cn.youzifeile.chirp.ui

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.runtime.*
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.BuildConfig
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.CallState
import java.io.File
import kotlinx.coroutines.channels.Channel
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/** Synthetic accounts and release responses only. Intercept the browser intent before it leaves the app. */
@OptIn(ExperimentalTestApi::class)
class UpdateCheckTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val replies = Channel<ReleaseVersion?>(Channel.UNLIMITED)
    private val installed = checkNotNull(ReleaseVersion.parse(BuildConfig.VERSION_NAME + "." + BuildConfig.CLIENT_BUILD))
    private val newer = installed.copy(build = installed.build + 1)
    private val signedOut = MainState(busy = null, clock = ClockReading(ClockStatus.Ready))
    private var signedIn by mutableStateOf(false)
    private var english by mutableStateOf(false)
    private var large by mutableStateOf(false)

    private fun show(launch: Boolean = false, comparison: Comparison? = null) {
        val activity = compose.activity
        val account = previewCall().first.copy(comparison = comparison)
        compose.setContent {
            val model = viewModel {
                MainViewModel(activity.application as ChirpApplication) { replies.receive() }
            }
            LaunchedEffect(model) { if (launch) model.updates.check(automatic = true) }
            val language = DeviceConfigurationOverride.Locales(LocaleList(if (english) "en" else "zh-CN"))
            DeviceConfigurationOverride(if (large) language then DeviceConfigurationOverride.FontScale(1.5f) then
                DeviceConfigurationOverride.ForcedSize(DpSize(320.dp, 760.dp)) else language) {
                ChirpTheme(darkTheme = english) {
                    ChirpApp(activity, if (signedIn) account else signedOut, CallState(), model)
                }
            }
        }
    }

    private fun capture(name: String) {
        if (InstrumentationRegistry.getArguments().getString("visualUpdates") != "true") return
        val dir = File(compose.activity.getExternalFilesDir(null), "ui-checks").apply { mkdirs() }
        File(dir, "$name.png").outputStream().use {
            compose.onRoot().captureToImage().asAndroidBitmap().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    private fun versionRow(label: String): SemanticsNodeInteraction =
        compose.onNode(hasText(label) and hasClickAction()).performScrollTo().assertIsDisplayed()
            .assertHeightIsAtLeast(48.dp)

    private fun assertSingleLine(text: String) {
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNodeWithText(text, useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { check(it(layouts)) }
        val layout = layouts.single()
        assertEquals(text, 1, layout.lineCount)
        assertFalse(text, layout.isLineEllipsized(0))
        assertEquals(text, text.length, layout.getLineEnd(0))
        assertTrue(text, layout.getLineRight(0) <= layout.size.width + 1)
    }

    @Test fun checkBeforeAndAfterSignInAndOnlyOpenTheDownloadPageOnRequest() {
        val opened = mutableListOf<Intent>()
        val monitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                if (intent.action != Intent.ACTION_VIEW) return null
                opened += intent
                return Instrumentation.ActivityResult(Activity.RESULT_OK, null)
            }
        }
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        instrumentation.addMonitor(monitor)
        try {
            show()
            compose.onNodeWithContentDescription("设置").performClick()
            compose.onNodeWithText("隐私政策与联系方式").performScrollTo()
            capture("settings-zh")
            versionRow("检查更新").performClick()
            compose.onNodeWithText("检查中…").assertIsNotEnabled()
            compose.runOnIdle { replies.trySend(installed) }
            compose.onNodeWithText("Chirp 已是最新版本。").assertIsDisplayed()
            versionRow("检查更新").performClick()
            compose.runOnIdle { replies.trySend(null) }
            compose.onNodeWithText("无法检查更新，请稍后重试。").assertIsDisplayed()
            compose.runOnIdle { signedIn = true; english = true }
            compose.onNodeWithText("Me").performClick()
            compose.onNodeWithText("Privacy policy and contact").performScrollTo()
            capture("account-en")
            versionRow("Check for updates").performClick()
            compose.runOnIdle { replies.trySend(newer) }
            compose.onNodeWithText(newer.display, substring = true).assertIsDisplayed()
            capture("update-en")
            compose.runOnIdle { assertTrue(opened.isEmpty()) }
            compose.onNodeWithText("Open download page").assertIsDisplayed().performClick()
            compose.runOnIdle {
                assertEquals("https://getchirp.youzifeile.com/", opened.single().dataString)
                assertTrue(opened.single().hasCategory(Intent.CATEGORY_BROWSABLE))
            }
        } finally { instrumentation.removeMonitor(monitor) }
    }

    @Test fun narrowLargeTextKeepsTheVersionAndActionIntactWhileChecking() {
        english = true
        large = true
        signedIn = true
        show()
        compose.onNodeWithText("Me").performClick()
        compose.onNodeWithText("Sign out").performScrollTo()
        val row = versionRow("Check for updates")
        capture("account-en-large")
        for (text in listOf("Chirp version", installed.display, "Check for updates")) assertSingleLine(text)
        val height = row.fetchSemanticsNode().size.height
        row.performClick()
        val checking = compose.onNodeWithText("Checking…").assertIsNotEnabled()
        assertEquals(height, checking.fetchSemanticsNode().size.height)
        capture("checking-en-large")
    }

    @Test fun minimizedVerificationAllowsManualFeedback() {
        english = true
        signedIn = true
        show(comparison = Comparison("device", ComparisonKind.Authorize, SystemClock.elapsedRealtime() + 120_000))
        compose.onNodeWithText("Hide").performClick()
        compose.onNodeWithText("Me").performClick()
        // Bring the version row above the floating verification strip and navigation bar.
        compose.onNodeWithText("Sign out").performScrollTo()
        versionRow("Check for updates").performClick()
        compose.onNodeWithText("Checking…").assertIsNotEnabled()
        compose.runOnIdle { replies.trySend(installed) }
        compose.onNodeWithText("Chirp is up to date.").assertIsDisplayed()
    }

    @Test fun startupNoticeSurvivesLanguageChangeAndCanBeDismissed() {
        replies.trySend(newer)
        show(launch = true)
        compose.onNodeWithText("前往下载页").assertIsDisplayed()
        capture("startup-zh")
        compose.runOnIdle { english = true }
        compose.onNodeWithText("Open download page").assertIsDisplayed()
        compose.onNodeWithText("前往下载页").assertDoesNotExist()
        compose.onNode(hasContentDescription("Dismiss") and hasClickAction()).performClick()
        compose.onNodeWithText("Open download page").assertDoesNotExist()
    }

    @Test fun leavingSettingsDropsLateManualResults() {
        show()
        compose.onNodeWithContentDescription("设置").performClick()
        versionRow("检查更新").performClick()
        compose.onNodeWithText("检查中…").assertIsNotEnabled()
        compose.runOnIdle { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithContentDescription("设置").assertIsDisplayed()
        compose.runOnIdle { replies.trySend(newer) }
        compose.onNodeWithText("前往下载页").assertDoesNotExist()
    }
}
