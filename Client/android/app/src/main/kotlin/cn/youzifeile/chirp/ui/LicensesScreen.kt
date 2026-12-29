@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package cn.youzifeile.chirp.ui

import android.content.res.AssetManager
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.LogEvent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal enum class LicenseBundle(@StringRes val label: Int, val assetPaths: List<String>) {
    Rust(R.string.license_rust, listOf("ThirdPartyNotices.txt")),
    LiveKit(
        R.string.license_livekit,
        listOf("licenses/livekit/LICENSE", "licenses/webrtc/LICENSE", "licenses/webrtc/PATENTS"),
    ),
    RNNoise(R.string.license_rnnoise, listOf("licenses/RNNoise-LICENSE.txt")),
    Android(R.string.license_android, listOf("licenses/AndroidNotices.txt")),
}

internal fun paginateLicenseText(text: String, maxChars: Int = 3200): List<String> {
    if (text.isEmpty()) return emptyList()
    val limit = maxChars.coerceAtLeast(256)
    val pages = mutableListOf<String>()
    var start = 0
    while (start < text.length) {
        var end = minOf(start + limit, text.length)
        if (end < text.length) {
            val newline = text.lastIndexOf('\n', end - 1)
            if (newline >= start) end = newline + 1
            else if (Character.isHighSurrogate(text[end - 1])) end--
        }
        pages += text.substring(start, end)
        start = end
    }
    return pages
}

internal fun readLicenseBundle(assets: AssetManager, bundle: LicenseBundle): String =
    bundle.assetPaths.joinToString("\n\n" + "─".repeat(40) + "\n\n") { path ->
        assets.open(path).bufferedReader(Charsets.UTF_8).use { it.readText().trimEnd() }
    }

