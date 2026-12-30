@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.graphics.Bitmap
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import kotlinx.coroutines.*

internal fun attachmentSymbol(name: String, image: Boolean): Int {
    if (image) return R.drawable.ic_image
    return when (name.substringAfterLast('.', "").lowercase()) {
        "pdf" -> R.drawable.ic_file_pdf
        "zip", "gz", "tar", "7z", "rar" -> R.drawable.ic_file_archive
        "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus" -> R.drawable.ic_waveform
        "mp4", "mov", "mkv", "webm" -> R.drawable.ic_file_movie
        "txt", "md", "json", "csv", "log" -> R.drawable.ic_file_note
        else -> R.drawable.ic_file_document
    }
}

@Composable
private fun FileHeading(
    name: String, image: Boolean, summary: String, percent: Int? = null, cleared: Boolean = false,
    interrupted: Boolean = false, paused: Boolean = false,
) {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        SettingIcon(attachmentSymbol(name, image), tone = when {
            cleared -> ChirpTone.Neutral
            image -> ChirpTone.Mint
            else -> ChirpTone.Blue
        })
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            SensitiveSelection { Text(name, style = MaterialTheme.typography.titleSmall) }
            Text(summary, style = MaterialTheme.typography.bodyMedium, color = if (interrupted)
                LocalChirpTones.current.amber.ink else MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (percent != null) Text("$percent%",
            color = if (paused) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary,
            style = MaterialTheme.typography.titleMedium.copy(fontFeatureSettings = "tnum"))
    }
}

/** The transcript keeps verified metadata after the room's cache lease is revoked. */
@Composable
internal fun ClearedAttachment(info: AttachmentInfo) {
    val bytes = fileSizeLabel(info.size)
    Column(Modifier.fillMaxWidth().padding(14.dp)) {
        FileHeading(info.displayName, info.isImage, "$bytes · ${stringResource(R.string.file_gone)}", cleared = true)
    }
}

// A send may wait for the voice budget before its first file appears in the panel.
internal val FilePanel.hasActiveTransfers: Boolean
    get() = senderBusy || items.values.any {
        when (it.phase) {
            TransferPhase.Reserving, TransferPhase.Sending, TransferPhase.Downloading,
            TransferPhase.Verifying -> true
            TransferPhase.Cancelling -> it.error == null
            else -> false
        }
    }

@Composable
internal fun TransferPolicyNotice(files: FilePanel, modifier: Modifier = Modifier) {
    if (files.policy == AttachmentPolicy.Normal || !files.hasActiveTransfers) return
    val label = if (files.policy == AttachmentPolicy.Paused) R.string.file_paused_audio else R.string.file_slow_audio
    Detail(stringResource(label), modifier.semantics { liveRegion = LiveRegionMode.Polite })
}

@Composable
internal fun TransferActivity(
    name: String?, modifier: Modifier = Modifier, preparation: FilePreparation? = null, cancel: (() -> Unit)? = null,
) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        val colors = MaterialTheme.colorScheme
        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.5.dp, trackColor = colors.primary.copy(alpha = .3f))
        Column(Modifier.weight(1f)) {
            if (name != null) Text(name, style = MaterialTheme.typography.labelLarge,
                color = colors.onSurface, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            val status = when {
                cancel == null -> stringResource(R.string.saving)
                preparation != null && preparation.total > 1 ->
                    stringResource(R.string.preparing_batch, preparation.index, preparation.total)
                else -> stringResource(R.string.preparing_file)
            }
            Text(status, style = MaterialTheme.typography.labelMedium, color = colors.primary)
        }
        if (cancel != null) TextButton(cancel) {
            val remaining = preparation?.let { it.total - it.index + 1 } ?: 1
            Text(if (remaining > 1) stringResource(R.string.cancel_remaining, remaining)
                else stringResource(R.string.cancel_preparing))
        }
    }
}

