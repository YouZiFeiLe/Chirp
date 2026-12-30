@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.os.PersistableBundle
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.Clipboard
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first

internal fun String.shortID() = if (length < 18) this else take(8) + "…" + takeLast(8)
internal fun String.groupedID() = chunked(8).joinToString(" ")
internal fun localTime(epochSeconds: Long) = DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT)
    .format(Date(epochSeconds * 1000))
internal fun SignedIn.name(id: String) = profiles[id]?.name?.takeIf { it.isNotBlank() } ?: id.shortID()

@Composable
internal fun LobbyRoom.title() = if (usesDefaultTitle) stringResource(R.string.default_room) else name

internal class PageRefresh(state: MainState, val enabled: Boolean = !state.blocking, val action: () -> Unit) {
    val loading = state.busy == Operation.Loading
}

/** Wait once for a previous page's command to finish. Leaving the page drops the pending read. */
@Composable
internal fun RefreshOnEntry(sessionId: Long, refresh: PageRefresh) {
    val latest by rememberUpdatedState(refresh)
    LaunchedEffect(sessionId) {
        snapshotFlow { latest }.first { it.enabled }.action()
    }
}

@Composable
internal fun PageContent(
    padding: PaddingValues, refresh: PageRefresh?, progressInToolbar: Boolean = false,
    content: @Composable BoxScope.() -> Unit,
) {
    val area = Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding()
    if (refresh == null) {
        Box(area, contentAlignment = Alignment.TopCenter, content = content)
    } else {
        PullToRefreshBox(isRefreshing = refresh.loading && !progressInToolbar, onRefresh = { if (refresh.enabled) refresh.action() },
            enabled = refresh.enabled, contentAlignment = Alignment.TopCenter, content = content,
            modifier = area.onPreviewKeyEvent { event ->
                if (refresh.enabled && event.key == Key.R && (event.isCtrlPressed || event.isMetaPressed) &&
                    !event.isShiftPressed && !event.isAltPressed && event.type == KeyEventType.KeyDown) {
                    if (event.nativeKeyEvent.repeatCount == 0) refresh.action()
                    true
                } else false
            })
    }
}

/** Measured height of the navigation capsule, return-to-call bar and verification strip together. */
internal data class BottomOverlay(val height: Dp = 0.dp, val hasNavigation: Boolean = false)
internal val LocalBottomOverlay = compositionLocalOf { BottomOverlay() }

/** Leave space after the last item without clipping the viewport above the floating controls. */
@Composable
internal fun floatingBottomPadding(): Dp {
    val nav = if (WindowInsets.isImeVisible) 0.dp
        else WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    return maxOf(nav, LocalBottomOverlay.current.height)
}

@Composable
internal fun SettingsPage(
    title: String, back: (() -> Unit)? = null, actions: @Composable () -> Unit = {},
    backEnabled: Boolean = true, refresh: PageRefresh? = null,
    subtitle: String? = null,
    largeTitle: Boolean = false,
    footer: (@Composable () -> Unit)? = null,
    spacing: Dp = 14.dp,
    belowTitle: (@Composable () -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    BackHandler(enabled = back != null && !backEnabled) {}
    val bar = TopAppBarDefaults.pinnedScrollBehavior()
    val bottomInset = floatingBottomPadding()
    val behindTabs = LocalBottomOverlay.current.hasNavigation && back == null
    FormPane {
        Scaffold(
            Modifier.nestedScroll(bar.nestedScrollConnection),
            contentWindowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
            topBar = {
                Column {
                    ScreenBar(title, back, scrollBehavior = bar, subtitle = subtitle,
                        backEnabled = backEnabled, largeTitle = largeTitle, actions = actions)
                    belowTitle?.invoke()
                }
            },
            bottomBar = {
                if (footer != null) Box(Modifier.fillMaxWidth().padding(bottom = bottomInset), contentAlignment = Alignment.Center) {
                    Box(Modifier.widthIn(max = 664.dp).fillMaxWidth()) { footer() }
                }
            },
        ) { padding ->
            PageContent(padding, refresh) {
                Column(
                    Modifier.widthIn(max = 664.dp).fillMaxWidth()
                        // Forms without tabs keep focused fields and actions above the system and call bars.
                        .padding(bottom = if (behindTabs || footer != null) 0.dp else bottomInset)
                        .verticalScroll(rememberScrollState())
                        .padding(start = 16.dp, end = 16.dp, top = 10.dp,
                            bottom = if (behindTabs && footer == null) 16.dp + bottomInset else 16.dp),
                    verticalArrangement = Arrangement.spacedBy(spacing),
                    content = content,
                )
            }
        }
    }
}

@Composable
internal fun ItemHeading(title: String, caption: String?, gull: GullPose? = null) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(title, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
            if (!caption.isNullOrEmpty()) Detail(caption)
        }
        if (gull != null) GullIllustration(gull, size = 80.dp)
    }
}

