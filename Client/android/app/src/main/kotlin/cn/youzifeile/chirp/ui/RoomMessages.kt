@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.text.format.DateFormat
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import java.util.Date
import kotlin.math.abs
import kotlinx.coroutines.*

@Composable
internal fun ChatPanel(
    state: MainState, call: CallState, model: MainViewModel, documents: RoomDocumentActions,
    obscured: Boolean, snackbars: SnackbarHostState?, inspect: (MessageScope, Boolean) -> Unit,
) {
    LogScreen(LogEvent.roomChat)
    val controller = model.calls
    val entry = call.entryID ?: return
    val chat = call.chat
    val draftBytes = remember(chat.draft) { chat.draft.utf8Length(MAX_CHAT_TEXT) }
    val audience = call.audience
    var attach by remember(entry, audience) { mutableStateOf(false) }
    var transfers by remember(entry) { mutableStateOf(false) }
    var preview by remember(entry) { mutableStateOf<AttachmentInfo?>(null) }
    var warning by remember(entry, audience) { mutableStateOf<Pair<RoomAudience, String>?>(null) }
    val exporting = call.exporting
    val focus = LocalFocusManager.current
    val view = LocalView.current
    var editing by remember(entry) { mutableStateOf(false) }
    val keyboardVisible = editing && WindowInsets.isImeVisible
    fun pick(photo: Boolean) {
        attach = false
        focus.clearFocus()
        documents.pick(photo)
    }
    val save = documents.save
    val open: (AttachmentInfo) -> Unit = { preview = it }
    val targets = call.recipients
    var composing by remember(entry) { mutableStateOf(false) }
    var visible by remember { mutableStateOf(false) }
    LifecycleResumeEffect(key1 = call.entryID) {
        visible = true
        onPauseOrDispose { visible = false }
    }
    val pending = call.selecting?.takeIf { call.selectedFiles.isNotEmpty() }
    val upload = call.files.upload
    val transcript = key(entry) { rememberLazyListState() }
    val uploadMessage = remember(chat.messages, upload?.info) {
        upload?.let { file -> chat.messages.lastOrNull { it.attachment == file.info }?.id }
    }
    val uploadVisible by remember(transcript, uploadMessage) { derivedStateOf {
        if (uploadMessage == null) return@derivedStateOf false
        val layout = transcript.layoutInfo
        layout.visibleItemsInfo.any {
            it.key == uploadMessage && it.offset >= layout.viewportStartOffset &&
                it.offset + it.size <= layout.viewportEndOffset
        }
    } }
    var cancelUpload by remember(entry, upload?.info, call.cacheRevision) { mutableStateOf(false) }
    val blocked = !state.canUseChat(call, obscured) || preview != null || transfers ||
        (call.selecting != null && call.selectedFiles.isEmpty()) || call.exportTarget != null
    val covered = blocked || attach || warning != null || cancelUpload
    val canSend = call.canSendChat && visible && !covered && !composing
    fun send() {
        if (!canSend || audience == null) return
        view.chirpHaptic()
        if (chat.draftFor == audience) controller.sendDraft(entry, audience, chat.draft)
        else warning = audience to chat.draft
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val compact = maxHeight < 240.dp
        // While typing the newest message can push most of an attachment above the viewport.
        // Give the stop action one stable home next to its filename until the keyboard closes.
        val pinStop = !compact && keyboardVisible && !exporting && pending == null &&
            upload?.phase == TransferPhase.Sending && upload.isUpload
        Scaffold(contentWindowInsets = WindowInsets(0), bottomBar = {
            Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surface)) {
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                // Include feedback in the measured composer. An overlay could hide
                // the newest bubble while the transcript still marks it as read.
                if (snackbars != null) {
                    SnackbarHost(snackbars, Modifier.align(Alignment.CenterHorizontally)) { data ->
                        Snackbar(data, shape = RoundedCornerShape(16.dp))
                    }
                }
                if (call.dataReady && (!compact || !WindowInsets.isImeVisible)) {
                    TransferPolicyNotice(call.files, Modifier.padding(horizontal = 18.dp, vertical = 4.dp))
                }
                if (!compact && exporting) {
                    TransferActivity(call.exportingName, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                } else if (!compact && pending == null && call.files.preparing && !transfers) {
                    TransferActivity(call.files.preparation?.name, Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
                        preparation = call.files.preparation) { controller.cancelPreparation(call.files) }
                } else if (!compact && (pending != null || upload != null)) {
                    val status = when {
                        pending != null && !call.canSendFile -> stringResource(R.string.file_queued, call.selectedFiles.size)
                        pending != null -> stringResource(R.string.file_reading)
                        upload == null -> stringResource(R.string.preparing_file)
                        upload.phase == TransferPhase.Sending -> {
                            val label = upload.label(call.files.policy == AttachmentPolicy.Paused)
                            "$label · ${upload.progress}%"
                        }
                        else -> upload.label(call.files.policy == AttachmentPolicy.Paused)
                    }
                    if (pending != null) {
                        key(pending.id, call.selectedFiles.first()) {
                            QueuedFile(call, status, visible && !obscured && pending.entry == entry &&
                                pending.audience == audience && call.canQueueTransfer) {
                                controller.discardSelection(pending.id)
                            }
                        }
                    } else if (upload != null && (keyboardVisible || !uploadVisible)) {
                        val show = stringResource(R.string.transfers)
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Row(Modifier.weight(1f).clickable(enabled = visible && !covered, role = Role.Button,
                                onClickLabel = show) { focus.clearFocus(); transfers = true }
                                .heightIn(min = 48.dp).padding(start = 16.dp, end = if (pinStop) 4.dp else 16.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(upload.info.displayName, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                                    style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurface)
                                Text(status, style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                                    color = MaterialTheme.colorScheme.primary)
                                Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.primary)
                            }
                            if (pinStop) IconButton({ cancelUpload = true }, enabled = visible && !covered,
                                modifier = Modifier.padding(end = 6.dp)) {
                                Glyph(R.drawable.ic_stop, Modifier.size(22.dp), label = stringResource(R.string.stop_upload),
                                    tint = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                }
                val warningText = when {
                    chat.rejected -> R.string.message_too_long
                    chat.draft.any(Char::unsupportedInChat) -> R.string.invalid_chat_text
                    chat.draft.isNotEmpty() && call.dataReady && targets?.isEmpty() == true -> R.string.draft_solo
                    chat.draft.isNotEmpty() && call.dataReady && targets != null && chat.draftFor != audience ->
                        R.string.chat_check_scope
                    !call.switchingKeys && (!call.dataReady || targets == null) ->
                        if (pending != null) R.string.chat_draft_waiting else R.string.chat_waiting
                    call.maintenance -> R.string.pause_new_files
                    else -> null
                }
                if (warningText == R.string.chat_check_scope) {
                    Row(
                        Modifier.fillMaxWidth().clickable(enabled = canSend, role = Role.Button) {
                            if (audience != null) warning = audience to chat.draft
                        }
                            .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Glyph(R.drawable.ic_group_outlined, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
                        Text(stringResource(warningText), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                        Text(stringResource(R.string.check_receivers), style = MaterialTheme.typography.labelLarge,
                            color = MaterialTheme.colorScheme.primary)
                        Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                } else if (warningText == R.string.invalid_chat_text) {
                    InvalidDraftHint(chat.draft, enabled = visible && !covered && !composing) { cleaned ->
                        if (controller.state.value.chat.draft == chat.draft) controller.edit(entry, cleaned)
                    }
                } else if (warningText != null) {
                    Detail(stringResource(warningText), Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
                        error = warningText == R.string.message_too_long)
                } else if (!compact && draftBytes > 3500) {
                    Text(stringResource(R.string.chat_bytes, draftBytes * 100 / MAX_CHAT_TEXT),
                        Modifier.align(Alignment.End).padding(end = 16.dp), style = MaterialTheme.typography.labelMedium,
                        color = LocalChirpTones.current.amber.ink)
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = if (compact) 2.dp else 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    val canAttach = call.canSelectFile && visible && !covered
                    IconButton({ attach = true }, enabled = canAttach) {
                        Box(Modifier.size(38.dp).background(MaterialTheme.colorScheme.surfaceContainer, CircleShape),
                            contentAlignment = Alignment.Center) {
                            Glyph(R.drawable.ic_attach, Modifier.size(22.dp), label = stringResource(R.string.attach),
                                tint = if (canAttach) MaterialTheme.colorScheme.primary else LocalContentColor.current)
                        }
                    }
                    if (call.files.items.isNotEmpty() || call.files.preparing) {
                        TextButton(
                            onClick = { transfers = true },
                            enabled = visible && !covered,
                            modifier = Modifier.heightIn(min = 48.dp),
                            contentPadding = PaddingValues(horizontal = 8.dp),
                        ) {
                            BadgedBox(badge = {
                                if (call.files.items.values.any { it.unpublished || it.phase == TransferPhase.Retryable }) Badge()
                            }) {
                                Glyph(R.drawable.ic_transfer, Modifier.size(19.dp), label = stringResource(R.string.transfers))
                            }
                            Spacer(Modifier.width(6.dp))
                            Text(stringResource(R.string.transfer_button), Modifier.clearAndSetSemantics {}, maxLines = 1)
                        }
                    }
                    ChatEditor(entry, chat, Modifier.weight(1f).onFocusChanged { editing = it.isFocused },
                        { controller.edit(entry, it) }, compact, { composing = it }, ::send)
                    FilledIconButton(
                        onClick = ::send,
                        enabled = canSend,
                        modifier = Modifier.size(48.dp),
                        shape = CircleShape,
                    ) {
                        Glyph(R.drawable.ic_send, Modifier.size(20.dp), label = stringResource(R.string.send))
                    }
                }
            }
        }) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) {
                // Observe taps on the transcript without taking gestures away from selection or scrolling.
                Box(Modifier.weight(1f)
                    .pointerInput(editing) {
                        if (editing) awaitEachGesture {
                            awaitFirstDown(requireUnconsumed = false)
                            if (waitForUpOrCancellation() != null) focus.clearFocus()
                        }
                    }
                    .pointerInput(keyboardVisible) {
                        if (keyboardVisible) observeKeyboardPull { focus.clearFocus() }
                    }) {
                    if (chat.messages.isEmpty() && exporting) {
                        EmptyChat(R.string.saving_copy, R.string.save_copy_privacy, GullPose.Folder)
                    } else if (chat.messages.isEmpty() && call.files.preparing) {
                        if (!transfers) EmptyChat(R.string.preparing_upload, R.string.prepare_auto_send, GullPose.Folder)
                    } else if (chat.messages.isEmpty() && pending != null) {
                        EmptyChat(if (call.canSendFile) R.string.file_reading else R.string.attachment_queued,
                            R.string.ephemeral, GullPose.Folder)
                    } else if (chat.messages.isEmpty() && targets?.isEmpty() == true && call.dataReady) {
                        EmptyChat(R.string.first_message, R.string.solo_message_hint, GullPose.Mail)
                    } else MessageTranscript(entry, chat, visible && !covered, controller::markRead, transcript) { message, continuation, lastInGroup ->
                        MessageBubble(message, continuation, lastInGroup, state, call, controller, open, save,
                            !composing && !covered, pinStop && message.id == uploadMessage) {
                            inspect(message.scope, false)
                        }
                    }
                }
            }
        }
    }
    if (cancelUpload && upload != null) {
        if (upload.isUpload && upload.phase == TransferPhase.Sending) {
            CancelUploadDecision(upload, controller) { cancelUpload = false }
        } else SideEffect { cancelUpload = false }
    }
    warning?.let { (to, draft) ->
        val stale = call.audience != to || chat.draft != draft
        val alone = !stale && targets?.isEmpty() == true
        Decision(stringResource(if (alone) R.string.confirm_solo_message else R.string.review_recipients),
            stringResource(if (alone) R.string.send_to_self else R.string.send), { warning = null }, {
            warning = null
            controller.sendDraft(entry, to, draft, reviewed = true)
        }, enabled = visible && !blocked && !composing && call.canSendChat && !stale,
            dismissLabel = stringResource(if (stale) R.string.back_to_draft else R.string.cancel),
            icon = if (alone) R.drawable.ic_account else R.drawable.ic_group, compactHeader = true) {
            if (alone) Text(stringResource(R.string.chat_solo_visibility))
            else Note(R.drawable.ic_notice, stringResource(if (stale) R.string.review_scope_stale else R.string.review_scope_notice),
                color = if (stale) MaterialTheme.colorScheme.error else LocalChirpTones.current.amber.ink)
            Surface(Modifier.fillMaxWidth(), color = if (LocalChirpPalette.current.dark)
                MaterialTheme.colorScheme.surfaceContainerHighest else MaterialTheme.colorScheme.surfaceContainer,
                shape = MaterialTheme.shapes.medium) {
                SensitiveSelection { Text(draft, Modifier.padding(14.dp), style = MaterialTheme.typography.bodyLarge) }
            }
            if (!alone) AudienceList(call)
        }
    }
    if (attach) ReadOnlyDialog(
        stringResource(if (targets?.isEmpty() == true) R.string.no_attachment_audience else R.string.attach),
        { attach = false }, R.drawable.ic_attach, gull = GullPose.Folder,
    ) {
        if (targets?.isEmpty() == true) {
            Text(stringResource(R.string.attachment_needs_member), Modifier.fillMaxWidth(), textAlign = TextAlign.Center,
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            val canPick = visible && !blocked && call.canSelectFile && !targets.isNullOrEmpty()
            Note(R.drawable.ic_info, stringResource(R.string.attach_will_send))
            SettingRow(R.drawable.ic_image, stringResource(R.string.pick_photos), onClick = { pick(true) }, enabled = canPick, tone = ChirpTone.Mint)
            SettingsDivider()
            SettingRow(R.drawable.ic_attach, stringResource(R.string.choose_file), onClick = { pick(false) }, enabled = canPick, tone = ChirpTone.Blue)
        }
    }
    if (transfers) TransferList(call, controller, { transfers = false }, open, save, inspect)
    preview?.let { info ->
        val row = call.files.items[info.id]
        if (row?.cached == true && row.info == info) key(call.cacheRevision, info.id) {
            ImageViewer(row, call, controller, { preview = null }, save)
        } else LaunchedEffect(info) { preview = null }
    }
}

/** A tall IME can need more travel than the visible history. Empty chats have no nested scroll at all. */
private suspend fun PointerInputScope.observeKeyboardPull(dismiss: () -> Unit) {
    awaitEachGesture {
        // Observe the release without taking events from the list, selection or attachments.
        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        if (down.type != PointerType.Touch) return@awaitEachGesture
        val slop = viewConfiguration.touchSlop
        val distance = minOf(96.dp.toPx(), size.height * .5f).coerceAtLeast(slop * 3)
        var dragging = false
        while (true) {
            val point = awaitPointerEvent(PointerEventPass.Initial).changes.singleOrNull() ?: break
            if (point.id != down.id) break
            if (!dragging && point.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis) break
            val delta = point.position - down.position
            if (delta.getDistance() > slop) dragging = true
            if (!point.pressed) {
                if (delta.y >= distance && delta.y > abs(delta.x)) dismiss()
                break
            }
        }
    }
}

@Composable
private fun QueuedFile(call: CallState, status: String, mayReadName: Boolean, cancel: () -> Unit) {
    val resolver = LocalContext.current.contentResolver
    val uri = call.selectedFiles.first()
    var firstName by remember(uri) { mutableStateOf<String?>(null) }
    val reading = call.canSendFile
    if (mayReadName && !reading) LaunchedEffect(resolver, uri) {
        firstName = try {
            resolver.queuedAttachmentName(uri)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // A missing label must not cancel a picked batch. The normal review runs before sending.
            null
        }
    }
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 2.dp, bottom = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        val colors = MaterialTheme.colorScheme
        if (reading) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp,
            trackColor = colors.primary.copy(alpha = .2f))
        else Glyph(R.drawable.ic_clock, Modifier.size(18.dp), tint = colors.primary)
        Column(Modifier.weight(1f)) {
            firstName?.let { name ->
                Text(name, style = MaterialTheme.typography.labelLarge, color = colors.onSurface,
                    maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            }
            Text(status, style = MaterialTheme.typography.labelMedium, color = colors.primary)
        }
        TextButton(cancel) { Text(stringResource(if (reading) R.string.cancel_preparing else R.string.cancel_file_queue)) }
    }
}

@Composable
internal fun AudienceList(call: CallState) {
    val recipients = call.recipients
    if (recipients == null) {
        Text(stringResource(R.string.paused_for_keys))
        return
    }
    if (recipients.isEmpty()) {
        Text(stringResource(R.string.chat_solo_visibility))
        return
    }
    Text(pluralStringResource(R.plurals.send_to_devices, recipients.size, recipients.size), style = MaterialTheme.typography.titleSmall)
    RecipientDetails(recipients)
}

@Composable
internal fun InvalidDraftHint(draft: String, enabled: Boolean, edit: (String) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Detail(stringResource(R.string.invalid_chat_text), Modifier.weight(1f), error = true)
        TextButton({ edit(draft.filterNot(Char::unsupportedInChat)) }, enabled = enabled) {
            Text(stringResource(R.string.remove_chat_characters))
        }
    }
}

@Composable
internal fun ChatEditor(
    entry: String, chat: ChatState, modifier: Modifier, edit: (String) -> Unit,
    compact: Boolean = false, composition: (Boolean) -> Unit = {}, send: () -> Unit,
) {
    // Keep IME selection and composing spans through permit changes; never save content to instance state.
    var editor by remember(entry) { mutableStateOf(TextFieldValue(chat.draft, TextRange(chat.draft.length))) }
    val field = if (editor.text == chat.draft) editor else TextFieldValue(chat.draft, TextRange(chat.draft.length))
    SideEffect {
        if (editor != field) editor = field
        composition(field.composition != null)
    }
    val invalid = chat.draft.any(Char::unsupportedInChat)
    val colors = MaterialTheme.colorScheme
    // Only mark the unsupported code units on screen. The draft, selection, and IME offsets stay intact.
    val marks = remember(invalid, colors) {
        if (!invalid) VisualTransformation.None else VisualTransformation { input ->
            val mark = SpanStyle(color = colors.error, background = colors.errorContainer, fontWeight = FontWeight.Bold)
            val shown = buildAnnotatedString {
                input.text.forEach { char ->
                    if (char.unsupportedInChat()) withStyle(mark) { append('×') } else append(char)
                }
            }
            TransformedText(shown, OffsetMapping.Identity)
        }
    }
    OutlinedTextField(field, { next ->
        if (next.text != field.text) edit(next.text)
        if (next.text.utf8Length(MAX_CHAT_TEXT) >= 0) {
            editor = next
            composition(next.composition != null)
        }
    }, modifier.onPreviewKeyEvent { event ->
        // Return can commit an IME candidate or insert a newline. Sending requires an explicit shortcut.
        val enter = event.key == Key.Enter || event.key == Key.NumPadEnter
        val shortcut = (event.isCtrlPressed || event.isMetaPressed) && !event.isShiftPressed && !event.isAltPressed
        val softKey = event.nativeKeyEvent.flags and android.view.KeyEvent.FLAG_SOFT_KEYBOARD != 0
        if (!enter || !shortcut || softKey) false
        else {
            // Letting a shortcut reach the text field would commit the literal
            // composing text and insert a newline before the IME supplies its candidate.
            if (field.composition == null && event.type == KeyEventType.KeyDown &&
                event.nativeKeyEvent.repeatCount == 0) send()
            true
        }
    }, maxLines = when {
        compact -> 1
        compactWindowHeight() -> 2
        WindowInsets.isImeVisible -> 3
        else -> 5
    },
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
        shape = RoundedCornerShape(24.dp),
        colors = chirpInputColors(onCard = false).copy(unfocusedIndicatorColor =
            if (LocalChirpPalette.current.highContrast) colors.outline else colors.outlineVariant),
        visualTransformation = marks,
        placeholder = { Text(stringResource(R.string.write_message), maxLines = 1) },
        isError = chat.rejected || invalid)
}

private class TranscriptPosition(var lastId: String) {
    var followPending = false
}

@Composable
private fun EmptyChat(title: Int, detail: Int, pose: GullPose) {
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (maxHeight < 216.dp) Text(stringResource(title), style = MaterialTheme.typography.titleSmall)
        else EmptyState(stringResource(title), stringResource(detail), pose)
    }
}

@Composable
internal fun MessageTranscript(
    entry: String, chat: ChatState, visible: Boolean, markRead: (String) -> Unit,
    position: LazyListState = rememberLazyListState(),
    bubble: @Composable (ChatMessage, Boolean, Boolean) -> Unit,
) {
    val messages = chat.messages
    val last = messages.lastOrNull()
    if (last == null) {
        EmptyChat(R.string.first_message, R.string.ephemeral, GullPose.Mail)
        return
    }
    // Reversed layout keeps the newest bubble at the bottom as the keyboard changes height.
    val reversed = remember(messages) { messages.asReversed() }
    val first = remember(messages, chat.unread) { chat.firstUnreadID }
    val scope = rememberCoroutineScope()
    // Reverse layout starts with the bottom padding. Moving within that gap
    // still leaves the entire end of the last bubble visible.
    val endPadding = 12.dp
    val gap = with(LocalDensity.current) { endPadding.roundToPx() }
    val readable = with(LocalDensity.current) { 48.dp.roundToPx() }
    val latest by remember(position, gap) { derivedStateOf {
        position.firstVisibleItemIndex == 0 && position.firstVisibleItemScrollOffset <= gap
    } }
    val focused = androidx.compose.ui.platform.LocalWindowInfo.current.isWindowFocused
    val atEnd by remember(position, last.id, readable) { derivedStateOf {
        val info = position.layoutInfo
        // A keyboard, transfer, or incoming verification can temporarily
        // leave only a sliver of the last row. Wait for at least one line.
        info.visibleItemsInfo.any {
            it.key == last.id && it.size > 0 && it.offset >= info.viewportStartOffset &&
                info.viewportEndOffset - it.offset >= minOf(readable, it.size)
        }
    } }
    // Sample the old end before LazyColumn anchors its previous last row.
    // A modal may belong to that row, so defer the scroll until it is closed.
    // Keep the first decision across a burst of messages while covered.
    val anchor = remember(entry) { TranscriptPosition(last.id) }
    SideEffect {
        if (anchor.lastId != last.id) {
            if (last.own || latest) anchor.followPending = true
            anchor.lastId = last.id
        }
        if (anchor.followPending && visible && focused) {
            position.requestScrollToItem(0)
            anchor.followPending = false
        }
    }
    LaunchedEffect(visible, focused, atEnd, latest, last.id, chat.unread) {
        if (visible && focused && latest && atEnd && chat.unread > 0) markRead(last.id)
    }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = position, reverseLayout = true,
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = endPadding),
            verticalArrangement = Arrangement.Bottom) {
            itemsIndexed(reversed, key = { _, item -> item.id }) { index, message ->
                val marker = message.id == first && chat.unread > 0
                val continuation = !marker && message.continues(reversed.getOrNull(index + 1))
                val next = reversed.getOrNull(index - 1)
                val lastInGroup = next == null || next.id == first || !next.continues(message)
                Column(Modifier.padding(top = if (continuation) 4.dp else 14.dp)) {
                    if (marker) Row(Modifier.fillMaxWidth().padding(vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        HorizontalDivider(Modifier.weight(1f), thickness = 0.5.dp, color = MaterialTheme.colorScheme.primary.copy(alpha = .35f))
                        StatusPill(stringResource(R.string.unread_start), ChirpTone.Blue)
                        HorizontalDivider(Modifier.weight(1f), thickness = 0.5.dp, color = MaterialTheme.colorScheme.primary.copy(alpha = .35f))
                    }
                    if (index == reversed.lastIndex && chat.trimmed)
                        Detail(stringResource(R.string.chat_history_limit, MAX_CHAT_ITEMS))
                    bubble(message, continuation, lastInGroup)
                }
            }
        }
        androidx.compose.animation.AnimatedVisibility(
            visible = !latest,
            modifier = Modifier.padding(vertical = 4.dp),
            enter = fadeIn() + slideInVertically { it / 2 },
            exit = fadeOut() + slideOutVertically { it / 2 },
        ) {
            FilledTonalButton(
                onClick = { scope.launch { position.animateScrollToItem(0) } },
                shape = CircleShape,
                modifier = Modifier.heightIn(min = 48.dp),
                colors = ButtonDefaults.filledTonalButtonColors(containerColor = MaterialTheme.colorScheme.primary,
                    contentColor = MaterialTheme.colorScheme.onPrimary),
                elevation = ButtonDefaults.filledTonalButtonElevation(defaultElevation = 2.dp),
            ) {
                Glyph(R.drawable.ic_expand_more, Modifier.size(22.dp))
                Spacer(Modifier.width(4.dp))
                Text(if (chat.unread > 0) stringResource(R.string.unread_count, chat.unread) else stringResource(R.string.latest))
            }
        }
    }
}

