package cn.youzifeile.chirp.ui

import androidx.activity.ComponentActivity
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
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
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.telecom.CallEndpointCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.LogEvent
import cn.youzifeile.chirp.media.*
import java.util.UUID
import kotlin.math.roundToLong
import kotlinx.coroutines.launch

@Composable
internal fun AudioSettings(activity: ComponentActivity, call: CallState, model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.audioSettings)
    val control = model.calls.audio
    val audio by control.state.collectAsStateWithLifecycle()
    val membershipSounds by model.calls.membershipSounds.collectAsStateWithLifecycle()
    // The selected preset can be restored. A recording owner belongs to one visible page.
    val owner = remember(activity, control) { UUID.randomUUID().toString() }
    val requestMic = rememberPermission(activity, ChirpPermission.Microphone, onRetryableDenial = {
        control.reportError("MICROPHONE_PERMISSION")
    }) {
        control.startTest(owner)
    }
    // Telecom owns the in-call route. Only the standalone microphone test
    // may request an idle communication route or resume it after an interruption.
    if (call.room == null) DisposableEffect(activity, control, owner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> control.openSettings(owner)
                Lifecycle.Event.ON_PAUSE -> control.stopTest(owner = owner)
                Lifecycle.Event.ON_STOP -> control.closeSettings(owner)
                else -> Unit
            }
        }
        activity.lifecycle.addObserver(observer)
        onDispose { activity.lifecycle.removeObserver(observer); control.closeSettings(owner) }
    }
    AudioSettingsForm(
        audio, call, back, model::configureAudio, control::chooseInput, control::chooseIdleOutput,
        { if (model.calls.admission?.entry == call.entryID) model.calls.route(it) }, requestMic,
        { control.stopTest(play = it, owner = owner) }, model.calls::resume, control::retryPreset,
        membershipSounds, model::membershipSounds,
    )
}