@Composable
internal fun TransferList(
    call: CallState, controller: CallController, close: () -> Unit, open: (AttachmentInfo) -> Unit, save: (AttachmentInfo) -> Unit,
    inspect: (MessageScope, Boolean) -> Unit,
) {
    // Keep newest first within each group. Rows that need a decision should not get buried by completed items.
    val data = remember(call.files.items) {
        call.files.items.values.toList().asReversed().sortedBy { item ->
            when {
                item.error != null || item.phase == TransferPhase.Retryable -> 0
                item.phase in setOf(TransferPhase.Available, TransferPhase.Expired, TransferPhase.Cancelled) -> 2
                else -> 1
            }
        }
    }
    val palette = LocalChirpPalette.current
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val dialogShape = MaterialTheme.shapes.extraLarge
        Surface(
            Modifier
                .safeDrawingPadding()
                .widthIn(max = 610.dp)
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 24.dp)
                .chirpShadow(dialogShape, elevation = 14.dp),
            shape = dialogShape,
            color = MaterialTheme.colorScheme.surface,
            border = palette.cardBorder,
        ) {
            Column(Modifier.padding(16.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.transfers), Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    IconButton(close) { Glyph(R.drawable.ic_close, label = stringResource(R.string.close)) }
                }
                if (call.dataReady) TransferPolicyNotice(call.files)
                else if (call.files.hasActiveTransfers) Detail(stringResource(R.string.paused_for_keys))
                if (call.exporting) TransferActivity(call.exportingName, modifier = Modifier.padding(vertical = 6.dp))
                if (call.files.preparing) {
                    TransferActivity(call.files.preparation?.name, preparation = call.files.preparation) {
                        controller.cancelPreparation(call.files)
                    }
                    if (call.dataReady && call.files.policy == AttachmentPolicy.Normal) {
                        Detail(stringResource(R.string.prepare_auto_send), Modifier.padding(top = 8.dp))
                    }
                }
                LazyColumn(Modifier.fillMaxWidth().weight(1f, fill = false), contentPadding = PaddingValues(vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (data.isEmpty() && !call.files.preparing && !call.exporting) item {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(stringResource(R.string.no_files), Modifier.weight(1f),
                                style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            GullIllustration(GullPose.Folder, size = 80.dp)
                        }
                    }
                    items(data, key = { it.info.id }) { row ->
                        val itemShape = MaterialTheme.shapes.large
                        Surface(
                            modifier = Modifier.chirpShadow(itemShape),
                            shape = itemShape,
                            color = MaterialTheme.colorScheme.surfaceContainerLow,
                            border = palette.cardBorder,
                        ) {
                            Column {
                                val author = row.scope.author
                                TextButton({ close(); inspect(row.scope, row.unpublished) }) {
                                    Glyph(R.drawable.ic_info, Modifier.size(18.dp), label = stringResource(R.string.message_details))
                                    Spacer(Modifier.width(8.dp))
                                    Text(author.title() + " · " + author.platformName(), Modifier.weight(1f, fill = false),
                                        style = MaterialTheme.typography.labelLarge,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                                    Spacer(Modifier.width(4.dp))
                                    Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                TransferCard(row, call, controller, open, save)
                            }
                        }
                    }
                }
            }
        }
    }
}

private enum class FileAction { Preview, Save }

/** Downloading can continue in the room. Opening a viewer or picker belongs only to this
 * foreground request and is cancelled by a pause, focus loss, cache reset or row disposal. */
@Composable
internal fun AwaitFileAction(prepare: suspend () -> Boolean, deliver: () -> Unit, clear: () -> Unit) {
    val window = LocalWindowInfo.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val onReady by rememberUpdatedState(deliver)
    val finish by rememberUpdatedState(clear)
    LifecycleResumeEffect(lifecycle) { onPauseOrDispose { finish() } }
    LaunchedEffect(lifecycle, window.isWindowFocused) {
        try {
            fun visible() = window.isWindowFocused && lifecycle.currentState == Lifecycle.State.RESUMED
            if (!visible()) return@LaunchedEffect
            val ready = prepare()
            ensureActive()
            if (ready && visible()) onReady()
        } finally { finish() }
    }
}