@Composable
private fun MessageBubble(
    message: ChatMessage, continuation: Boolean, lastInGroup: Boolean,
    state: MainState, call: CallState, controller: CallController,
    open: (AttachmentInfo) -> Unit, save: (AttachmentInfo) -> Unit,
    canRestore: Boolean, stopInComposer: Boolean, inspect: () -> Unit,
) {
    val own = message.own
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val context = LocalContext.current
    val stamp = DateFormat.getTimeFormat(context).format(Date(message.time))
    val author = message.author
    val align = if (own) Alignment.End else Alignment.Start
    val info = message.attachment
    val detailsLabel = stringResource(R.string.message_details)
    val top = if (continuation) 6.dp else 18.dp
    val bottom = if (lastInGroup) 18.dp else 6.dp
    val bubbleShape = if (own) RoundedCornerShape(18.dp, top, bottom, 18.dp)
        else RoundedCornerShape(top, 18.dp, 18.dp, bottom)
    val item = info?.let { attachment -> call.files.items[attachment.id]?.takeIf { it.info == attachment } }
    val bubbleColor = when {
        info != null && item == null -> colors.surfaceContainerLow
        info != null && own -> androidx.compose.ui.graphics.lerp(colors.surfaceContainerLow, colors.primaryContainer, .48f)
        info != null -> colors.surfaceContainerLow
        own -> palette.ownChatBubble
        else -> colors.surfaceContainerLow
    }
    val bubbleContentColor = when {
        info != null -> colors.onSurface
        own -> palette.onOwnChatBubble
        else -> colors.onSurface
    }
    val bubbleBorder = when {
        info != null && item == null -> palette.cardBorder
        info != null && own -> BorderStroke(.7.dp, colors.primary.copy(alpha = .28f))
        info != null || !own -> palette.cardBorder
        else -> null
    }
    val bubbleShadow = if (info != null || !own) palette.cardElevation else 0.dp
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
        // Give every bubble the same text column. The opposite margin mirrors the avatar slot.
        Box(Modifier.width(34.dp).padding(top = 2.dp)) {
            if (!own && !continuation) RoomAvatar(state, author, size = 34, padded = false)
        }
        Column(Modifier.weight(1f), horizontalAlignment = align, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (!continuation) {
                Row(
                    Modifier
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(onClickLabel = detailsLabel, onClick = inspect)
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        if (own) stringResource(R.string.you) else author.shortName(),
                        Modifier.weight(1f, fill = false),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = if (own) colors.primary else colors.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (!own && author.confirmed) {
                        PlatformBadge(author.platform, subtle = true)
                    }
                    Text(stamp, style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
                    Glyph(R.drawable.ic_info, Modifier.size(20.dp), label = detailsLabel,
                        tint = colors.onSurfaceVariant)
                }
            }
            Surface(
                Modifier
                    .widthIn(max = 500.dp)
                    .then(if (info != null) Modifier.fillMaxWidth(.94f) else Modifier)
                    .chirpShadow(bubbleShape, elevation = bubbleShadow)
                    .clip(bubbleShape)
                    .clickable(onClickLabel = detailsLabel, onClick = inspect),
                shape = bubbleShape,
                color = bubbleColor,
                contentColor = bubbleContentColor,
                border = bubbleBorder,
            ) {
                if (info == null) SensitiveSelection {
                    Text(
                        message.text,
                        Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                        style = MaterialTheme.typography.bodyLarge,
                    )
                } else key(call.cacheRevision, info.id) {
                    if (item == null) ClearedAttachment(info)
                    else TransferCard(item, call, controller, open, save, stopInComposer)
                }
            }
            when (message.delivery) {
                Delivery.Sending -> Text(stringResource(R.string.sending_message), style = MaterialTheme.typography.labelSmall,
                    color = colors.onSurfaceVariant)
                Delivery.Failed -> {
                    Detail(stringResource(R.string.send_failed), error = true)
                    if (info == null) {
                        TextButton({ controller.restore(message.id) }, enabled = canRestore && call.chat.draft.isEmpty(),
                            colors = ButtonDefaults.textButtonColors(disabledContentColor = colors.onSurfaceVariant.copy(alpha = .76f))) {
                            Text(stringResource(R.string.restore_message))
                        }
                        if (call.chat.draft.isNotEmpty()) Detail(stringResource(R.string.restore_draft_hint))
                    }
                }
                // Publishing an attachment descriptor is different from completing its upload.
                Delivery.Sent -> if (info == null && lastInGroup) Text(stringResource(R.string.sent),
                    style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
                Delivery.Received -> Unit
            }
        }
        if (!own) Spacer(Modifier.width(8.dp))
    }
}
