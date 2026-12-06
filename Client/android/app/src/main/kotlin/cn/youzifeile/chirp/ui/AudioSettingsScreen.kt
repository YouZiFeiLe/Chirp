package cn.youzifeile.chirp.ui

import cn.youzifeile.chirp.data.LogEvent
import androidx.activity.ComponentActivity
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.telecom.CallEndpointCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.Profile
import cn.youzifeile.chirp.media.*
import kotlinx.coroutines.launch
import java.util.UUID

@Composable
internal fun AudioSettings(activity: ComponentActivity, call: CallState, model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.audioSettings)
    val control = model.calls.audio
    val audio by control.state.collectAsStateWithLifecycle()
    val owner = rememberSaveable { UUID.randomUUID().toString() }
    val requestMic = rememberPermission(activity, ChirpPermission.Microphone) {
        control.startTest(owner)
    }
    DisposableEffect(control, owner) {
        control.openSettings(owner)
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) control.stopTest(owner = owner) }
        activity.lifecycle.addObserver(observer)
        onDispose { activity.lifecycle.removeObserver(observer); control.closeSettings(owner) }
    }
    AudioSettingsForm(audio, call, back, model::configureAudio, control::chooseInput, control::chooseIdleOutput,
        { model.calls.chooseEndpoint(it, call.entryID) }, requestMic, { control.stopTest(play = it, owner = owner) }, model.calls::resumeAudio)
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
internal fun AudioSettingsForm(
    audio: AudioState, call: CallState, back: () -> Unit,
    change: (AudioPreset, Boolean, Float) -> Unit = { _, _, _ -> }, chooseInput: (Int) -> Unit = {},
    chooseOutput: (Int) -> Unit = {}, chooseEndpoint: (CallEndpointCompat) -> Unit = {},
    startTest: () -> Unit = {}, stopTest: (Boolean) -> Unit = {}, resumeAudio: () -> Unit = {},
) {
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    fun configure(preset: AudioPreset = audio.preset, enabled: Boolean = audio.activation, threshold: Float = audio.threshold) =
        change(preset, enabled, threshold)
    SettingsPage(stringResource(R.string.audio_settings), back) {
        SettingsGroup(stringResource(R.string.audio_presets), inset = true) {
            Note(R.drawable.ic_lock, stringResource(R.string.audio_process_locally))
            Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                AudioPreset.entries.forEach { preset ->
                    val selected = audio.preset == preset
                    val canSelect = audio.test != MicrophoneTestPhase.Playing
                    val fill by animateColorAsState(
                        if (selected) colors.secondaryContainer else colors.surface,
                        animationSpec = tween(160),
                        label = "Preset card fill",
                    )
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = fill,
                        contentColor = if (selected) colors.onSecondaryContainer else colors.onSurface,
                    ) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .selectable(
                                    selected = selected,
                                    enabled = canSelect,
                                    role = Role.RadioButton,
                                    onClick = { view.chirpHaptic(); configure(preset = preset) },
                                )
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            RadioButton(selected, onClick = null, enabled = canSelect, modifier = Modifier.padding(top = 2.dp))
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(
                                    stringResource(preset.label()),
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Text(
                                    stringResource(preset.description()),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
            if (audio.reading.processing && !audio.applied && audio.reading.preset != audio.preset) {
                Text(stringResource(R.string.preset_changing), color = colors.primary, style = MaterialTheme.typography.labelLarge)
            }
            Surface(shape = RoundedCornerShape(12.dp), color = colors.primaryContainer.copy(alpha = .65f)) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Glyph(R.drawable.ic_tune, Modifier.size(18.dp), tint = colors.primary)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            stringResource(when {
                                audio.applied -> R.string.preset_in_use
                                call.micOn || audio.test == MicrophoneTestPhase.Starting -> R.string.preset_applying
                                call.room != null -> R.string.preset_selected_muted
                                else -> R.string.preset_saved
                            }, stringResource(audio.preset.label())),
                            style = MaterialTheme.typography.labelLarge,
                            color = colors.onPrimaryContainer,
                        )
                        Text(
                            stringResource(if (audio.preset.rnnoise) R.string.audio_rnnoise_on else R.string.audio_rnnoise_off),
                            style = MaterialTheme.typography.labelSmall,
                            color = colors.onSurfaceVariant,
                        )
                    }
                }
            }
            SettingsDescription(stringResource(R.string.audio_switch_help))
        }
        SettingsGroup(stringResource(R.string.voice_activation), inset = true) {
            AudioToggle(stringResource(R.string.voice_activation_enable), audio.activation) {
                view.chirpHaptic(confirm = true)
                configure(enabled = it)
            }
            VoiceActivationMeter(
                audio = audio,
                onThresholdChange = { configure(threshold = it) },
            )
            SettingsDescription(stringResource(R.string.audio_threshold_help))
            SettingsDescription(stringResource(R.string.audio_wait_capture))
        }
        val defaultRoute = stringResource(R.string.audio_default)
        val inputName = audio.inputs.find { it.id == audio.input }?.name ?: defaultRoute
        val outputName = if (call.room != null) call.endpoint?.outputLabel() else audio.outputs.find { it.id == audio.output }?.outputLabel()
        SettingsGroup {
            SettingsDisclosure(R.drawable.ic_mic, stringResource(R.string.audio_input), inputName) {
                Column(Modifier.selectableGroup()) {
                    RadioSetting(defaultRoute, audio.input == 0, { chooseInput(0) })
                    audio.inputs.forEach { device ->
                        RadioSetting(device.name, audio.input == device.id, { chooseInput(device.id) })
                    }
                }
            }
            SettingsDivider()
            SettingsDisclosure(R.drawable.ic_speaker, stringResource(R.string.audio_output), outputName ?: defaultRoute) {
                if (call.room != null) CallOutputOptions(call, chooseEndpoint)
                else Column(Modifier.selectableGroup()) {
                    RadioSetting(defaultRoute, audio.output == 0, { chooseOutput(0) })
                    audio.outputs.forEach { device ->
                        RadioSetting(device.outputLabel(), audio.output == device.id, { chooseOutput(device.id) })
                    }
                }
            }
        }
        if (audio.fellBack) Notice(stringResource(R.string.audio_device_fallback))
        if (call.room != null && !call.listening) Note(R.drawable.ic_speaker, stringResource(R.string.listening_paused))
        if (call.routeChanging) Text(stringResource(R.string.audio_route_changing))
        SettingsGroup(stringResource(R.string.microphone_test), inset = true) {
            SettingsDescription(stringResource(R.string.microphone_test_detail))
            if (audio.test == MicrophoneTestPhase.Idle) {
                Button(startTest, enabled = call.room == null, shape = CircleShape) {
                    Glyph(R.drawable.ic_mic, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.microphone_test_start))
                }
            } else {
                Surface(shape = CircleShape, color = colors.secondaryContainer, contentColor = colors.primary) {
                    Text(
                        stringResource(when (audio.test) {
                            MicrophoneTestPhase.Starting -> R.string.microphone_test_starting
                            MicrophoneTestPhase.Measuring -> R.string.microphone_test_measuring
                            MicrophoneTestPhase.Playing -> R.string.microphone_test_playing
                            else -> R.string.microphone_test_stopping
                        }),
                        Modifier.padding(horizontal = 12.dp, vertical = 5.dp),
                        style = MaterialTheme.typography.labelLarge,
                    )
                }
                if (audio.test == MicrophoneTestPhase.Playing) {
                    LinearProgressIndicator(
                        progress = { audio.progress },
                        modifier = Modifier.fillMaxWidth().clip(CircleShape),
                    )
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedButton({ stopTest(false) }, shape = CircleShape) {
                        Text(stringResource(R.string.microphone_test_stop))
                    }
                    Button({ stopTest(true) }, enabled = audio.test == MicrophoneTestPhase.Measuring, shape = CircleShape) {
                        Text(stringResource(R.string.microphone_test_listen))
                    }
                }
            }
            SettingsDescription(stringResource(R.string.permission_mic_purpose))
            if (call.room != null) SettingsDescription(stringResource(R.string.microphone_test_leave))
        }
        if (call.held) {
            Notice(stringResource(R.string.manual_resume_hint))
            Button(resumeAudio, shape = CircleShape) { Text(stringResource(R.string.audio_resume_call)) }
        }
        if (audio.error == "AUDIO_PRESET_FAILED") {
            Text(stringResource(R.string.audio_kept, stringResource(audio.preset.label())))
            Text(stringResource(R.string.preset_unconfirmed_help))
        }
        if (audio.error != null) ErrorNote(audio.error) else call.failure?.let { ErrorNote(it) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun VoiceActivationMeter(
    audio: AudioState,
    onThresholdChange: (Float) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val animatedLevel by animateFloatAsState(
        targetValue = audio.reading.level.coerceIn(0f, 1f),
        animationSpec = spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = Spring.StiffnessMedium),
        label = "Voice level",
    )
    val thresholdFraction = ((audio.threshold - (-80f)) / 70f).coerceIn(0f, 1f)
    val gateOpen = audio.activation && audio.reading.processing && audio.reading.open
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = colors.surface,
    ) {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.voice_threshold, audio.threshold.toInt()),
                    style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                )
                Surface(
                    shape = CircleShape,
                    color = if (gateOpen) colors.primaryContainer else colors.surfaceContainerHigh,
                    contentColor = if (gateOpen) colors.primary else colors.onSurfaceVariant,
                ) {
                    Text(
                        stringResource(when {
                            !audio.activation -> R.string.audio_activation_off
                            !audio.reading.processing -> R.string.audio_wait_input
                            audio.reading.open -> R.string.audio_activation_open
                            else -> R.string.audio_activation_wait
                        }),
                        Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
            val trackFill = colors.surfaceContainerHighest
            val activeFill = if (gateOpen || !audio.activation && audio.reading.processing) colors.primary else colors.onSurfaceVariant
            val markerColor = if (audio.activation) colors.primary else colors.outline
            Canvas(Modifier.fillMaxWidth().height(22.dp).clip(CircleShape)) {
                val radius = CornerRadius(size.height * .5f)
                drawRoundRect(trackFill, cornerRadius = radius)
                if (animatedLevel > 0.005f) {
                    drawRoundRect(
                        color = activeFill,
                        size = Size((size.width * animatedLevel).coerceAtLeast(size.height * .5f), size.height),
                        cornerRadius = radius,
                    )
                }
                if (audio.activation) {
                    val x = (size.width * thresholdFraction).coerceIn(3.dp.toPx(), size.width - 3.dp.toPx())
                    drawLine(
                        color = markerColor,
                        start = Offset(x, 2.dp.toPx()),
                        end = Offset(x, size.height - 2.dp.toPx()),
                        strokeWidth = 3.dp.toPx(),
                    )
                }
            }
            Text(
                if (audio.reading.processing) stringResource(R.string.voice_input_level, audio.reading.db.toInt())
                else stringResource(R.string.voice_no_input),
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = colors.onSurfaceVariant,
            )
            val threshold = rememberSliderState(value = audio.threshold, steps = 69, trackRange = -80f..-10f)
            threshold.value = audio.threshold
            Slider(threshold, onThresholdChange, enabled = audio.activation)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                SettingsDescription(stringResource(R.string.more_sensitive))
                SettingsDescription(stringResource(R.string.more_quiet))
            }
        }
    }
}