@Composable
internal fun Detail(text: String, modifier: Modifier = Modifier, error: Boolean = false) {
    Text(text, modifier, style = MaterialTheme.typography.bodyMedium,
        color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun Banner(title: String, message: String, icon: Int = R.drawable.ic_notice, warning: Boolean = false,
                    action: (@Composable () -> Unit)? = null) {
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val highContrast = LocalChirpPalette.current.highContrast
    val border = if (warning) tones.amber.border else tones.blue.border
    val badgeBg = if (warning) tones.amber.ink.copy(alpha = .12f) else tones.blue.ink.copy(alpha = .12f)
    val badgeInk = if (warning) tones.amber.ink else tones.blue.ink
    Surface(
        Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = if (warning) colors.tertiaryContainer else colors.primaryContainer,
        contentColor = if (warning) colors.onTertiaryContainer else colors.onPrimaryContainer,
        border = if (highContrast) BorderStroke(1.dp, border) else null,
    ) {
        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
            Surface(shape = RoundedCornerShape(11.dp), color = badgeBg, contentColor = badgeInk) {
                Glyph(icon, Modifier.padding(8.dp).size(19.dp))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Text(message, style = MaterialTheme.typography.bodyMedium)
                action?.invoke()
            }
        }
    }
}

// Only enrollment receipts and pairing reminders opt in. Never share the
// invitation, a QR payload, the surrounding form or a device credential.
internal fun shareReference(value: String): Intent {
    require(entryIDPattern.matches(value) || digestPattern.matches(value))
    return Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(Intent.EXTRA_TEXT, value)
    }, null)
}

private const val CLIP_MARKER = "cn.youzifeile.chirp.clip"

internal fun referenceClip(label: String, value: String): ClipData {
    val data = ClipData.newPlainText(label, value)
    data.description.extras = PersistableBundle().apply {
        putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true)
        putString(CLIP_MARKER, java.util.UUID.randomUUID().toString())
    }
    return data
}

internal fun ChirpApplication.copyReference(label: String, value: String) {
    val clipboard = getSystemService(ClipboardManager::class.java)
    val data = referenceClip(label, value)
    val marker = checkNotNull(data.description.extras?.getString(CLIP_MARKER))
    clipboard.setPrimaryClip(data)
    // Background clipboard access may be unavailable. Never read clipboard
    // contents or clear a newer copy, including a second copy of the same ID.
    taskCleanup.launch {
        delay(120_000)
        try {
            if (clipboard.primaryClipDescription?.extras?.getString(CLIP_MARKER) == marker)
                clipboard.clearPrimaryClip()
        } catch (_: SecurityException) { /* Clipboard access belongs to the foreground app. */ }
    }
}

