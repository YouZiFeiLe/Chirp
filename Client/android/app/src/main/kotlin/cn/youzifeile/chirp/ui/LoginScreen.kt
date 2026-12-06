package cn.youzifeile.chirp.ui

import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
internal fun LoginScreen(
    state: MainState,
    onAddressChange: (String) -> Unit,
    onConfirm: (String) -> Unit,
    onLogin: (Boolean) -> Unit,
    onCancel: () -> Unit,
    onRegister: () -> Unit,
    onLocalPermission: () -> Unit,
    onSettings: () -> Unit,
    onRetryClock: () -> Unit,
    onRetryLogin: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    BackHandler(enabled = state.completingLogin, onBack = onCancel)
    Scaffold(topBar = {
        ScreenBar("", brand = true) {
            FilledTonalIconButton(
                onClick = onSettings,
                enabled = !state.completingLogin,
                modifier = Modifier.padding(end = 6.dp),
                colors = IconButtonDefaults.filledTonalIconButtonColors(
                    containerColor = colors.surfaceContainerHigh,
                    contentColor = colors.primary,
                ),
            ) {
                Glyph(R.drawable.ic_tune, label = stringResource(R.string.security_settings))
            }
        }
    }) { insets ->
        BoxWithConstraints(
            Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets).imePadding(),
            contentAlignment = Alignment.TopCenter,
        ) {
            val wide = maxWidth >= 840.dp && LocalDensity.current.fontScale <= 1.3f
            val form: @Composable () -> Unit = {
                ConnectionForm(
                    state, state.address, onAddressChange, onConfirm, onLogin, onCancel,
                    onRegister, onLocalPermission, onRetryClock, onRetryLogin,
                )
            }
            Column(
                Modifier
                    .widthIn(max = if (wide) 960.dp else 512.dp)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .heightIn(min = maxHeight)
                    .padding(horizontal = 24.dp, vertical = if (wide) 32.dp else 16.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                if (wide) {
                    Row(horizontalArrangement = Arrangement.spacedBy(48.dp), verticalAlignment = Alignment.CenterVertically) {
                        LoginHeader(Modifier.weight(1f))
                        Column(Modifier.weight(1f)) { form() }
                    }
                } else {
                    LoginHeader()
                    form()
                }
            }
        }
    }
}

@Composable
private fun LoginHeader(modifier: Modifier = Modifier) {
    val colors = MaterialTheme.colorScheme
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (!compactWindowHeight()) ConversationArtwork()
        Text(
            stringResource(R.string.connection_title),
            Modifier.semantics { heading() },
            style = MaterialTheme.typography.headlineLarge,
        )
        Text(
            stringResource(R.string.welcome_body),
            style = MaterialTheme.typography.bodyLarge,
            color = colors.onSurfaceVariant,
        )
    }
}

@Composable
private fun ConversationArtwork() {
    val colors = MaterialTheme.colorScheme
    Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.extraLarge, color = colors.primaryContainer) {
        SignalArtwork(
            Modifier.fillMaxWidth().height(140.dp).background(
                Brush.horizontalGradient(listOf(colors.secondaryContainer, colors.primaryContainer, colors.secondaryContainer)),
            ),
            ink = colors.primary,
            accent = colors.tertiary,
        )
    }
}