@Composable
internal fun AudioToggle(title: String, checked: Boolean, change: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .toggleable(checked, role = Role.Switch, onValueChange = change)
            .heightIn(min = 48.dp)
            .padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium)
        Switch(checked, null)
    }
}

internal fun AudioPreset.label() = when (this) {
    AudioPreset.RNNoise -> R.string.preset_rnnoise
    AudioPreset.WebRTC -> R.string.preset_webrtc
    AudioPreset.EchoOnly -> R.string.preset_echo
}

private fun AudioPreset.description() = when (this) {
    AudioPreset.RNNoise -> R.string.preset_desc_rnnoise
    AudioPreset.WebRTC -> R.string.preset_desc_webrtc
    AudioPreset.EchoOnly -> R.string.preset_desc_echo
}

@Composable
private fun AudioDevice.outputLabel() = when (type) {
    android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> stringResource(R.string.audio_earpiece)
    android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> stringResource(R.string.audio_speaker)
    else -> name
}

@Composable
internal fun CallEndpointCompat.outputLabel() = when (type) {
    CallEndpointCompat.TYPE_EARPIECE -> stringResource(R.string.audio_earpiece)
    CallEndpointCompat.TYPE_SPEAKER -> stringResource(R.string.audio_speaker)
    else -> name.toString()
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
internal fun MemberAudioDialog(
    member: RoomMember,
    call: CallState,
    model: CallController,
    dismiss: () -> Unit,
    profile: Profile? = null,
    loadAvatar: (suspend (Profile) -> android.graphics.Bitmap?)? = null,
) {
    val volume = call.volumes[member.identity] ?: 1f
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    val sheet = rememberBottomSheetState(
        initialValue = SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
    )
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = sheet,
        sheetMaxWidth = 560.dp,
        containerColor = colors.surfaceContainerLow,
        contentColor = colors.onSurface,
    ) {
        Row(
            Modifier.fillMaxWidth().padding(start = 20.dp, end = 14.dp, bottom = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Avatar(
                member.identity,
                member.name,
                profile,
                loadAvatar,
                size = 46.dp,
                speaking = member.speaking && member.microphoneEnabled == true && member.present,
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    stringResource(R.string.member_audio_title),
                    style = MaterialTheme.typography.labelLarge,
                    color = colors.primary,
                )
                Text(
                    member.name,
                    Modifier.semantics { heading() },
                    style = MaterialTheme.typography.headlineSmall,
                )
            }
            TextButton(onClick = dismiss) { Text(stringResource(R.string.close)) }
        }
        HorizontalDivider(color = colors.outlineVariant.copy(alpha = .55f))
        Column(
            Modifier
                .fillMaxWidth()
                .weight(1f, fill = false)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            val tracks = call.diagnostics.filter { it.identity == member.identity }
            val status = memberAudioStatus(member.present, tracks)
            val statusText = if (status == MemberAudioStatus.DecryptionFailed && tracks.any { it.decryptionFailure == VoiceFailure.MissingKey })
                R.string.track_key_missing else status.label()

            Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = colors.surfaceContainerLowest) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        stringResource(R.string.member_status_heading),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.primary,
                    )
                    MemberAudioIndicators(member, showLabels = true)
                    Text(
                        stringResource(statusText),
                        style = MaterialTheme.typography.bodyMedium,
                        color = if (status == MemberAudioStatus.DecryptionFailed) colors.error else colors.onSurfaceVariant,
                    )
                }
            }

            Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = colors.surfaceContainerLowest) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            stringResource(R.string.member_volume, (volume * 100).toInt()),
                            style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"),
                            fontWeight = FontWeight.SemiBold,
                        )
                        SettingsDescription(stringResource(R.string.volume_local_help))
                    }
                    val level = rememberSliderState(value = volume, steps = 39, trackRange = 0f..2f)
                    level.value = volume
                    Slider(level, { model.setMemberVolume(member.identity, it) })
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        FilledTonalButton(
                            onClick = { view.chirpHaptic(); model.toggleMemberMute(member.identity) },
                            shape = CircleShape,
                        ) {
                            Text(stringResource(if (volume == 0f) R.string.member_restore_volume else R.string.member_local_mute))
                        }
                        OutlinedButton(
                            onClick = { view.chirpHaptic(); model.setMemberVolume(member.identity, 1f) },
                            enabled = volume != 1f,
                            shape = CircleShape,
                        ) {
                            Text(stringResource(R.string.member_reset_volume))
                        }
                    }
                }
            }

            call.trust.peers.find { it.identity == member.identity }?.let { peer ->
                RoomPeerActions(peer, call.trust, model, dismiss, containerColor = colors.surfaceContainerLowest)
            }
            if (tracks.isNotEmpty()) SettingsGroup(containerColor = colors.surfaceContainerLowest) {
                SettingsDisclosure(
                    R.drawable.ic_waveform,
                    stringResource(R.string.connections_heading),
                    stringResource(R.string.track_local_observations),
                ) {
                    if (member.microphoneEnabled == false) SettingsDescription(stringResource(R.string.muted_stats_note))
                    tracks.forEachIndexed { index, track ->
                        Text(stringResource(R.string.track_index, index + 1), style = MaterialTheme.typography.titleSmall)
                        Text(stringResource(if (track.subscribed) R.string.track_subscribed else R.string.track_unsubscribed))
                        Text(qualityLabel(track.quality))
                        track.jitterMS?.let { Text(stringResource(R.string.track_jitter, it.toInt())) }
                        track.averageJitterBufferMS?.let { Text(stringResource(R.string.track_average_jitter_buffer, it.toInt())) }
                        track.roundTripMS?.let { Text(stringResource(R.string.track_rtt, it.toInt())) }
                        track.lost?.let { Text(stringResource(R.string.track_lost, it)) }
                        track.received?.let { Text(stringResource(R.string.track_received, it)) }
                        track.decryptionFailure?.let {
                            Text(stringResource(R.string.encryption_track_label), style = MaterialTheme.typography.labelSmall)
                            Text(stringResource(if (it == VoiceFailure.MissingKey) R.string.track_key_missing else R.string.track_decrypt_failed))
                        }
                        track.lastDecryptionMS?.let {
                            val seconds = (it / 1000).coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
                            Text(pluralStringResource(R.plurals.track_decrypted, seconds, seconds))
                        }
                    }
                }
            }
        }
    }
}

