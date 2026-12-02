package cn.youzifeile.chirp.ui

import android.view.View
import android.view.ViewGroup
import androidx.activity.compose.setContent
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.test.espresso.Espresso.pressBack
import cn.youzifeile.chirp.MainActivity
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.GROUP_PROTOCOL
import cn.youzifeile.chirp.data.RoomInfo
import cn.youzifeile.chirp.media.CallPhase
import cn.youzifeile.chirp.media.CallState
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

class RoomMenuFocusTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test fun repeatedlyOpeningAndDismissingRoomOptionsKeepsTheRoomVisible() {
        val activity = compose.activity
        val room = RoomInfo("garden", "Garden", false, false, GROUP_PROTOCOL, 0, "available", emptyList())
        val call = CallState(room = room, phase = CallPhase.Connected, entryID = "entry", chatVisible = true)
        compose.runOnUiThread {
            activity.setContent { ChirpTheme { RoomScreen(activity, room, MainState(), call, activity.model, {}, {}) } }
        }
        val options = compose.onNodeWithContentDescription(activity.getString(R.string.room_options))
        val item = compose.onNode(hasText(activity.getString(R.string.room_information)) and hasAnyAncestor(isPopup()))
        options.assertIsDisplayed()
        var timesHidden = 0
        compose.runOnIdle {
            val content = activity.findViewById<ViewGroup>(android.R.id.content)
            content.addView(object : View(activity) {
                override fun onVisibilityChanged(changedView: View, visibility: Int) {
                    super.onVisibilityChanged(changedView, visibility)
                    if (changedView === content && visibility == INVISIBLE) timesHidden++
                }
            }, 0, ViewGroup.LayoutParams(1, 1))
        }
        repeat(6) {
            options.performTouchInput { click() }
            item.assertIsDisplayed()
            pressBack()
            item.assertDoesNotExist()
            options.assertIsDisplayed()
        }
        options.performTouchInput { click() }
        item.performClick()
        compose.onNode(hasContentDescription(activity.getString(R.string.close)) and hasAnyAncestor(isDialog()))
            .assertIsDisplayed().performClick()
        options.assertIsDisplayed()
        compose.runOnIdle { assertEquals("The room was covered during a menu focus transfer", 0, timesHidden) }
    }
}
