package cn.youzifeile.chirp.ui

import android.os.ParcelUuid
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.telecom.CallEndpointCompat
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.media.CallState

private fun CallState.alternateBuiltInOutput(): CallEndpointCompat? {
    if (endpoints.size != 2 || endpoints.none { it.identifier == endpoint?.identifier }) return null
    val alternate = when (endpoint?.type) {
        CallEndpointCompat.TYPE_SPEAKER -> CallEndpointCompat.TYPE_EARPIECE
        CallEndpointCompat.TYPE_EARPIECE -> CallEndpointCompat.TYPE_SPEAKER
        else -> return null
    }
    return endpoints.singleOrNull { it.type == alternate }
}

internal fun CallEndpointCompat.endpointIcon(): Int = when (type) {
    CallEndpointCompat.TYPE_EARPIECE -> R.drawable.ic_earpiece
    CallEndpointCompat.TYPE_BLUETOOTH, CallEndpointCompat.TYPE_WIRED_HEADSET -> R.drawable.ic_headphones
    else -> R.drawable.ic_speaker
}

@Composable
internal fun CallOutputOptions(call: CallState, choose: (CallEndpointCompat) -> Unit) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        call.endpoints.forEach { endpoint ->
            val selected = call.endpoint?.identifier == endpoint.identifier
            val enabled = call.canChangeOutput
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = if (selected) colors.secondaryContainer else colors.surfaceContainerLowest,
                contentColor = if (selected) colors.onSecondaryContainer else colors.onSurface,
            ) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = { choose(endpoint) })
                        .heightIn(min = 52.dp)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = if (selected) colors.primary else colors.surfaceContainer,
                        contentColor = if (selected) colors.onPrimary else colors.onSurfaceVariant,
                    ) {
                        Glyph(endpoint.endpointIcon(), Modifier.padding(7.dp).size(18.dp))
                    }
                    Text(
                        endpoint.outputLabel(),
                        Modifier.weight(1f),
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    )
                    RadioButton(selected, onClick = null, enabled = enabled)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RoomAudioOutputButton(call: CallState, modifier: Modifier, choose: (CallEndpointCompat) -> Unit) {
    var showDevices by rememberSaveable(call.entryID) { mutableStateOf(false) }
    var requested by rememberSaveable(call.entryID) { mutableStateOf<ParcelUuid?>(null) }
    val view = LocalView.current
    val current = call.endpoint
    val alternate = call.alternateBuiltInOutput()
    val pickerTitle = stringResource(R.string.audio_output_device)
    val currentName = current?.outputLabel()
    val action = when (alternate?.type) {
        CallEndpointCompat.TYPE_SPEAKER -> stringResource(R.string.audio_use_speaker)
        CallEndpointCompat.TYPE_EARPIECE -> stringResource(R.string.audio_use_earpiece)
        else -> pickerTitle
    }
    val icon = (alternate ?: current)?.endpointIcon() ?: R.drawable.ic_speaker
    val dismiss = {
        showDevices = false
        requested = null
    }
    val select: (CallEndpointCompat) -> Unit = { endpoint ->
        view.chirpHaptic()
        if (endpoint.identifier == current?.identifier) dismiss()
        else {
            requested = endpoint.identifier
            choose(endpoint)
        }
    }
    LaunchedEffect(requested, current?.identifier, call.routeChanging, call.error, call.endpoints) {
        if (requested != null && !call.routeChanging) {
            if (requested == current?.identifier) dismiss()
            else if (call.error == "AUDIO_ROUTE_UNAVAILABLE" || call.endpoints.none { it.identifier == requested }) {
                requested = null
                showDevices = true
            }
        }
    }

    val enabled = call.canChangeOutput && call.endpoints.isNotEmpty()
    val externalActive = current?.type in setOf(CallEndpointCompat.TYPE_BLUETOOTH, CallEndpointCompat.TYPE_WIRED_HEADSET)
    val corner by animateDpAsState(
        if (externalActive || showDevices) 16.dp else 26.dp,
        spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = Spring.StiffnessMedium),
        label = "Output button corner",
    )
    val scheme = MaterialTheme.colorScheme
    val container by animateColorAsState(
        if (!enabled) scheme.onSurface.copy(alpha = .12f)
        else if (externalActive) scheme.secondaryContainer else scheme.surfaceContainerHighest,
        animationSpec = tween(180),
        label = "Output button fill",
    )
    val content by animateColorAsState(
        if (!enabled) scheme.onSurface.copy(alpha = .38f)
        else if (externalActive) scheme.onSecondaryContainer else scheme.onSurface,
        animationSpec = tween(180),
        label = "Output button content",
    )
    val shape = RoundedCornerShape(corner)
    Surface(
        modifier
            .fillMaxHeight()
            .minimumInteractiveComponentSize()
            .clip(shape)
            .combinedClickable(
                enabled = enabled,
                role = Role.Button,
                onLongClickLabel = pickerTitle,
                onLongClick = { view.chirpHaptic(); showDevices = true },
                onClick = { if (alternate == null) { view.chirpHaptic(); showDevices = true } else select(alternate) },
            )
            .semantics {
                contentDescription = action
                if (currentName != null) stateDescription = currentName
            },
        shape = shape,
        color = container,
        contentColor = content,
    ) {
        Column(
            Modifier.padding(horizontal = 8.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                Glyph(icon, Modifier.size(20.dp))
                if (alternate == null) Glyph(R.drawable.ic_expand_more, Modifier.size(14.dp))
            }
            Text(
                if (alternate == null) currentName ?: pickerTitle else action,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Medium,
                textAlign = TextAlign.Center,
            )
        }
    }
    if (showDevices) {
        val sheetState = rememberBottomSheetState(
            initialValue = SheetValue.Hidden,
            enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
        )
        ModalBottomSheet(
            onDismissRequest = dismiss,
            sheetState = sheetState,
            sheetMaxWidth = 520.dp,
            containerColor = scheme.surfaceContainerLow,
            contentColor = scheme.onSurface,
        ) {
            Column(
                Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Surface(shape = CircleShape, color = scheme.primaryContainer, contentColor = scheme.primary) {
                        Glyph(R.drawable.ic_speaker, Modifier.padding(10.dp).size(20.dp))
                    }
                    Text(
                        pickerTitle,
                        Modifier.weight(1f).semantics { heading() },
                        style = MaterialTheme.typography.titleLarge,
                    )
                    TextButton(onClick = dismiss) { Text(stringResource(R.string.close)) }
                }
                if (call.routeChanging) {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text(stringResource(R.string.audio_route_changing), style = MaterialTheme.typography.bodyMedium)
                }
                if (call.error == "AUDIO_ROUTE_UNAVAILABLE" || call.endpoints.isEmpty()) {
                    ErrorNote("AUDIO_ROUTE_UNAVAILABLE")
                }
                CallOutputOptions(call, select)
            }
        }
    }
}