@Composable
private fun AudioSettingsGroup(content: @Composable ColumnScope.() -> Unit) {
    CompositionLocalProvider(LocalSettingRowPadding provides 8.dp) {
        SettingsGroup(content = content)
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
internal fun AudioSettingsForm(
    audio: AudioState, call: CallState, back: () -> Unit,
    change: (AudioPreset, Boolean, Float) -> Unit = { _, _, _ -> }, chooseInput: (Int) -> Unit = {},
    chooseOutput: (Int) -> Unit = {}, chooseEndpoint: (CallEndpointCompat) -> Unit = {},
    startTest: () -> Unit = {}, stopTest: (Boolean) -> Unit = {}, resumeAudio: () -> Unit = {},
    retryPreset: () -> Unit = {},
    membershipSounds: Boolean = true, setMembershipSounds: (Boolean) -> Unit = {},
) {
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    var selection by rememberSaveable(audio.preset) { mutableStateOf(audio.preset) }
    val idle = audio.test == MicrophoneTestPhase.Idle
    val canSelect = idle && !call.micChanging && !call.routeChanging && !call.held && !audio.changingPreset
    val canApplyPreset = idle && call.canChangePreset && !audio.changingPreset
    val presetError = audio.error == "AUDIO_PRESET_FAILED" || audio.error == "CLIENT_AUDIO_PRESET_RECOVERY_FAILED"
    var choosingAgain by remember(audio.error, audio.changingPreset) { mutableStateOf(false) }
    fun configure(preset: AudioPreset = audio.preset, enabled: Boolean = audio.activation, threshold: Float = audio.threshold) =
        change(preset, enabled, threshold)

    val pending = selection != audio.preset && !audio.changingPreset
    val retrySelection = pending && audio.error == "AUDIO_PRESET_FAILED" && !choosingAgain
    val awaitingMic = call.room != null && call.wantsMic && !call.held && !call.systemMuted &&
        (!call.live || !call.micOn)
    val processing = remember { BringIntoViewRequester() }
    val activationCard = remember { BringIntoViewRequester() }
    val scope = rememberCoroutineScope()
    LaunchedEffect(pending, presetError, audio.unconfirmed, call.held) {
        if (pending || !call.held && (presetError || audio.unconfirmed)) {
            // Keep the choices and any recovery action together when the footer or status changes.
            withFrameNanos { }
            processing.bringIntoView()
        }
    }
    SettingsPage(
        stringResource(R.string.audio_settings), back, backEnabled = !audio.changingPreset, spacing = 10.dp,
        actions = {
            TextButton({ scope.launch { processing.bringIntoView() } }) {
                Glyph(R.drawable.ic_tune, Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(stringResource(R.string.adjust_noise))
            }
        },
        belowTitle = when {
            call.held -> ({ ResumeListening(call.resumingAudio, resumeAudio) })
            awaitingMic -> ({
                val tones = LocalChirpTones.current
                val tone = if (call.live) tones.blue else tones.amber
                Surface(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                    shape = MaterialTheme.shapes.medium, color = tone.container) {
                    Note(R.drawable.ic_mic,
                        stringResource(if (call.live) R.string.preset_applying else R.string.preset_pending_audio),
                        Modifier.padding(horizontal = 14.dp, vertical = 12.dp)
                            .semantics { liveRegion = LiveRegionMode.Polite }, color = tone.ink)
                }
            })
            else -> null
        },
        footer = if (!pending) null else ({
            PendingPreset(
                selection, canApplyPreset, inCall = call.room != null, interrupted = call.held, retry = retrySelection,
                cancel = { selection = audio.preset },
                apply = { configure(preset = selection) },
            )
        }),
    ) {
        val testPermission = audio.error == "MICROPHONE_PERMISSION" && idle && call.room == null &&
            !audio.cleanupFailed && !microphoneAllowed()
        if (audio.cleanupFailed) ErrorNote("AUDIO_TEST_CLEANUP_FAILED")
        else if (audio.error != null && !presetError && !testPermission) ErrorNote(audio.error)
        else call.failure?.let { ErrorNote(it) }

        SectionHeading(stringResource(R.string.audio_section_devices),
            if (call.room != null && idle) stringResource(R.string.microphone_test_leave) else null)
        val defaultRoute = stringResource(R.string.audio_default)
        val inputName = audio.inputs.find { it.id == audio.input }?.name ?: defaultRoute
        val muted = call.room != null && (!call.wantsMic || call.held || call.systemMuted)
        val inputLabel = if (muted && !call.systemMuted) stringResource(R.string.audio_input_muted, inputName) else inputName
        val selectedOutput = audio.selectedOutput
        val actualOutput = audio.actualOutput
        val callOutput = call.outputName(actualOutput)
        val outputName = when {
            call.room == null -> selectedOutput?.outputLabel() ?: defaultRoute
            call.routeChanging -> stringResource(R.string.audio_route_changing)
            call.held -> stringResource(if (call.resumingAudio) R.string.audio_reconnecting else R.string.held_call)
            callOutput == null -> stringResource(when {
                !call.chatVisible -> R.string.output_pending
                call.endpoints.isEmpty() -> R.string.audio_no_alternate
                else -> R.string.audio_managed
            })
            call.endpoints.isEmpty() -> stringResource(R.string.audio_managed_output, callOutput)
            call.reportedEndpoint(actualOutput) == null -> stringResource(R.string.waiting_for_output_list, callOutput)
            else -> callOutput
        }
        AudioSettingsGroup {
            SettingsDisclosure(R.drawable.ic_mic, stringResource(R.string.audio_input), inputLabel, tone = ChirpTone.Mint, gull = GullPose.Microphone) {
                Column(Modifier.selectableGroup()) {
                    RadioSetting(defaultRoute, audio.input == 0, { chooseInput(0) }, canSelect)
                    audio.inputs.forEach { device ->
                        RadioSetting(device.name, audio.input == device.id, { chooseInput(device.id) }, canSelect)
                    }
                }
            }
            SettingsDivider()
            SettingsDisclosure(R.drawable.ic_speaker, stringResource(R.string.audio_output), outputName, tone = ChirpTone.Blue, gull = GullPose.Speaker) {
                if (call.room != null) CallOutputOptions(call, audio.changingPreset, audio.actualOutput, chooseEndpoint)
                else Column(Modifier.selectableGroup()) {
                    RadioSetting(defaultRoute, selectedOutput == null, { chooseOutput(0) }, canSelect)
                    audio.outputs.forEach { device ->
                        RadioSetting(device.outputLabel(), selectedOutput?.id == device.id, { chooseOutput(device.id) }, canSelect)
                    }
                }
            }
            if (call.room != null && idle) {
                SettingsDivider()
                SettingRow(R.drawable.ic_waveform, stringResource(if (audio.activation) R.string.adjust_threshold else R.string.voice_controls),
                    if (audio.activation) stringResource(R.string.voice_threshold, audio.threshold.toInt()) else stringResource(R.string.voice_always_on),
                    onClick = { scope.launch { activationCard.bringIntoView() } }, tone = ChirpTone.Iris)
            }
        }
        audio.actualInput?.takeIf { it.id != audio.input }?.let { actual ->
            Note(if (muted) R.drawable.ic_mic_off else R.drawable.ic_mic,
                stringResource(R.string.audio_actual_input, actual.name))
        }
        if (call.room == null && actualOutput != null && selectedOutput?.id != actualOutput.id) {
            Note(R.drawable.ic_speaker, stringResource(R.string.audio_actual_output, actualOutput.outputLabel()))
        }
        if (audio.fellBack) Notice(stringResource(when {
            audio.inputDisconnected && audio.outputDisconnected -> R.string.audio_device_fallback
            audio.inputDisconnected -> R.string.audio_input_fallback
            else -> R.string.audio_output_fallback
        }))
        if (call.systemMuted) Note(R.drawable.ic_mic_off, stringResource(R.string.mic_muted_system),
            color = LocalChirpTones.current.amber.ink)
        if (call.routeChanging) ActivityTrack()

        if (call.room == null || !idle) {
            MicrophoneTestCard(
                audio, canStart = canSelect && !audio.cleanupFailed,
                pendingPreset = selection != audio.preset, denied = testPermission,
                startTest = startTest, stopTest = stopTest,
            )
        }

        SectionHeading(stringResource(R.string.audio_section_playback))
        AudioSettingsGroup {
            SettingSwitchRow(
                stringResource(R.string.membership_sounds), membershipSounds,
                setMembershipSounds, supporting = stringResource(R.string.membership_sounds_help),
                tone = ChirpTone.Amber, gull = GullPose.Chime,
            )
            Detail(stringResource(R.string.independent_alerts), Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp))
        }

        val processingInset = if (pending || call.held && !audio.unconfirmed) 12.dp else 0.dp
        SettingsCard(modifier = Modifier.bringIntoViewRequester(processing).padding(bottom = processingInset)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(stringResource(R.string.audio_section_processing), style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold)
                    Detail(stringResource(R.string.audio_presets))
                }
                GullIllustration(GullPose.Mixer, size = 44.dp)
            }
            val palette = LocalChirpPalette.current
            val canChoose = idle && !audio.changingPreset
            Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                AudioPreset.entries.forEach { preset ->
                    val selected = selection == preset
                    val fill by animateColorAsState(
                        if (selected && canChoose) colors.primaryContainer.copy(alpha = .72f) else colors.surfaceContainer,
                        animationSpec = tween(160),
                        label = "Preset card fill",
                    )
                    val border = when {
                        selected && canChoose -> BorderStroke(1.5.dp, colors.primary)
                        selected -> BorderStroke(1.dp, colors.outlineVariant)
                        palette.highContrast -> BorderStroke(1.dp, colors.outlineVariant)
                        else -> null
                    }
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = fill,
                        contentColor = if (selected && canChoose) colors.onPrimaryContainer else colors.onSurface,
                        border = border,
                    ) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .heightIn(min = 56.dp)
                                .selectable(
                                    selected = selected,
                                    enabled = canChoose,
                                    role = Role.RadioButton,
                                    onClick = {
                                        view.chirpHaptic()
                                        if (selection != preset && audio.error == "AUDIO_PRESET_FAILED") choosingAgain = true
                                        selection = preset
                                    },
                                )
                                .padding(horizontal = 12.dp, vertical = 9.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            if (audio.changingPreset && selected) {
                                CircularProgressIndicator(Modifier.padding(top = 2.dp).size(22.dp), strokeWidth = 3.dp,
                                    trackColor = colors.primary.copy(alpha = .20f))
                            } else RadioButton(selected, onClick = null, enabled = canChoose, modifier = Modifier.padding(top = 2.dp))
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Text(stringResource(preset.label()), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.SemiBold)
                                    when {
                                        pending && selected -> StatusPill(stringResource(R.string.preset_pending), ChirpTone.Blue)
                                        audio.changingPreset && selected -> StatusPill(stringResource(R.string.preset_switching), ChirpTone.Blue)
                                        !audio.changingPreset && preset == audio.preset -> when {
                                            audio.unconfirmed -> StatusPill(stringResource(R.string.preset_checking), ChirpTone.Amber)
                                            audio.applied && !muted -> StatusPill(stringResource(R.string.preset_active), ChirpTone.Mint)
                                            !pending && !muted && (call.live && call.wantsMic || audio.test == MicrophoneTestPhase.Starting) ->
                                                StatusPill(stringResource(R.string.preset_starting), ChirpTone.Blue)
                                            else -> StatusPill(stringResource(R.string.preset_saved), ChirpTone.Neutral)
                                        }
                                    }
                                }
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
            val switching = audio.changingPreset || (audio.reading.processing && !audio.applied &&
                !audio.unconfirmed && !presetError && audio.reading.preset != audio.preset)
            // A manual switch already has an inline spinner on the target preset.
            if (switching && !audio.changingPreset) {
                ActivityTrack()
                Text(stringResource(R.string.preset_changing),
                    color = colors.primary, style = MaterialTheme.typography.labelLarge)
            }
            if (presetError && !choosingAgain) {
                if (audio.error == "AUDIO_PRESET_FAILED") {
                    val kept = stringResource(audio.preset.statusLabel())
                    Notice(if (retrySelection) stringResource(R.string.audio_retry_target, stringResource(selection.statusLabel()), kept)
                        else stringResource(R.string.audio_kept, kept), isError = true)
                } else ErrorNote(requireNotNull(audio.error))
            }
            if (!switching && !pending && !presetError && !audio.applied && !audio.unconfirmed && !call.wantsMic) Surface(
                shape = RoundedCornerShape(12.dp), color = colors.primaryContainer.copy(alpha = .65f),
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Glyph(R.drawable.ic_tune, Modifier.size(18.dp), tint = colors.primary)
                    Text(
                        stringResource(when {
                            audio.test == MicrophoneTestPhase.Starting -> R.string.preset_for_test
                            call.room != null -> R.string.preset_selected_muted
                            else -> R.string.preset_selected
                        }, stringResource(audio.preset.statusLabel())),
                        style = MaterialTheme.typography.labelLarge,
                        color = colors.onPrimaryContainer,
                    )
                }
            }
            if (audio.unconfirmed && !switching && !pending) {
                // The preset row already identifies the uncertain setting. Keep the
                // next step and retry action together instead of repeating its status.
                Notice(stringResource(if (call.held) R.string.retry_preset_while_paused else R.string.preset_unconfirmed_help))
                if (selection == audio.preset && idle) ChirpSoftButton(
                    retryPreset,
                    enabled = canApplyPreset,
                ) {
                    Text(stringResource(R.string.retry_preset))
                }
            }
        }
        var revealOnEnable by remember { mutableStateOf(false) }
        SettingsCard(
            title = stringResource(R.string.voice_activation),
            modifier = Modifier.bringIntoViewRequester(activationCard),
        ) {
            SettingsToggle(stringResource(R.string.voice_activation_enable), audio.activation, enabled = !audio.changingPreset) {
                view.chirpHaptic(confirm = true)
                revealOnEnable = it
                configure(enabled = it)
            }
            if (audio.activation) {
                // Reveal the new controls on a tap, without jumping down when restoring a saved setting.
                if (revealOnEnable) LaunchedEffect(Unit) {
                    withFrameNanos { }
                    activationCard.bringIntoView()
                    revealOnEnable = false
                }
                VoiceActivationMeter(
                    audio = audio,
                    muted = muted,
                    onThresholdChange = { configure(threshold = it) },
                )
                SettingsDescription(stringResource(R.string.audio_threshold_help))
                SettingsDescription(stringResource(if (call.room == null && !idle) R.string.test_no_transmission else R.string.audio_wait_capture))
            } else SettingsDescription(stringResource(R.string.voice_manual))
        }
    }
}