internal val TransferState.canOpen: Boolean
    get() = when (phase) {
        TransferPhase.Available -> cached
        TransferPhase.Waiting -> !isUpload && remote == FileState.completed
        else -> false
    }

@Composable
internal fun TransferCard(
    row: TransferState, call: CallState, controller: CallController, open: (AttachmentInfo) -> Unit,
    save: (AttachmentInfo) -> Unit, stopInComposer: Boolean = false,
) {
    val info = row.info
    val phase = row.phase
    val id = info.id
    val finished = phase in setOf(TransferPhase.Cancelled, TransferPhase.Expired, TransferPhase.Available)
    val thumb by produceState<Bitmap?>(null, id, call.cacheRevision, phase == TransferPhase.Expired || phase == TransferPhase.Cancelled) {
        value = if (!info.hasThumbnail || phase == TransferPhase.Expired || phase == TransferPhase.Cancelled) null
        else try { controller.image(info, true) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { null }
    }
    var cancel by remember(id, finished) { mutableStateOf(false) }
    var pendingAction by remember(info, call.entryID, call.cacheRevision) { mutableStateOf<FileAction?>(null) }
    val enabled = row.canOpen && pendingAction == null && (row.cached || call.canQueueTransfer)
    val startPreview = { pendingAction = FileAction.Preview }
    pendingAction?.let { action ->
        key(info, call.entryID, call.cacheRevision, action) {
            AwaitFileAction(
                prepare = { row.cached && !call.dataReady || controller.ensureDownloaded(info) },
                deliver = {
                    if (pendingAction == action) when (action) {
                        FileAction.Preview -> open(info)
                        FileAction.Save -> if (call.canExport) save(info)
                    }
                },
                clear = { if (pendingAction == action) pendingAction = null },
            )
        }
    }
    val bytes = fileSizeLabel(info.size)
    val card = remember(id) { BringIntoViewRequester() }
    Column(Modifier.fillMaxWidth().bringIntoViewRequester(card).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        thumb?.takeIf { info.isImage }?.let {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { AttachmentThumbnail(it, enabled, startPreview) }
        }
        val pausedDownload = phase == TransferPhase.Paused && !row.outgoing && row.progress in 1..99
        val showProgress = phase == TransferPhase.Downloading && !row.waitingForUpload ||
            phase == TransferPhase.Sending || pausedDownload
        val stateLabel = when {
            row.saved -> stringResource(R.string.file_saved_short)
            row.pendingReceipt && row.error != null -> stringResource(R.string.receipt_needs_retry)
            phase == TransferPhase.Waiting && !row.outgoing && !row.canOpen && row.remote != FileState.paused ->
                stringResource(R.string.waiting_auto_download)
            phase == TransferPhase.Expired && !row.outgoing && !row.cached -> stringResource(R.string.expired_ask_sender)
            else -> row.label(call.files.policy == AttachmentPolicy.Paused)
        }
        FileHeading(info.displayName, info.isImage, "$bytes · $stateLabel", row.progress.takeIf { showProgress },
            interrupted = phase == TransferPhase.Retryable || phase == TransferPhase.Failed, paused = pausedDownload)
        val track = MaterialTheme.colorScheme.primary.copy(alpha = if (LocalChirpPalette.current.dark) .28f else .16f)
        val progress = Modifier.fillMaxWidth().height(5.dp).clip(CircleShape)
        if (showProgress) {
            LinearProgressIndicator({ row.progress / 100f }, progress,
                color = if (pausedDownload) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary,
                trackColor = track, gapSize = 0.dp, drawStopIndicator = {})
        } else if (phase in setOf(TransferPhase.Verifying, TransferPhase.Reserving)) {
            if (phase != TransferPhase.Reserving || call.files.policy != AttachmentPolicy.Paused)
                LinearProgressIndicator(progress, trackColor = track)
        }
        if (row.unpublished && !finished) Detail(stringResource(R.string.not_shared))
        else if (row.isUpload && phase == TransferPhase.Retryable)
            Detail(stringResource(R.string.published_incomplete))
        if (row.remote == FileState.expired && row.cached) Detail(stringResource(R.string.local_only))
        if (row.remote == FileState.delivered && row.cached) Detail(stringResource(R.string.delivery_complete_local))
        TransferReport(row, controller, card)
        if (row.pendingReceipt && row.error == null) Detail(stringResource(R.string.waiting_receipt))
        row.error?.let { code ->
            Detail(when {
                phase == TransferPhase.Cancelling && code == "CLIENT_NETWORK_TIMEOUT" -> stringResource(R.string.cancel_no_reply)
                phase == TransferPhase.Retryable && row.isUpload && code == "CLIENT_NETWORK_TIMEOUT" ->
                    stringResource(R.string.upload_no_reply)
                row.pendingReceipt && code == "CLIENT_NETWORK_TIMEOUT" -> stringResource(R.string.receipt_awaits_network)
                phase == TransferPhase.Failed && code == "DOCUMENT_UNAVAILABLE" && !row.outgoing && !row.cached ->
                    stringResource(R.string.file_not_available)
                code == "ATTACHMENT_BUSY" && row.retryAtMillis != null -> stringResource(R.string.transfer_busy)
                else -> errorMessage(ClientFailure(code))
            }, error = phase != TransferPhase.Retryable || row.pendingReceipt)
        }
        val canRetry = (if (row.pendingReceipt) call.dataReady else call.canQueueTransfer) &&
            (!row.isUpload || !call.files.senderBusy)
        row.retryAtMillis?.let { deadline ->
            val left = wallSecondsUntil(deadline)
            if (left > 0) {
                val delay = if (left >= 60 && left % 60 == 0L) stringResource(R.string.retry_delay_minutes, left / 60)
                    else if (left < 60L) stringResource(R.string.duration_seconds, left) else clockDuration(left)
                Note(R.drawable.ic_clock, stringResource(
                    if (canRetry) R.string.retry_now_or_later else R.string.file_retry_after, delay))
            }
        }
        if (row.canOpen) Detail(stringResource(if (row.saved) R.string.saved_copy else R.string.save_copy_privacy))
        if (pendingAction != null && row.canOpen) Detail(stringResource(R.string.file_validating))
        Actions {
            if (!stopInComposer && row.isUpload && !finished && (phase != TransferPhase.Cancelling || row.error != null)) {
                if (phase == TransferPhase.Cancelling)
                    ChirpSoftButton({ controller.cancelUpload(row) }) { Text(stringResource(R.string.retry_cancel)) }
                else TextButton({ cancel = true }) {
                    Glyph(R.drawable.ic_stop, Modifier.size(18.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(stringResource(R.string.stop_upload))
                }
            }
            if (!row.isUpload && !row.canOpen &&
                phase in setOf(TransferPhase.Waiting, TransferPhase.Downloading, TransferPhase.Verifying)) {
                ChirpSoftButton({ controller.pause(row) }, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                    Glyph(R.drawable.ic_pause, Modifier.size(18.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(stringResource(when {
                        phase == TransferPhase.Waiting || row.waitingForUpload -> R.string.pause_automatic
                        phase == TransferPhase.Verifying -> R.string.pause_verification
                        phase == TransferPhase.Downloading && call.files.policy == AttachmentPolicy.Paused -> R.string.pause_resume_download
                        else -> R.string.pause_download
                    }))
                }
            }
            if (phase == TransferPhase.Retryable || phase == TransferPhase.Paused ||
                (!row.isUpload && phase == TransferPhase.Waiting && !row.canOpen) ||
                row.pendingReceipt && row.error != null) {
                ChirpSoftButton({ controller.retry(row) }, enabled = canRetry,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp)) {
                    Glyph(when (phase) {
                        TransferPhase.Paused -> R.drawable.ic_play
                        TransferPhase.Waiting -> R.drawable.ic_download_file
                        else -> R.drawable.ic_refresh
                    }, Modifier.size(18.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(when {
                        row.pendingReceipt -> stringResource(R.string.retry_receipt)
                        row.isUpload -> stringResource(R.string.retry_upload)
                        phase == TransferPhase.Waiting -> stringResource(R.string.download_file)
                        phase == TransferPhase.Retryable -> stringResource(R.string.retry_download_now)
                        else -> stringResource(R.string.resume_download)
                    })
                }
            }
            if (row.canOpen) {
                if (info.isImage) FilledTonalButton(startPreview, Modifier.heightIn(min = 48.dp), enabled = enabled,
                    shape = MaterialTheme.shapes.medium, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp),
                    colors = ButtonDefaults.filledTonalButtonColors(
                        containerColor = MaterialTheme.colorScheme.primaryContainer,
                        contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                    )) {
                    Glyph(R.drawable.ic_image, Modifier.size(18.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(stringResource(if (row.cached) R.string.preview else R.string.preview_after_download))
                }
                ChirpSoftButton({
                    controller.prepareExport(info)
                    pendingAction = FileAction.Save
                }, enabled = enabled && call.canExport, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                    Glyph(R.drawable.ic_save_copy, Modifier.size(18.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(stringResource(when {
                        !row.cached -> R.string.save_after_download
                        row.saved -> R.string.save_another_copy
                        else -> R.string.save_as
                    }))
                }
            }
        }
        if (phase == TransferPhase.Waiting && row.canOpen && !row.outgoing) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton({ controller.pause(row) }) {
                    Glyph(R.drawable.ic_pause, Modifier.size(16.dp))
                    Spacer(Modifier.width(5.dp))
                    Text(stringResource(R.string.pause_automatic))
                }
            }
        }
    }
    if (cancel) CancelUploadDecision(row, controller) { cancel = false }
}

@Composable
internal fun CancelUploadDecision(row: TransferState, controller: CallController, close: () -> Unit) {
    val info = row.info
    Decision(stringResource(R.string.stop_upload), stringResource(R.string.stop_upload), close,
        { close(); controller.cancelUpload(row) }, enabled = row.isUpload && row.phase != TransferPhase.Cancelling,
        danger = true, dismissLabel = stringResource(if (row.phase == TransferPhase.Sending)
            R.string.keep_uploading else R.string.back)) {
        Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = MaterialTheme.shapes.medium) {
            Box(Modifier.fillMaxWidth().padding(12.dp)) {
                FileHeading(info.displayName, info.isImage, fileSizeLabel(info.size))
            }
        }
        Text(stringResource(R.string.cancel_upload_effect))
    }
}

@Composable
internal fun AttachmentThumbnail(image: Bitmap, enabled: Boolean, open: () -> Unit) {
    val ratio = image.width.toFloat() / image.height
    Box(Modifier.sizeIn(maxWidth = 256.dp, maxHeight = 184.dp).aspectRatio(ratio)
        .clip(MaterialTheme.shapes.medium).clickable(enabled, role = Role.Button, onClick = open)) {
        Image(image.asImageBitmap(), stringResource(R.string.open_image), Modifier.fillMaxSize(),
            contentScale = ContentScale.Fit)
        if (enabled && ratio in .35f..4f) {
            Surface(Modifier.align(Alignment.BottomEnd).padding(7.dp), shape = CircleShape,
                color = MaterialTheme.colorScheme.scrim.copy(alpha = .62f)) {
                Glyph(R.drawable.ic_expand_photo, Modifier.padding(6.dp).size(16.dp),
                    tint = androidx.compose.ui.graphics.Color.White)
            }
        }
    }
}

@Composable
private fun wallSecondsUntil(epochMillis: Long): Long {
    fun left() = ((epochMillis - System.currentTimeMillis()).coerceAtLeast(0) + 999) / 1000
    var remaining by remember(epochMillis) { mutableLongStateOf(left()) }
    val scope = rememberCoroutineScope()
    LifecycleResumeEffect(epochMillis) {
        val ticker = scope.launch {
            remaining = left()
            while (remaining > 0) {
                delay(1000)
                remaining = left()
            }
        }
        onPauseOrDispose { ticker.cancel() }
    }
    return remaining
}

@Composable
private fun TransferReport(row: TransferState, controller: CallController, card: BringIntoViewRequester) {
    val expires = row.expires
    if (expires != null && row.remote?.ended == false) {
        val left = wallSecondsUntil(expires * 1000)
        val expiry = when {
            left <= 0 -> stringResource(R.string.file_expiry_wait)
            left < 60 -> stringResource(R.string.file_expiry, stringResource(R.string.duration_seconds, left))
            else -> stringResource(R.string.file_expiry, stringResource(R.string.file_minutes_seconds, left / 60, left % 60))
        }
        Note(R.drawable.ic_clock, expiry)
    }
    val report = row.delivery ?: return
    val colors = MaterialTheme.colorScheme
    var expanded by remember(row.info.id) { mutableStateOf(false) }
    val status = stringResource(if (expanded) R.string.settings_expanded else R.string.settings_collapsed)
    Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.small).clickable { expanded = !expanded }
        .semantics { stateDescription = status }.heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val counts = stringResource(R.string.receipt_summary, report.received, report.total, report.pending, report.skipped)
        Text(buildAnnotatedString {
            append(counts)
            addStyle(SpanStyle(color = colors.primary, fontWeight = FontWeight.Bold), 0, counts.substringBefore('·').length)
        }, Modifier.weight(1f), style = MaterialTheme.typography.labelLarge, color = colors.onSurfaceVariant)
        DisclosureArrow(expanded, tint = colors.primary)
    }
    DisclosureContent(expanded, onExpanded = { card.bringIntoView() }) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Detail(stringResource(R.string.receipt_limit))
            val focused = androidx.compose.ui.platform.LocalWindowInfo.current.isWindowFocused
            if (focused && row.remote?.ended == true) {
                val scope = rememberCoroutineScope()
                LifecycleResumeEffect(row.info.id) {
                    val read = scope.launch { controller.inspectDelivery(row.info) }
                    onPauseOrDispose { read.cancel() }
                }
            }
        }
    }
}

@Composable
internal fun TransferState.label(pausedForAudio: Boolean = false) = stringResource(when (phase) {
    TransferPhase.Waiting -> when (remote) {
        FileState.completed -> if (outgoing) R.string.download_ready else R.string.auto_download_queued
        FileState.paused -> R.string.upload_paused_remote
        else -> R.string.waiting_upload
    }
    TransferPhase.Reserving -> if (pausedForAudio) R.string.upload_paused_local else R.string.file_reserving
    TransferPhase.Sending -> if (pausedForAudio) R.string.upload_paused_local else R.string.file_uploading
    TransferPhase.Downloading -> when {
        !waitingForUpload -> if (pausedForAudio) R.string.file_paused else R.string.file_downloading
        remote == FileState.paused -> R.string.upload_paused_remote
        else -> R.string.waiting_upload
    }
    TransferPhase.Verifying -> R.string.file_verifying
    TransferPhase.Paused -> R.string.file_paused
    TransferPhase.Retryable -> R.string.transfer_interrupted
    TransferPhase.Available -> if (outgoing) R.string.upload_done else R.string.download_done
    TransferPhase.Cancelling -> if (error != null) R.string.cancel_uncertain else R.string.stopping_upload
    TransferPhase.Cancelled -> R.string.file_cancelled
    TransferPhase.Expired -> R.string.file_expired
    TransferPhase.Failed -> R.string.transfer_failed
})

@Composable
internal fun ImageViewer(row: TransferState, call: CallState, controller: CallController, close: () -> Unit,
                        save: (AttachmentInfo) -> Unit) {
    val info = row.info
    var error by remember { mutableStateOf(false) }
    val image by produceState<Bitmap?>(null, info) {
        try { value = controller.image(info, false) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { error = true }
    }
    ImageViewerContent(row, image, error, call.canExport, close) { save(info) }
}

@Composable
internal fun ImageViewerContent(row: TransferState, image: Bitmap?, error: Boolean, canExport: Boolean,
                                close: () -> Unit, save: () -> Unit) {
    val info = row.info
    var viewport by remember { mutableStateOf(IntSize.Zero) }
    var transform by remember(viewport) { mutableStateOf(PreviewTransform()) }
    fun move(factor: Float, pan: Offset = Offset.Zero, center: Offset = Offset.Zero) {
        val bitmap = image ?: return
        transform = transform.move(viewport.width, viewport.height, bitmap.width, bitmap.height,
            factor, pan.x, pan.y, center.x, center.y)
    }
    Dialog(close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        FullScreenDialogBars()
        Scaffold(topBar = { ScreenBar(info.displayName, close, actions = {
            if (!error) TextButton(save, enabled = canExport) { Text(stringResource(R.string.save_as)) }
        }) }, bottomBar = {
            if (image != null || canExport || row.saved) Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column(Modifier.fillMaxWidth().navigationBarsPadding()
                    .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    Spacer(Modifier.height(6.dp))
                    Detail(stringResource(if (row.saved) R.string.saved_copy else R.string.save_copy_privacy), Modifier.padding(horizontal = 16.dp))
                    if (image == null) Spacer(Modifier.height(12.dp))
                    else Row(Modifier.fillMaxWidth().padding(vertical = 6.dp)
                        .horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)) {
                        val smaller = stringResource(R.string.zoom_out)
                        val larger = stringResource(R.string.zoom_in)
                        IconButton({ move(.5f) }, Modifier.semantics { contentDescription = smaller }, enabled = transform.zoom > 1f) {
                            Text("−", style = MaterialTheme.typography.headlineSmall)
                        }
                        TextButton(
                            { transform = PreviewTransform() },
                            Modifier.width(170.dp),
                            enabled = transform.zoom > 1f,
                            colors = ButtonDefaults.textButtonColors(containerColor = MaterialTheme.colorScheme.primaryContainer,
                                contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                                disabledContentColor = MaterialTheme.colorScheme.onSurface),
                        ) {
                            Text("${(transform.zoom * 100).toInt()}%",
                                style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"))
                            if (transform.zoom > 1f) {
                                Spacer(Modifier.width(10.dp))
                                Text(stringResource(R.string.fit_image), fontWeight = FontWeight.SemiBold)
                            }
                        }
                        IconButton({ move(2f) }, Modifier.semantics { contentDescription = larger }, enabled = transform.zoom < 6f) {
                            Text("+", style = MaterialTheme.typography.headlineSmall)
                        }
                    }
                }
            }
        }) { inset ->
            Box(Modifier.fillMaxSize().padding(inset).clipToBounds().onSizeChanged { viewport = it },
                contentAlignment = Alignment.Center) {
                val bitmap = image
                if (error) Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    SettingIcon(R.drawable.ic_image, tone = ChirpTone.Neutral)
                    Text(stringResource(R.string.preview_unavailable), style = MaterialTheme.typography.titleMedium)
                    Detail(stringResource(if (canExport) R.string.preview_save_hint else R.string.preview_check_hint))
                    Text(fileSizeLabel(info.size), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (canExport) Button(save, shape = MaterialTheme.shapes.medium, modifier = Modifier.heightIn(min = 48.dp)) {
                        Glyph(R.drawable.ic_save_copy, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(if (row.saved) R.string.save_another_copy else R.string.save_as))
                    }
                } else if (bitmap == null) Column(horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    CircularProgressIndicator()
                    Detail(stringResource(R.string.loading_image, fileSizeLabel(info.size)))
                }
                else {
                    Image(bitmap.asImageBitmap(), info.displayName, Modifier.fillMaxSize().pointerInput(bitmap, viewport) {
                        detectTapGestures(onDoubleTap = { point ->
                            if (transform.zoom > 1f) transform = PreviewTransform()
                            else move(2f, center = point - Offset(size.width * .5f, size.height * .5f))
                        })
                    }.pointerInput(bitmap, viewport) {
                        detectTransformGestures { center, pan, zoom, _ ->
                            move(zoom, pan, center - Offset(size.width * .5f, size.height * .5f))
                        }
                    }.graphicsLayer {
                        scaleX = transform.zoom
                        scaleY = transform.zoom
                        translationX = transform.x
                        translationY = transform.y
                    })
                }
            }
        }
    }
}