@Composable
internal fun LicensesScreen(back: () -> Unit) {
    LogScreen(LogEvent.licenses)
    val context = LocalContext.current
    var selected by remember { mutableStateOf(LicenseBundle.Rust) }
    var pages by remember { mutableStateOf<List<String>>(emptyList()) }
    var index by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }

    LaunchedEffect(selected) {
        loading = true
        failed = false
        index = 0
        val loaded = withContext(Dispatchers.IO) {
            runCatching { paginateLicenseText(readLicenseBundle(context.assets, selected)) }
        }
        pages = loaded.getOrDefault(emptyList())
        failed = loaded.isFailure || pages.isEmpty()
        loading = false
    }

    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    val needle = query.trim()
    var matches by remember(pages, needle) { mutableStateOf<List<Int>?>(null) }
    LaunchedEffect(pages, needle) {
        if (needle.isEmpty()) return@LaunchedEffect
        val requested = pages
        matches = withContext(Dispatchers.Default) {
            requested.indices.filter { requested[it].contains(needle, ignoreCase = true) }
        }
    }
    val pageNumbers = if (needle.isEmpty()) pages.indices.toList() else matches.orEmpty()
    val position = index.coerceIn(0, pageNumbers.lastIndex.coerceAtLeast(0))
    val page = pageNumbers.getOrNull(position)
    val closeSearch = {
        index = page ?: 0
        searching = false
        query = ""
    }
    BackHandler(searching, closeSearch)
    val colors = MaterialTheme.colorScheme
    val bottom = floatingBottomPadding()
    FormPane {
        Scaffold(
            contentWindowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
            topBar = {
                ScreenBar(stringResource(R.string.open_source_licenses), if (searching) closeSearch else back,
                    subtitle = if (searching) stringResource(selected.label) else null,
                    actions = {
                        if (!searching) IconButton({ searching = true }) {
                            Glyph(R.drawable.ic_search, label = stringResource(R.string.license_search))
                        }
                    })
            },
        ) { padding ->
            PageContent(padding, null) {
                Column(Modifier.widthIn(max = 664.dp).fillMaxSize().padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = bottom + 12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (searching) {
                        SearchField(query, stringResource(R.string.license_search), autoFocus = true) {
                            query = it
                            index = 0
                        }
                    } else {
                        Column(Modifier.fillMaxWidth().selectableGroup(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            LicenseBundle.entries.chunked(2).forEach { row ->
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    row.forEach { bundle ->
                                        val active = selected == bundle
                                        Surface(
                                            modifier = Modifier.weight(1f),
                                            shape = RoundedCornerShape(14.dp),
                                            color = if (active) colors.primaryContainer else colors.surfaceContainerLow,
                                            contentColor = if (active) colors.onPrimaryContainer else colors.onSurfaceVariant,
                                            border = if (active) BorderStroke(1.dp, colors.primary) else LocalChirpPalette.current.cardBorder,
                                        ) {
                                            Row(
                                                Modifier.selectable(active, role = Role.RadioButton) {
                                                    if (selected != bundle) {
                                                        loading = true
                                                        selected = bundle
                                                    }
                                                }.heightIn(min = 48.dp).padding(horizontal = 8.dp, vertical = 6.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                                            ) {
                                                if (active) Glyph(R.drawable.ic_check, Modifier.size(17.dp))
                                                Text(stringResource(bundle.label), style = MaterialTheme.typography.labelLarge)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    when {
                        loading || needle.isNotEmpty() && matches == null -> LinearProgressIndicator(Modifier.fillMaxWidth())
                        failed -> Notice(stringResource(R.string.license_unavailable),
                            Modifier.semantics { liveRegion = LiveRegionMode.Polite }, isError = true)
                        page == null -> {
                            EmptyState(stringResource(R.string.license_no_results),
                                stringResource(R.string.license_no_results_hint), GullPose.Search)
                            ChirpSoftButton({ query = ""; index = 0 }, Modifier.align(Alignment.CenterHorizontally)) {
                                Text(stringResource(R.string.clear_search))
                            }
                        }
                        else -> {
                            Surface(Modifier.fillMaxWidth().weight(1f), shape = MaterialTheme.shapes.large,
                                color = colors.surfaceContainerLow, border = LocalChirpPalette.current.cardBorder) {
                                key(selected, page, needle) { LicensePage(pages[page], needle) }
                            }
                            if (pages.size > 1 || needle.isNotEmpty()) {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically) {
                                    ChirpSoftButton({ index = position - 1 }, enabled = position > 0) {
                                        Glyph(R.drawable.ic_back, Modifier.size(17.dp))
                                        Spacer(Modifier.width(6.dp))
                                        Text(stringResource(R.string.license_previous))
                                    }
                                    Column(Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                                        horizontalAlignment = Alignment.CenterHorizontally) {
                                        Text(if (needle.isEmpty()) stringResource(R.string.license_page, page + 1, pages.size)
                                            else stringResource(R.string.license_match_pages, position + 1, pageNumbers.size),
                                            style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"),
                                            color = colors.primary)
                                    }
                                    ChirpSoftButton({ index = position + 1 }, enabled = position < pageNumbers.lastIndex) {
                                        Text(stringResource(R.string.license_next))
                                        Spacer(Modifier.width(6.dp))
                                        Glyph(R.drawable.ic_forward, Modifier.size(17.dp))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LicensePage(source: String, needle: String) {
    val highlight = LocalChirpTones.current.amber
    // Drop desktop centering space in the reader only. The bundled notices and page boundaries stay unchanged.
    val text = remember(source) { readableLicenseText(source) }
    val styled = remember(text, needle, highlight) {
        buildAnnotatedString {
            append(text)
            val lines = text.lines()
            var offset = 0
            for ((i, line) in lines.withIndex()) {
                val end = offset + line.length
                val next = lines.getOrNull(i + 1).orEmpty()
                if (line.isNotBlank() && (line.endsWith("third-party notices") ||
                        next.startsWith("License: ") || next.startsWith("Authors: ") ||
                        line == "Apache License" || line == "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION")) {
                    addStyle(SpanStyle(fontWeight = FontWeight.Bold), offset, end)
                }
                offset = end + 1
            }
            if (needle.isNotEmpty()) {
                var start = text.indexOf(needle, ignoreCase = true)
                val emphasis = SpanStyle(color = highlight.ink, background = highlight.container, fontWeight = FontWeight.Bold)
                while (start >= 0) {
                    addStyle(emphasis, start, start + needle.length)
                    start = text.indexOf(needle, start + needle.length, ignoreCase = true)
                }
            }
        }
    }
    val scroll = rememberScrollState()
    var firstHit by remember(text, needle) { mutableIntStateOf(0) }
    LaunchedEffect(firstHit) { scroll.scrollTo(firstHit) }
    Column(Modifier.padding(horizontal = 18.dp, vertical = 16.dp)
        .dialogScroll(MaterialTheme.colorScheme.surfaceContainerLow, scroll)) {
        SelectionContainer {
            Text(styled, style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 23.sp),
                onTextLayout = { layout ->
                    if (needle.isNotEmpty()) {
                        val pos = text.indexOf(needle, ignoreCase = true)
                        if (pos >= 0) firstHit = layout.getLineTop((layout.getLineForOffset(pos) - 2).coerceAtLeast(0)).toInt()
                    }
                })
        }
    }
}

// Keep paragraph boundaries, numbered clauses, lists and source code intact. Prose that
// was hard-wrapped to a desktop column can flow to the actual width of the phone instead.
internal fun readableLicenseText(source: String): String = buildString {
    var previous = ""
    for (line in source.lineSequence()) {
        val content = line.trim()
        val prefix = line.length - line.trimStart().length
        val prior = previous.trimStart()
        val continued = prior.length >= 50 && prefix == previous.length - prior.length &&
            !prior.contains("://") && !content.startsWith("http") &&
            previous.lastOrNull()?.let { it.isLetterOrDigit() || it == ',' || it == ')' } == true &&
            (content.firstOrNull()?.isLowerCase() == true ||
                content.length > 20 && prior.none(Char::isLowerCase) && content.none(Char::isLowerCase) &&
                    content.any(Char::isUpperCase) && content.first() !in "-*0123456789")
        if (isNotEmpty()) append(if (continued) ' ' else '\n')
        append(if (continued || prefix >= 12) content else line.trimEnd())
        previous = line.trimEnd()
    }
}.trim()
