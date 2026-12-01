package cn.youzifeile.chirp.ui

import android.os.ParcelUuid
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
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

@Composable
internal fun CallOutputOptions(call: CallState, choose: (CallEndpointCompat) -> Unit) {
    Column(Modifier.selectableGroup()) {
        call.endpoints.forEach { endpoint ->
            RadioSetting(endpoint.outputLabel(), call.endpoint?.identifier == endpoint.identifier,
                { choose(endpoint) }, enabled = call.canChangeOutput)
        }
    }
}

@Composable
internal fun RoomAudioOutputButton(call: CallState, modifier: Modifier, choose: (CallEndpointCompat) -> Unit) {
    var showDevices by rememberSaveable(call.entryID) { mutableStateOf(false) }
    var requested by rememberSaveable(call.entryID) { mutableStateOf<ParcelUuid?>(null) }
    val current = call.endpoint
    val alternate = call.alternateBuiltInOutput()
    val pickerTitle = stringResource(R.string.audio_output_device)
    val currentName = current?.outputLabel()
    val action = when (alternate?.type) {
        CallEndpointCompat.TYPE_SPEAKER -> stringResource(R.string.audio_use_speaker)
        CallEndpointCompat.TYPE_EARPIECE -> stringResource(R.string.audio_use_earpiece)
        else -> pickerTitle
    }
    val icon = when ((alternate ?: current)?.type) {
        CallEndpointCompat.TYPE_EARPIECE -> R.drawable.ic_earpiece
        CallEndpointCompat.TYPE_BLUETOOTH, CallEndpointCompat.TYPE_WIRED_HEADSET -> R.drawable.ic_headphones
        else -> R.drawable.ic_speaker
    }
    val dismiss = {
        showDevices = false
        requested = null
    }
    val select: (CallEndpointCompat) -> Unit = { endpoint ->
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
    val shape = RoundedCornerShape(24.dp)
    val colors = ButtonDefaults.filledTonalButtonColors()
    Surface(
        modifier.fillMaxHeight().minimumInteractiveComponentSize().clip(shape)
            .combinedClickable(enabled = enabled, role = Role.Button, onLongClickLabel = pickerTitle,
                onLongClick = { showDevices = true }, onClick = { if (alternate == null) showDevices = true else select(alternate) })
            .semantics {
                contentDescription = action
                if (currentName != null) stateDescription = currentName
            },
        shape = shape, color = if (enabled) colors.containerColor else colors.disabledContainerColor,
        contentColor = if (enabled) colors.contentColor else colors.disabledContentColor,
    ) {
        Column(Modifier.padding(horizontal = 6.dp, vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Glyph(icon, Modifier.size(20.dp))
                if (alternate == null) Glyph(R.drawable.ic_expand_more, Modifier.size(14.dp))
            }
            Text(if (alternate == null) currentName ?: pickerTitle else action, maxLines = 2, overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.labelMedium, textAlign = TextAlign.Center)
        }
    }
    if (showDevices) ChirpDialog(onDismissRequest = dismiss, icon = R.drawable.ic_speaker,
        title = { Text(pickerTitle) }, text = {
            Column {
                if (call.routeChanging) Text(stringResource(R.string.audio_route_changing))
                if (call.error == "AUDIO_ROUTE_UNAVAILABLE" || call.endpoints.isEmpty()) ErrorNote("AUDIO_ROUTE_UNAVAILABLE")
                CallOutputOptions(call, select)
            }
        }, confirmButton = { TextButton(dismiss) { Text(stringResource(R.string.close)) } })
}