@Composable
private fun ResumeListening(resuming: Boolean, resume: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    Surface(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), shape = MaterialTheme.shapes.large,
        color = if (resuming) colors.primaryContainer else tones.amber.container) {
        Row(Modifier.padding(start = 14.dp, end = 10.dp, top = 10.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(if (resuming) R.string.resuming_audio else R.string.held_call),
                    color = if (resuming) colors.onPrimaryContainer else tones.amber.ink,
                    style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Text(stringResource(R.string.manual_resume_hint), style = MaterialTheme.typography.bodySmall,
                    color = if (resuming) colors.onPrimaryContainer else tones.amber.ink)
            }
            if (resuming) CircularProgressIndicator(Modifier.padding(horizontal = 12.dp).size(24.dp),
                strokeWidth = 3.dp, color = colors.onPrimaryContainer, trackColor = colors.onPrimaryContainer.copy(alpha = .24f))
            else Button(resume, Modifier.heightIn(min = 48.dp), shape = MaterialTheme.shapes.medium,
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                Glyph(R.drawable.ic_headphones, Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(stringResource(R.string.audio_resume_call))
            }
        }
    }
}

@Composable
private fun PendingPreset(selection: AudioPreset, canApply: Boolean, inCall: Boolean, interrupted: Boolean, retry: Boolean,
                          cancel: () -> Unit, apply: () -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, shadowElevation = 5.dp,
        shape = RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp), border = LocalChirpPalette.current.cardBorder) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(if (retry) R.string.preset_retry_name else R.string.preset_pending_name,
                stringResource(selection.statusLabel())),
                style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
            if (!canApply || inCall) {
                Text(stringResource(when {
                    !canApply -> R.string.preset_wait
                    interrupted -> R.string.preset_while_held
                    else -> R.string.audio_switch_help
                }),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                TextButton(cancel, Modifier.weight(1f).heightIn(min = 48.dp)) { Text(stringResource(R.string.cancel)) }
                val colors = MaterialTheme.colorScheme
                Button(apply, Modifier.weight(1.5f).heightIn(min = 48.dp), enabled = canApply, shape = RoundedCornerShape(14.dp),
                    border = if (interrupted && canApply) BorderStroke(1.dp, colors.primary.copy(alpha = .64f)) else null,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (interrupted) LocalChirpTones.current.blue.container else colors.primary,
                        contentColor = if (interrupted) LocalChirpTones.current.blue.ink else colors.onPrimary,
                        disabledContentColor = colors.onSurfaceVariant.copy(alpha = .78f))) {
                    Text(stringResource(if (retry) R.string.retry_preset else R.string.apply_preset))
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
private fun MicrophoneTestCard(
    audio: AudioState, canStart: Boolean, pendingPreset: Boolean, denied: Boolean,
    startTest: () -> Unit, stopTest: (Boolean) -> Unit,
) {
    val phase = audio.test
    val idle = phase == MicrophoneTestPhase.Idle
    val measuring = phase == MicrophoneTestPhase.Measuring
    val playing = phase == MicrophoneTestPhase.Playing
    val title = when (phase) {
        MicrophoneTestPhase.Idle -> R.string.microphone_test
        MicrophoneTestPhase.Starting -> R.string.microphone_test_starting
        MicrophoneTestPhase.Measuring -> R.string.microphone_test_measuring
        MicrophoneTestPhase.PreparingPlayback -> R.string.microphone_test_preparing_playback
        MicrophoneTestPhase.Playing -> R.string.microphone_test_playing
        MicrophoneTestPhase.Stopping -> R.string.microphone_test_stopping
    }
    val guidance = when {
        idle && pendingPreset -> R.string.test_apply_first
        denied -> R.string.microphone_test_discard
        idle -> R.string.microphone_test_guide
        measuring -> R.string.microphone_test_detail
        else -> R.string.microphone_test_discard
    }
    // Scroll to both actions once on phase changes, never on meter or timer updates.
    val actions = remember { BringIntoViewRequester() }
    LaunchedEffect(phase) {
        if (!idle && phase != MicrophoneTestPhase.Stopping) {
            withFrameNanos { }
            actions.bringIntoView()
        }
    }
    SettingsCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (idle) GullIllustration(GullPose.Music, size = 54.dp)
            else SettingIcon(if (playing) R.drawable.ic_headphones else R.drawable.ic_waveform,
                tone = if (measuring) ChirpTone.Mint else ChirpTone.Blue)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(title), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold)
                    if (measuring) {
                        val remaining = ((1f - audio.progress.coerceIn(0f, 1f)) * MIC_TEST_DURATION_MS).roundToLong()
                        StatusPill(stringResource(R.string.test_remaining, clockDuration((remaining + 999) / 1000)),
                            ChirpTone.Blue, maxLines = 1)
                    }
                }
                Text(stringResource(guidance), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (idle) {
            if (denied) Notice(stringResource(R.string.test_needs_permission), icon = R.drawable.ic_mic_off)
            WideButton(stringResource(if (denied) R.string.mic_authorize_and_test else R.string.microphone_test_start),
                R.drawable.ic_mic,
                enabled = canStart && !pendingPreset, click = startTest)
            if (denied) {
                Detail(stringResource(R.string.no_permission_prompt))
                MicrophoneSettingsButton()
            }
            return@SettingsCard
        }
        if (phase == MicrophoneTestPhase.Stopping) {
            ActivityTrack()
            return@SettingsCard
        }
        if (measuring) {
            val label = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum")
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(if (audio.reading.processing) stringResource(R.string.voice_input_level, audio.reading.db.toInt())
                    else stringResource(R.string.audio_wait_input), Modifier.weight(1f), style = label)
            }
            LinearProgressIndicator(progress = { audio.reading.level }, modifier = Modifier.fillMaxWidth()
                .height(10.dp).clip(CircleShape), gapSize = 0.dp, drawStopIndicator = {})
        } else if (playing) {
            LinearProgressIndicator(progress = { audio.progress }, modifier = Modifier.fillMaxWidth().clip(CircleShape))
        }
        FlowRow(Modifier.fillMaxWidth().bringIntoViewRequester(actions),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val button = Modifier.weight(1f).widthIn(min = 132.dp).heightIn(min = 48.dp)
            val padding = PaddingValues(horizontal = 12.dp, vertical = 10.dp)
            val shape = RoundedCornerShape(14.dp)
            ChirpSoftButton({ stopTest(false) }, button, contentPadding = padding) {
                Text(stringResource(when (phase) {
                    MicrophoneTestPhase.PreparingPlayback -> R.string.microphone_cancel_playback
                    MicrophoneTestPhase.Playing -> R.string.microphone_stop_playback
                    else -> R.string.microphone_test_stop
                }), textAlign = TextAlign.Center)
            }
            if (measuring) Button({ stopTest(true) }, button, enabled = audio.progress < 1f,
                shape = shape, contentPadding = padding) {
                Glyph(R.drawable.ic_headphones, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(stringResource(R.string.microphone_test_listen), textAlign = TextAlign.Center)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun VoiceActivationMeter(
    audio: AudioState,
    muted: Boolean,
    onThresholdChange: (Float) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    // This meter shares the slider's -80 to -10 dB scale. The recording meter still shows the full range.
    fun fraction(db: Float) = if (db.isFinite()) ((db + 80f) / 70f).coerceIn(0f, 1f) else 0f
    val animatedLevel by animateFloatAsState(
        targetValue = if (muted || !audio.reading.processing) 0f else fraction(audio.reading.db),
        animationSpec = spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = Spring.StiffnessMedium),
        label = "Voice level",
    )
    val thresholdFraction = fraction(audio.threshold)
    val gateOpen = !muted && audio.reading.processing && audio.reading.open
    val tones = LocalChirpTones.current
    val palette = LocalChirpPalette.current
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = colors.surfaceContainer,
        border = if (palette.highContrast) BorderStroke(1.dp, colors.outlineVariant) else null,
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
                StatusPill(
                    text = stringResource(when {
                        muted -> R.string.microphone_off
                        !audio.reading.processing -> R.string.audio_wait_input
                        audio.reading.open -> R.string.audio_activation_open
                        audio.reading.db > -80f -> R.string.audio_activation_low
                        else -> R.string.audio_activation_wait
                    }),
                    tone = if (gateOpen) ChirpTone.Mint else ChirpTone.Neutral,
                )
            }
            val trackFill = colors.surfaceContainerHighest
            val activeFill = if (gateOpen) tones.mint.ink else colors.onSurfaceVariant
            val markerColor = colors.onSurface
            Canvas(Modifier.fillMaxWidth().padding(horizontal = 11.dp).height(18.dp).clip(CircleShape)) {
                val radius = CornerRadius(size.height * .5f)
                drawRoundRect(trackFill, cornerRadius = radius)
                if (animatedLevel > 0.005f) {
                    drawRoundRect(
                        color = activeFill,
                        size = Size((size.width * animatedLevel).coerceAtLeast(size.height * .5f), size.height),
                        cornerRadius = radius,
                    )
                }
                val x = (size.width * thresholdFraction).coerceIn(3.dp.toPx(), size.width - 3.dp.toPx())
                drawLine(colors.surface, Offset(x, 0f), Offset(x, size.height), strokeWidth = 6.dp.toPx())
                drawLine(
                    color = markerColor,
                    start = Offset(x, 2.dp.toPx()),
                    end = Offset(x, size.height - 2.dp.toPx()),
                    strokeWidth = 3.dp.toPx(),
                )
            }
            Text(
                when {
                    muted -> stringResource(R.string.mic_muted_hint)
                    !audio.reading.processing -> stringResource(R.string.voice_no_input)
                    else -> stringResource(R.string.voice_input_level, audio.reading.db.toInt())
                },
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = colors.onSurfaceVariant,
            )
            val threshold = rememberSliderState(value = audio.threshold, steps = 69, trackRange = -80f..-10f)
            threshold.value = audio.threshold
            val label = stringResource(R.string.voice_threshold, audio.threshold.toInt())
            ChirpSlider(
                state = threshold,
                onValueChange = onThresholdChange,
                enabled = !audio.changingPreset,
                modifier = Modifier.semantics { contentDescription = label },
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                SettingsDescription(stringResource(R.string.more_sensitive))
                SettingsDescription(stringResource(R.string.more_quiet))
            }
        }
    }
}