@Composable
private fun ConnectionForm(
    state: MainState,
    address: String,
    onAddressChange: (String) -> Unit,
    onConfirm: (String) -> Unit,
    onLogin: (Boolean) -> Unit,
    onCancel: () -> Unit,
    onRegister: () -> Unit,
    onLocalPermission: () -> Unit,
    onRetryClock: () -> Unit,
    onRetryLogin: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val connection = state.connection
    val focus = LocalFocusManager.current
    val addressLabel = stringResource(R.string.server_address)
    val confirmed = connection != null
    val busy = state.authorizing || state.checking || state.completingLogin
    val invalidAddress = state.error?.code == "INVALID_SERVER_ADDRESS"
    val confirm = {
        if (address.isNotBlank() && !busy) {
            focus.clearFocus()
            onConfirm(address)
        }
    }

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        ClockNotice(state.clock, onRetryClock)
        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = MaterialTheme.shapes.large,
            color = colors.surfaceContainerLow,
        ) {
            Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Glyph(R.drawable.ic_link, Modifier.size(18.dp), tint = colors.primary)
                    Text(
                        addressLabel,
                        Modifier.weight(1f).clearAndSetSemantics {},
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    if (confirmed) {
                        Surface(shape = CircleShape, color = colors.primaryContainer, contentColor = colors.primary) {
                            Glyph(R.drawable.ic_check, Modifier.padding(4.dp).size(14.dp))
                        }
                    }
                }
                OutlinedTextField(
                    address,
                    onAddressChange,
                    Modifier.fillMaxWidth().semantics { contentDescription = addressLabel },
                    enabled = !busy,
                    singleLine = true,
                    shape = MaterialTheme.shapes.medium,
                    placeholder = { Text(stringResource(R.string.server_address_example), color = colors.onSurfaceVariant) },
                    isError = invalidAddress,
                    supportingText = {
                        Text(
                            stringResource(when {
                                invalidAddress -> R.string.error_address
                                confirmed -> R.string.server_verified
                                else -> R.string.server_help
                            }),
                        )
                    },
                    trailingIcon = if (confirmed) ({ Glyph(R.drawable.ic_check, tint = colors.primary) }) else null,
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Uri,
                        imeAction = if (confirmed) ImeAction.Done else ImeAction.Go,
                    ),
                    keyboardActions = KeyboardActions(onGo = { confirm() }, onDone = { focus.clearFocus() }),
                )
                if (!confirmed || state.checking && !state.openingRegistration && !state.completingLogin) {
                    Button(
                        confirm,
                        Modifier.fillMaxWidth().heightIn(min = 52.dp),
                        enabled = address.isNotBlank() && !busy,
                        shape = CircleShape,
                    ) {
                        if (state.checking) {
                            CircularProgressIndicator(Modifier.size(20.dp), color = LocalContentColor.current, strokeWidth = 2.dp)
                            Text(stringResource(R.string.server_checking), Modifier.padding(start = 8.dp))
                        } else {
                            Text(stringResource(R.string.server_confirm), style = MaterialTheme.typography.titleMedium)
                        }
                    }
                }
                if (state.completingLogin) {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (state.authorizing || state.checking) {
                            CircularProgressIndicator(Modifier.size(24.dp))
                            Text(stringResource(R.string.finishing_login))
                        } else {
                            IdentityActionButton(stringResource(R.string.pairing_retry_login), R.drawable.ic_check,
                                state.clock.ready, onRetryLogin)
                        }
                        OutlinedButton(onCancel, shape = CircleShape) { Text(stringResource(R.string.cancel)) }
                    }
                } else if (confirmed) {
                    AnimatedContent(
                        targetState = state.authorizing,
                        transitionSpec = { fadeIn(tween(180)) togetherWith fadeOut(tween(120)) },
                        label = "Login authorization stage",
                    ) { authorizing ->
                        if (authorizing) {
                            Column(
                                Modifier.fillMaxWidth(),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                state.loginQr?.let { url ->
                                    val bitmap = remember(url) { qrBitmap(url).asImageBitmap() }
                                    Surface(
                                        Modifier.widthIn(max = 248.dp).fillMaxWidth().aspectRatio(1f),
                                        color = Color.White,
                                        shape = RoundedCornerShape(20.dp),
                                        shadowElevation = 1.dp,
                                    ) {
                                        Image(
                                            bitmap,
                                            stringResource(R.string.phone_login),
                                            Modifier.fillMaxSize().padding(12.dp),
                                            filterQuality = FilterQuality.None,
                                        )
                                    }
                                }
                                Text(
                                    stringResource(if (state.loginQr != null) R.string.phone_login_scan_help else R.string.passkey_waiting),
                                    color = colors.onSurfaceVariant,
                                    style = MaterialTheme.typography.bodyMedium,
                                    textAlign = TextAlign.Center,
                                )
                                OutlinedButton(onCancel, shape = CircleShape) { Text(stringResource(R.string.cancel)) }
                            }
                        } else {
                            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Button(
                                    { onLogin(false) },
                                    Modifier.fillMaxWidth().heightIn(min = 52.dp),
                                    enabled = !busy && state.clock.ready,
                                    shape = CircleShape,
                                ) {
                                    Glyph(R.drawable.ic_key, Modifier.size(20.dp), tint = LocalContentColor.current)
                                    Text(
                                        stringResource(R.string.passkey),
                                        Modifier.padding(start = 8.dp),
                                        style = MaterialTheme.typography.titleMedium,
                                    )
                                }
                                if (connection.deviceLogin) {
                                    FilledTonalButton(
                                        { onLogin(true) },
                                        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                                        enabled = !busy && state.clock.ready,
                                        shape = CircleShape,
                                        colors = ButtonDefaults.filledTonalButtonColors(
                                            containerColor = colors.secondaryContainer,
                                            contentColor = colors.onSecondaryContainer,
                                        ),
                                    ) {
                                        Glyph(R.drawable.ic_qr, Modifier.size(20.dp), tint = colors.primary)
                                        Text(
                                            stringResource(R.string.phone_login),
                                            Modifier.padding(start = 8.dp),
                                            style = MaterialTheme.typography.titleMedium,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    connection.updatePolicy?.let { policy ->
                        HorizontalDivider(color = colors.outlineVariant.copy(alpha = .5f))
                        Note(R.drawable.ic_notice, stringResource(R.string.new_version, policy.latest.version), color = colors.primary)
                        Text(policy.description(), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                    }
                }
            }
        }
        if (confirmed && !state.authorizing && !state.completingLogin && connection.register != null) {
            Box(Modifier.fillMaxWidth().padding(top = 2.dp), contentAlignment = Alignment.Center) {
                FilledTonalButton(
                    onClick = onRegister,
                    modifier = Modifier.heightIn(min = 48.dp),
                    enabled = !busy,
                    shape = CircleShape,
                    colors = ButtonDefaults.filledTonalButtonColors(
                        containerColor = colors.surfaceContainerLow,
                        contentColor = colors.primary,
                    ),
                ) {
                    Glyph(R.drawable.ic_person_add, Modifier.size(18.dp))
                    Text(
                        stringResource(if (state.openingRegistration) R.string.opening_registration else R.string.register),
                        Modifier.padding(start = 8.dp),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
        if (!invalidAddress) state.error?.let { ErrorNote(it) }
        if (Build.VERSION.SDK_INT >= 37 && state.error?.isConnectionFailure == true) {
            FilledTonalButton(onLocalPermission, shape = CircleShape) { Text(stringResource(R.string.local_network)) }
        }
    }
}