/** Read-only text selection uses the same sensitive, short-lived clipboard policy as the Copy button. */
@Composable
internal fun SensitiveSelection(content: @Composable () -> Unit) {
    val base = LocalClipboard.current
    val app = LocalContext.current.applicationContext as ChirpApplication
    val clipboard = remember(app, base) {
        object : Clipboard by base {
            override suspend fun getClipEntry(): ClipEntry? = null
            override suspend fun setClipEntry(clipEntry: ClipEntry?) {
                val clip = clipEntry?.clipData ?: return
                val text = clip.takeIf { it.itemCount == 1 }?.getItemAt(0)?.text?.toString() ?: return
                try {
                    app.copyReference(app.getString(R.string.app_name), text)
                } catch (_: SecurityException) {
                    Toast.makeText(app, R.string.copy_failed, Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
    CompositionLocalProvider(LocalClipboard provides clipboard) { SelectionContainer(content = content) }
}

@Composable
internal fun CopyValue(label: String, value: String, grouped: Boolean = true, share: Boolean = false) {
    val context = LocalContext.current
    val view = LocalView.current
    val colors = MaterialTheme.colorScheme
    val accent = colors.primary
    val shareable = share && (entryIDPattern.matches(value) || digestPattern.matches(value))
    var copies by remember(value) { mutableIntStateOf(0) }
    LaunchedEffect(copies) {
        if (copies > 0) {
            delay(2_000)
            copies = 0
        }
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, Modifier.weight(1f), style = MaterialTheme.typography.labelLarge, color = colors.onSurface)
            TextButton({
                try {
                    (context.applicationContext as ChirpApplication).copyReference(label, value)
                    view.chirpHaptic(confirm = true)
                    copies++
                } catch (_: SecurityException) {
                    Toast.makeText(context, R.string.copy_failed, Toast.LENGTH_SHORT).show()
                }
            }, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 6.dp)) {
                val ink = if (copies == 0) accent else LocalChirpTones.current.mint.ink
                Glyph(if (copies == 0) R.drawable.ic_copy else R.drawable.ic_check,
                    Modifier.size(18.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    label = stringResource(if (copies == 0) R.string.copy_value else R.string.copied_value, label),
                    tint = ink)
                Spacer(Modifier.width(5.dp))
                Text(stringResource(if (copies == 0) R.string.copy_short else R.string.copied_short),
                    Modifier.clearAndSetSemantics {}, style = MaterialTheme.typography.titleSmall, color = ink)
            }
            if (shareable) IconButton({
                try {
                    context.startActivity(shareReference(value))
                } catch (_: android.content.ActivityNotFoundException) {
                    Toast.makeText(context, R.string.share_failed, Toast.LENGTH_SHORT).show()
                } catch (_: SecurityException) {
                    Toast.makeText(context, R.string.share_failed, Toast.LENGTH_SHORT).show()
                }
            }) { Glyph(R.drawable.ic_share, Modifier.size(20.dp), label = stringResource(R.string.share_value, label), tint = accent) }
        }
        Surface(
            Modifier.fillMaxWidth(),
            shape = MaterialTheme.shapes.small,
            color = if (LocalChirpPalette.current.dark) colors.surfaceContainerHighest else colors.surfaceContainer.copy(alpha = .84f),
            border = if (LocalChirpPalette.current.highContrast) BorderStroke(1.dp, colors.outlineVariant) else null,
        ) {
            Box(Modifier.padding(horizontal = 12.dp, vertical = 10.dp)) {
                SensitiveSelection { ReferenceText(value, grouped) }
            }
        }
    }
}

private val linkIdentifier = Regex("[A-Za-z0-9_-]{43}|[A-Za-z0-9_-]{64}")

/** Keep URL-safe IDs byte-for-byte selectable. Add only typographic spacing after each group. */
@Composable
private fun ReferenceText(value: String, grouped: Boolean) {
    val style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace, lineHeight = 21.sp)
    val link = !grouped && linkIdentifier.matches(value)
    val display = remember(value, grouped) {
        when {
            grouped -> AnnotatedString(value.groupedID())
            link -> buildAnnotatedString {
                append(value)
                for (end in 8 until value.length step 8) {
                    addStyle(SpanStyle(letterSpacing = .45.em), end - 1, end)
                }
            }
            else -> AnnotatedString(value)
        }
    }
    val width = if (link) {
        // A 43-character ID otherwise leaves just one letter on the second line on phones.
        val split = if (value.length == 43) 24 else 32
        val measure = rememberTextMeasurer()
        // Shaping just the prefix loses the extra tracking at the break. Read the
        // boundary from the complete ID so its final digits never form an orphan line.
        val pixels = remember(measure, display, style) {
            val shaped = measure.measure(display, style, softWrap = false, maxLines = 1)
            // Compose applies tracking at both edges of a span. Validate the layout
            // with wrapping enabled, leaving all characters intact for selection.
            val boundary = shaped.getHorizontalPosition(split, usePrimaryDirection = true)
            val step = (shaped.size.width / display.length / 4).coerceAtLeast(1)
            var limit = boundary.toInt().coerceAtLeast(1)
            repeat(10) {
                val probe = measure.measure(display, style, constraints = androidx.compose.ui.unit.Constraints(maxWidth = limit))
                if (probe.lineCount <= 2 && probe.getLineEnd(0) >= split) return@remember limit
                limit += step
            }
            limit
        }
        Modifier.widthIn(max = with(LocalDensity.current) { pixels.toDp() })
    } else Modifier
    Text(display, width, style = style, color = MaterialTheme.colorScheme.onSurface)
}

@Composable
internal fun IdentityDetails(ref: DeviceRef) {
    CopyValue(stringResource(R.string.account_id), ref.account)
    CopyValue(stringResource(R.string.device_id), ref.id)
    CopyValue(stringResource(R.string.device_fingerprint), ref.fingerprint)
}

@Composable
internal fun UserAvatar(state: MainState, id: String, size: Int = 42) {
    val profile = state.signed?.profiles?.get(id)
    Avatar(id, profile?.name ?: id.take(1), profile, state.images?.let { it::forDisplay }, size.dp)
}

internal val FormActionHeight = 52.dp

/** Clean input styling: borderless soft pill for standalone composers, crisp hairline outline for labeled card inputs. */
@Composable
internal fun chirpInputColors(onCard: Boolean = true): TextFieldColors {
    val colors = MaterialTheme.colorScheme
    val highContrast = LocalChirpPalette.current.highContrast
    if (!onCard) {
        val fill = colors.surfaceContainerLow
        return OutlinedTextFieldDefaults.colors(
            focusedContainerColor = fill,
            unfocusedContainerColor = fill,
            disabledContainerColor = fill.copy(alpha = .6f),
            errorContainerColor = fill,
            unfocusedBorderColor = if (highContrast) colors.outline else androidx.compose.ui.graphics.Color.Transparent,
            disabledBorderColor = if (highContrast) colors.outlineVariant else androidx.compose.ui.graphics.Color.Transparent,
            focusedBorderColor = colors.primary,
            errorBorderColor = colors.error,
        )
    }
    val transparent = androidx.compose.ui.graphics.Color.Transparent
    return OutlinedTextFieldDefaults.colors(
        focusedContainerColor = transparent,
        unfocusedContainerColor = transparent,
        disabledContainerColor = transparent,
        errorContainerColor = transparent,
        unfocusedBorderColor = if (highContrast) colors.outline else colors.outline.copy(alpha = .78f),
        disabledBorderColor = colors.outlineVariant.copy(alpha = .55f),
        focusedBorderColor = colors.primary,
        errorBorderColor = colors.error,
        errorTrailingIconColor = colors.onSurfaceVariant,
    )
}

/** Soft borderless tonal button for secondary actions, replacing rigid wireframe OutlinedButtons. */
@Composable
internal fun ChirpSoftButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    danger: Boolean = false,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val view = LocalView.current
    val neutralFill = if (palette.dark) colors.surfaceContainerHighest else colors.surfaceContainer
    FilledTonalButton(
        onClick = { view.chirpHaptic(); onClick() },
        modifier = modifier.heightIn(min = 48.dp),
        enabled = enabled,
        shape = MaterialTheme.shapes.medium,
        contentPadding = contentPadding,
        colors = if (danger) ButtonDefaults.filledTonalButtonColors(
            containerColor = palette.softDangerFill,
            contentColor = palette.softDangerInk,
        ) else ButtonDefaults.filledTonalButtonColors(
            containerColor = neutralFill,
            contentColor = colors.onSurface,
        ),
        content = content,
    )
}

@Composable
internal fun WideButton(label: String, icon: Int, modifier: Modifier = Modifier,
                        enabled: Boolean = true, danger: Boolean = false,
                        labelStyle: TextStyle = MaterialTheme.typography.titleMedium, click: () -> Unit) {
    val view = LocalView.current
    Button(
        onClick = { view.chirpHaptic(); click() },
        modifier = modifier.fillMaxWidth().heightIn(min = FormActionHeight),
        enabled = enabled,
        shape = MaterialTheme.shapes.medium,
        colors = if (danger) ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error,
            contentColor = MaterialTheme.colorScheme.onError) else ButtonDefaults.buttonColors(
                disabledContainerColor = MaterialTheme.colorScheme.onSurface.copy(alpha = .08f),
                disabledContentColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .76f),
            ),
    ) {
        Glyph(icon, Modifier.size(20.dp))
        Spacer(Modifier.width(10.dp))
        Text(label, style = labelStyle, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
    }
}