internal fun AudioPreset.label() = when (this) {
    AudioPreset.RNNoise -> R.string.preset_rnnoise
    AudioPreset.WebRTC -> R.string.preset_webrtc
    AudioPreset.EchoOnly -> R.string.preset_echo
}

private fun AudioPreset.statusLabel() = if (this == AudioPreset.RNNoise) R.string.preset_rnnoise_short else label()

private fun AudioPreset.description() = when (this) {
    AudioPreset.RNNoise -> R.string.preset_desc_rnnoise
    AudioPreset.WebRTC -> R.string.preset_desc_webrtc
    AudioPreset.EchoOnly -> R.string.preset_desc_echo
}

@Composable
internal fun AudioDevice.outputLabel() = when (type) {
    android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> stringResource(R.string.audio_earpiece)
    android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> stringResource(R.string.audio_speaker)
    android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO, android.media.AudioDeviceInfo.TYPE_BLE_HEADSET ->
        name.ifBlank { stringResource(R.string.audio_bluetooth) }
    android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, android.media.AudioDeviceInfo.TYPE_WIRED_HEADPHONES ->
        name.ifBlank { stringResource(R.string.audio_wired) }
    else -> name.ifBlank { stringResource(R.string.audio_external) }
}

@Composable
internal fun CallState.outputName(observed: AudioDevice?): String? =
    reportedEndpoint(observed)?.outputLabel() ?: observed?.takeIf { chatVisible && !held }?.outputLabel()

@Composable
internal fun CallEndpointCompat.outputLabel() = when (type) {
    CallEndpointCompat.TYPE_EARPIECE -> stringResource(R.string.audio_earpiece)
    CallEndpointCompat.TYPE_SPEAKER -> stringResource(R.string.audio_speaker)
    CallEndpointCompat.TYPE_BLUETOOTH -> name.toString().ifBlank { stringResource(R.string.audio_bluetooth) }
    CallEndpointCompat.TYPE_WIRED_HEADSET -> name.toString().ifBlank { stringResource(R.string.audio_wired) }
    else -> name.toString().ifBlank { stringResource(R.string.audio_external) }
}
