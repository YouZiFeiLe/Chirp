package cn.youzifeile.chirp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.AttachmentCache
import cn.youzifeile.chirp.data.CACHE_LIMIT
import cn.youzifeile.chirp.data.LogEvent
import cn.youzifeile.chirp.media.MAX_CHAT_ITEMS
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

@Composable
internal fun StorageSettings(model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.storageSettings)
    val state by model.state.collectAsStateWithLifecycle()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val usage = remember(model) {
        model.calls.state.map { call ->
            if (call.room != null) call.files.reserved to call.files.items.size else null
        }.distinctUntilChanged()
    }
    val budget by usage.collectAsStateWithLifecycle(null)
    var measured by remember(model) { mutableStateOf<AttachmentCache.Usage?>(null) }
    var failed by remember { mutableStateOf(false) }
    val busy = state.busy == Operation.ClearingFiles
    LaunchedEffect(model, lifecycle, busy) {
        if (busy) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                try {
                    measured = model.calls.cache.usage()
                    failed = false
                } catch (e: Exception) {
                    ensureActive()
                    failed = true
                    measured = null
                }
                delay(1_000)
            }
        }
    }
    StorageSettingsForm(measured?.bytes, budget, failed, state.idle, model::clearFiles, back,
        hasEntries = measured?.hasEntries == true)
}

@Composable
internal fun StorageSettingsForm(
    bytes: Long?, budget: Pair<Long, Int>?, failed: Boolean, enabled: Boolean, clear: () -> Unit, back: () -> Unit,
    hasEntries: Boolean = false,
) {
    val empty = bytes == 0L && !failed && budget == null && !hasEntries
    var confirm by remember(empty) { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    SettingsPage(stringResource(R.string.storage_cache), back) {
        SettingsCard {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                GullIllustration(GullPose.Folder, size = 74.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(stringResource(R.string.cache_size), style = MaterialTheme.typography.labelLarge,
                        color = colors.onSurfaceVariant)
                    Text(bytes?.let { fileSizeLabel(it) }
                        ?: stringResource(if (failed) R.string.cache_retrying else R.string.loading),
                        style = MaterialTheme.typography.headlineMedium)
                    Text(stringResource(R.string.cache_auto_clear), style = MaterialTheme.typography.bodySmall,
                        color = colors.onSurfaceVariant)
                }
            }
            if (failed) Note(R.drawable.ic_clock, stringResource(R.string.cache_read_failed))
            if (empty) {
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                Note(R.drawable.ic_check, stringResource(R.string.cache_empty), color = LocalChirpTones.current.mint.ink)
            }
            budget?.let { (reserved, count) ->
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                val full = when {
                    reserved >= CACHE_LIMIT -> R.string.cache_storage_full
                    count >= MAX_CHAT_ITEMS -> R.string.cache_count_full
                    else -> null
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.cache_reserved), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                    Text(stringResource(R.string.cache_reserved_amount, fileSizeLabel(reserved), fileSizeLabel(CACHE_LIMIT)),
                        style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"), color = colors.primary)
                }
                LinearProgressIndicator(
                    progress = { (reserved.toFloat() / CACHE_LIMIT).coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth().height(6.dp).clip(CircleShape),
                    color = if (reserved >= CACHE_LIMIT) LocalChirpTones.current.amber.ink else colors.primary,
                    gapSize = 0.dp,
                    drawStopIndicator = {},
                )
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(stringResource(R.string.cache_attachment_count, count, MAX_CHAT_ITEMS),
                        style = MaterialTheme.typography.titleSmall)
                    Detail(stringResource(if (bytes == 0L && reserved > 0L) R.string.cache_reserved_not_stored
                        else R.string.cache_quota_help))
                }
                if (full != null) Note(R.drawable.ic_notice, stringResource(full), color = LocalChirpTones.current.amber.ink)
            }
        }
        // A reservation or an encryption key can still exist when disk usage is zero.
        if (!empty && (bytes != null || failed || budget != null)) SettingsGroup {
            SettingRow(R.drawable.ic_delete, stringResource(R.string.cache_clear), stringResource(R.string.cache_clear_summary),
                onClick = { confirm = true }, enabled = enabled, destructive = true)
        }
    }
    if (confirm) {
        val details = listOfNotNull(
            if (!enabled) stringResource(R.string.wait_before_clearing) else null,
            stringResource(R.string.cache_clear_effects),
            when {
                budget != null && budget.first > 0L -> stringResource(
                    if (bytes == 0L) R.string.cache_release_unused else R.string.cache_release_reserved,
                    fileSizeLabel(budget.first),
                )
                bytes == 0L -> stringResource(R.string.cache_zero_explained)
                else -> null
            },
        )
        ConfirmDestructiveAction(
            if (enabled) R.string.cache_clear_question else R.string.cache_clear_unavailable,
            details.joinToString("\n\n"), R.string.cache_clear_all,
            close = { confirm = false }, action = clear, enabled = enabled,
        )
    }
}