/** Keep a short editor, its validation and its action row above the same keyboard.
 * Only react to focus, IME or layout changes. Leave manual scrolling alone while typing.
 */
@Composable
internal fun FieldsWithActions(
    spacing: Dp = 10.dp, keyboardGap: Dp = 10.dp, content: @Composable ColumnScope.() -> Unit,
) {
    val requester = remember { BringIntoViewRequester() }
    var focused by remember { mutableStateOf(false) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    if (focused) {
        val density = LocalDensity.current
        val bottom = WindowInsets.ime.getBottom(density)
        if (bottom > 0 && size.height > 0) LaunchedEffect(bottom, size, density, keyboardGap) {
            // imePadding is applied during layout. Wait for that frame before requesting the bounds.
            withFrameNanos { }
            val gap = with(density) { keyboardGap.toPx() }
            requester.bringIntoView(Rect(0f, 0f, size.width.toFloat(), size.height + gap))
        }
    }
    Column(Modifier.fillMaxWidth().bringIntoViewRequester(requester).onSizeChanged { size = it }
        .onFocusChanged { focused = it.hasFocus }.focusGroup(),
        verticalArrangement = Arrangement.spacedBy(spacing), content = content)
}

@Composable
internal fun Actions(content: @Composable FlowRowScope.() -> Unit) {
    FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
        verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
}

@Composable
internal fun Decision(
    title: String, action: String, dismiss: () -> Unit, confirm: () -> Unit,
    enabled: Boolean = true, danger: Boolean = false, icon: Int = R.drawable.ic_notice,
    dismissLabel: String = stringResource(R.string.cancel),
    status: (@Composable () -> Unit)? = null,
    gull: GullPose? = null,
    compactHeader: Boolean = false,
    confirmation: (@Composable () -> Unit)? = null,
    description: @Composable ColumnScope.() -> Unit,
) {
    ChirpDialog(dismiss, {
        if (status == null) Text(title)
        else FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.Start),
            verticalArrangement = Arrangement.spacedBy(6.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Text(title)
            status()
        }
    },
        text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp), content = description) },
        confirmButton = {
            Button(confirm, enabled = enabled, shape = RoundedCornerShape(14.dp),
                colors = when {
                    danger -> ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error,
                        contentColor = MaterialTheme.colorScheme.onError,
                        disabledContentColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .76f))
                    confirmation != null -> ButtonDefaults.buttonColors(
                        disabledContentColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .76f))
                    else -> ButtonDefaults.buttonColors()
                }) { Text(action) }
        },
        dismissButton = { TextButton(dismiss) { Text(dismissLabel) } },
        icon = icon, destructive = danger, gull = gull, compactHeader = compactHeader || status != null,
        confirmation = confirmation)
}

