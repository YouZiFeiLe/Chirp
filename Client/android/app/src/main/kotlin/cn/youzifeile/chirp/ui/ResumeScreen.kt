package cn.youzifeile.chirp.ui

import androidx.activity.ComponentActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.slideInVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import cn.youzifeile.chirp.MainActivity
import cn.youzifeile.chirp.R
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay

/** Above every owned sheet. Keep its underlying destination mounted until the wake check finishes. */
@Composable
internal fun ResumeScreen(activity: ComponentActivity, cancellable: Boolean, manual: () -> Unit,
                          openingSite: Boolean = false, recovering: Boolean = false) {
    Dialog(
        // Manual login abandons the saved session. Only an explicit tap should do that.
        onDismissRequest = {},
        properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false, usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false),
    ) {
        FullScreenDialogBars()
        val view = LocalView.current
        DisposableEffect(view) {
            val owner = activity as? MainActivity
            owner?.setWelcome(view.rootView)
            onDispose { owner?.setWelcome(null) }
        }
        var slow by remember { mutableStateOf(false) }
        LaunchedEffect(activity) {
            activity.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                try { delay(2_000); slow = true; awaitCancellation() }
                finally { slow = false }
            }
        }
        ResumeContent(slow, cancellable, openingSite, recovering, manual)
    }
}

@Composable
internal fun ResumeContent(slow: Boolean, cancellable: Boolean, openingSite: Boolean,
                           recovering: Boolean = false, manual: () -> Unit) {
    val sky = colorResource(R.color.chirp_welcome_sky)
    val surface = MaterialTheme.colorScheme.surface
    Surface(Modifier.fillMaxSize()) {
        // Revealing the manual sign-in action must not move the mark under the user's finger.
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to sky, .45f to surface, 1f to surface))) {
            Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(16.dp)) {
                ChirpAppIcon(88.dp)
                Text(stringResource(R.string.app_name), style = MaterialTheme.typography.headlineLarge,
                    fontWeight = FontWeight.Bold)
            }
            AnimatedVisibility(
                visible = slow || recovering,
                modifier = Modifier.align(Alignment.BottomCenter).safeDrawingPadding()
                    .padding(horizontal = 32.dp, vertical = 64.dp),
                enter = fadeIn() + slideInVertically { it / 3 },
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.5.dp,
                            trackColor = MaterialTheme.colorScheme.primary.copy(alpha = .18f))
                        Text(stringResource(when {
                            openingSite -> R.string.connecting_site
                            recovering -> R.string.restoring_login
                            else -> R.string.checking_sign_in
                        }),
                            Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                            style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (cancellable) ChirpSoftButton(manual) {
                        Text(stringResource(R.string.manual_login))
                    }
                }
            }
        }
    }
}