internal fun MemberAudioStatus.label(): Int = when (this) {
    MemberAudioStatus.NoTransport -> R.string.track_no_transport
    MemberAudioStatus.NoTrack -> R.string.track_not_published
    MemberAudioStatus.Muted -> R.string.microphone_off
    MemberAudioStatus.NetworkLost -> R.string.track_network_lost
    MemberAudioStatus.SubscriptionFailed -> R.string.track_subscription_failed
    MemberAudioStatus.Unsubscribed -> R.string.track_unsubscribed
    MemberAudioStatus.DecryptionFailed -> R.string.track_decrypt_failed
    MemberAudioStatus.Verified -> R.string.track_verified
    MemberAudioStatus.Waiting -> R.string.track_waiting
}

@Composable
private fun qualityLabel(quality: String): String = stringResource(when (quality) {
    "EXCELLENT" -> R.string.quality_excellent
    "GOOD" -> R.string.quality_good
    "POOR" -> R.string.quality_poor
    "LOST" -> R.string.quality_lost
    else -> R.string.quality_unknown
})

@Composable
internal fun StorageSettings(model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.storageSettings)
    var bytes by remember { mutableLongStateOf(0L) }
    var busy by remember { mutableStateOf(false) }
    var cleared by remember { mutableStateOf(false) }
    var confirmClear by rememberSaveable { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    LaunchedEffect(model) { while (true) { bytes = model.calls.attachmentCacheSize(); kotlinx.coroutines.delay(1000) } }
    SettingsPage(stringResource(R.string.storage_cache), back) {
        Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = colors.surfaceContainerLow) {
            Row(
                Modifier.padding(22.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Surface(shape = RoundedCornerShape(16.dp), color = colors.primaryContainer, contentColor = colors.primary) {
                    Glyph(R.drawable.ic_attach, Modifier.padding(14.dp).size(24.dp))
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        stringResource(R.string.cache_size),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.onSurfaceVariant,
                    )
                    Text(
                        android.text.format.Formatter.formatFileSize(context, bytes),
                        style = MaterialTheme.typography.displaySmall,
                        color = colors.onSurface,
                    )
                }
            }
        }
        SettingsGroup {
            SettingRow(
                R.drawable.ic_attach,
                stringResource(R.string.cache_clear),
                stringResource(R.string.cache_auto_clear),
                onClick = { confirmClear = true },
                enabled = !busy,
                destructive = true,
            )
        }
        if (busy) {
            LinearProgressIndicator(Modifier.fillMaxWidth().clip(CircleShape))
            Text(stringResource(R.string.cache_clearing))
        }
        if (cleared) Notice(stringResource(R.string.cache_cleared), icon = R.drawable.ic_check)
        error?.let { ErrorNote(it) }
    }
    if (confirmClear) {
        ConfirmDestructiveAction(
            R.string.cache_clear_question, stringResource(R.string.cache_clear_effects), R.string.cache_clear,
            close = { confirmClear = false },
            action = {
                busy = true
                error = null
                cleared = false
                scope.launch {
                    try {
                        model.calls.clearAttachmentCache()
                        bytes = model.calls.attachmentCacheSize()
                        cleared = true
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        error = "ATTACHMENT_CACHE_CLEAR_FAILED"
                    } finally {
                        busy = false
                    }
                }
            },
            icon = R.drawable.ic_attach,
        )
    }
}