@Composable
internal fun ConfirmationDeadline(remaining: Long, stale: Boolean = false, confirm: Boolean = false) {
    val colors = MaterialTheme.colorScheme
    if (remaining <= 0L || stale) {
        Text(stringResource(if (remaining <= 0L) R.string.expired_confirmation else R.string.admin_target_changed),
            Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodyMedium, color = colors.error)
        return
    }
    // Keep ticking seconds outside a live region. Announce the change to expired once.
    val urgent = remaining <= 30
    StatusPill(
        text = stringResource(if (confirm) R.string.confirm_window else R.string.expires_in, clockDuration(remaining)),
        tone = if (urgent) ChirpTone.Amber else ChirpTone.Blue,
        icon = R.drawable.ic_clock,
    )
}

@Composable
internal fun ReadOnlyDialog(title: String, dismiss: () -> Unit, icon: Int = R.drawable.ic_info,
                            gull: GullPose? = null, compactHeader: Boolean = false,
                            dismissLabel: String = stringResource(R.string.close),
                            body: @Composable ColumnScope.() -> Unit) {
    ChirpDialog(dismiss, { Text(title) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), content = body)
    }, confirmButton = { TextButton(dismiss) { Text(dismissLabel) } }, icon = icon, gull = gull,
        compactHeader = compactHeader)
}

@Composable
internal fun wallSeconds(deadline: Long): Long {
    val owner = LocalLifecycleOwner.current
    val now by produceState(nowSeconds(), owner, deadline) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                value = nowSeconds()
                delay((deadline - value).takeIf { it > 0 }?.coerceAtMost(30L)?.times(1000L) ?: 30_000L)
            }
        }
    }
    return now
}

@Composable
internal fun MaintenanceNotice(window: Maintenance) {
    if (!window.active) return
    val title = stringResource(R.string.maintenance)
    val message = if (window.awaitingEnd(wallSeconds(window.deadlineAt))) stringResource(R.string.maintenance_overdue)
        else stringResource(R.string.maintenance_detail, localTime(window.deadlineAt))
    if (!compactWindowHeight() && LocalDensity.current.fontScale <= 1.4f) {
        Banner(title, message, R.drawable.ic_tune, warning = true)
        return
    }
    var expanded by remember(window.revision) { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    Surface({ expanded = true }, Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.medium,
        color = colors.tertiaryContainer, contentColor = colors.onTertiaryContainer,
        border = if (LocalChirpPalette.current.highContrast) BorderStroke(1.dp, LocalChirpTones.current.amber.border) else null) {
        Row(Modifier.heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Glyph(R.drawable.ic_tune)
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
            Glyph(R.drawable.ic_chevron, label = stringResource(R.string.maintenance_details))
        }
    }
    if (expanded) ReadOnlyDialog(title, { expanded = false }, R.drawable.ic_tune) { Text(message) }
}

@Composable
internal fun secondsUntil(end: Long): Long {
    var now by remember(end) { mutableLongStateOf(android.os.SystemClock.elapsedRealtime()) }
    androidx.lifecycle.compose.LifecycleResumeEffect(end) {
        now = android.os.SystemClock.elapsedRealtime()
        onPauseOrDispose {}
    }
    LaunchedEffect(end) {
        while (now < end) { delay(500); now = android.os.SystemClock.elapsedRealtime() }
    }
    return ((end - now).coerceAtLeast(0) + 999) / 1000
}

internal fun clockDuration(seconds: Long) = "%d:%02d".format(java.util.Locale.ROOT, seconds / 60, seconds % 60)

@Composable
internal fun SettingsToggle(title: String, checked: Boolean, enabled: Boolean, change: (Boolean) -> Unit) {
    val view = LocalView.current
    Row(
        Modifier
            .fillMaxWidth()
            .clip(MaterialTheme.shapes.small)
            .toggleable(checked, enabled = enabled, role = Role.Switch) {
                view.chirpHaptic()
                change(it)
            }
            .heightIn(min = 48.dp)
            .padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f).padding(end = 12.dp),
            style = MaterialTheme.typography.titleMedium.copy(lineBreak = androidx.compose.ui.text.style.LineBreak.Heading),
            fontWeight = FontWeight.Medium)
        ChirpSwitch(checked = checked, enabled = enabled)
    }
}
