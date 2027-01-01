@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.icu.text.ListFormatter
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first

/** The directory and the ongoing call bar open the same screen, even during admission. */
internal val CallState.returnLabel: Int get() = when {
    phase == CallPhase.Leaving -> departure?.status?.label ?: phaseLabel
    !chatVisible -> R.string.entry_joining
    else -> R.string.return_to_call
}

// The directory describes the room. The bottom strip carries the action to return.
private val CallState.directoryStatus: Int get() = when {
    phase == CallPhase.Leaving -> phaseLabel
    held && resumingAudio -> R.string.resuming_audio
    !chatVisible && admitted -> R.string.directory_admitted
    !chatVisible && !held -> R.string.directory_applying
    !live -> phaseLabel
    else -> R.string.return_to_call
}

@Composable
internal fun Rooms(
    state: MainState, call: CallState, model: MainViewModel,
    selection: MutableState<String?> = remember { mutableStateOf(null) },
    manage: (() -> Unit)? = null, returnToCall: () -> Unit,
) {
    val user = state.signed ?: return
    val rooms = user.lobby.rooms
    LogScreen(LogEvent.rooms)
    var id by selection
    fun select(value: String?) {
        if (id != value) model.roomSelection(state.sessionId, value)
        id = value
    }
    val activeID = call.room?.id.takeUnless { call.needsExitCheck }
    val ordered = remember(rooms, activeID) {
        val featured = rooms.firstOrNull { it.id == activeID } ?: rooms.firstOrNull { it.isDefault }
        if (featured == null || featured == rooms.firstOrNull()) rooms
        else listOf(featured) + rooms.filterNot { it.id == featured.id }
    }
    val selected = rooms.firstOrNull { it.id == id }
    if (selected == null && id != null) SideEffect { select(null) }
    val listState = rememberLazyListState()
    var searching by remember(state.sessionId) { mutableStateOf(false) }
    var query by remember(state.sessionId) { mutableStateOf("") }
    val needle = query.trim()
    val defaultName = stringResource(R.string.default_room)
    val results = remember(ordered, needle, defaultName) {
        if (needle.isEmpty()) ordered
        else ordered.filter { room ->
            val title = if (room.usesDefaultTitle) defaultName else room.name
            title.contains(needle, ignoreCase = true) || room.description.contains(needle, ignoreCase = true) ||
                room.members.any { it.name.contains(needle, ignoreCase = true) }
        }
    }
    val closeSearch = { searching = false; query = "" }
    BackHandler(searching && id == null, closeSearch)
    LaunchedEffect(searching, needle) { if (searching) listState.scrollToItem(0) }
    val clear = { select(null) }
    BackHandler(id != null, clear)
    AdaptivePair(showDetail = selected != null, leading = { split ->
        val bottomPadding = floatingBottomPadding() + 24.dp
        Scaffold(
            contentWindowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
            topBar = {
                Column {
                    ScreenBar(
                        stringResource(R.string.rooms_tab),
                        subtitle = state.site?.authority,
                        largeTitle = true,
                        actions = {
                            if (!searching && rooms.isNotEmpty()) {
                                StatusPill(pluralStringResource(R.plurals.room_count, rooms.size, rooms.size), ChirpTone.Neutral)
                            }
                            if (!searching && rooms.size >= 3) {
                                IconButton({ searching = true }) {
                                    Glyph(R.drawable.ic_search, Modifier.size(22.dp), label = stringResource(R.string.search_rooms))
                                }
                            }
                            val refreshing = state.busy == Operation.RefreshingRooms
                            // Keep Search and the room count still while refresh is in progress.
                            val busyLabel = stringResource(R.string.refreshing_short)
                            val busyWidth = rememberTextMeasurer().measure(
                                busyLabel, MaterialTheme.typography.labelLarge, maxLines = 1,
                            ).size.width
                            val horizontalPadding = 10.dp
                            val iconWidth = 16.dp
                            val gap = 4.dp
                            TextButton(
                                onClick = model::refreshRooms,
                                modifier = Modifier.widthIn(min = with(LocalDensity.current) {
                                    busyWidth.toDp() + horizontalPadding * 2 + iconWidth + gap
                                }),
                                enabled = !state.blocking,
                                contentPadding = PaddingValues(horizontal = horizontalPadding, vertical = 6.dp),
                            ) {
                                if (refreshing) CircularProgressIndicator(Modifier.size(iconWidth),
                                    strokeWidth = 2.dp, trackColor = MaterialTheme.colorScheme.primary.copy(alpha = .18f))
                                else Glyph(R.drawable.ic_refresh, Modifier.size(iconWidth))
                                Spacer(Modifier.width(gap))
                                if (refreshing) {
                                    Text(busyLabel,
                                        Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                                        color = MaterialTheme.colorScheme.primary)
                                } else Text(stringResource(R.string.refresh))
                            }
                        },
                    )
                    if (searching) Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) {
                            SearchField(query, stringResource(R.string.search_rooms_hint), autoFocus = true) { query = it }
                        }
                        TextButton(closeSearch, Modifier.heightIn(min = 48.dp)) { Text(stringResource(R.string.close_search)) }
                    }
                }
            },
        ) { padding ->
            val featuredRoom = results.firstOrNull()?.takeUnless { searching }
            val moreRooms = remember(results, searching) { if (searching) results else results.drop(1) }
            LazyColumn(
                Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding().clipToBounds(),
                state = listState,
                contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, bottomPadding),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (state.maintenance.active) item("maintenance") { MaintenanceNotice(state.maintenance) }
                if (call.phase == CallPhase.Idle && call.needsExitCheck) item("previous_exit") {
                    Note(R.drawable.ic_notice, stringResource(checkNotNull(call.departure).status.label),
                        color = LocalChirpTones.current.amber.ink)
                }
                if (searching && results.isEmpty()) item("no_results") {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                        EmptyState(stringResource(R.string.no_rooms_found), stringResource(R.string.no_rooms_hint), GullPose.Search)
                        ChirpSoftButton({ query = "" }) { Text(stringResource(R.string.clear_search)) }
                    }
                } else if (rooms.isEmpty()) item("empty") {
                    val create = manage?.takeIf { user.admin }
                    Column(
                        Modifier.fillParentMaxHeight(.86f),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        EmptyState(
                            stringResource(R.string.rooms_empty),
                            stringResource(if (create != null) R.string.rooms_empty_admin else R.string.rooms_empty_member),
                            gull = GullPose.Music,
                        )
                        if (create != null) Button(create, shape = RoundedCornerShape(14.dp)) {
                            Text(stringResource(R.string.manage_rooms))
                        }
                    }
                }
                if (featuredRoom != null) item(key = "room_${featuredRoom.id}") {
                    val active = activeID == featuredRoom.id
                    FeaturedRoomCard(
                        room = featuredRoom,
                        state = state,
                        returnLabel = if (active) call.directoryStatus else null,
                        selected = split && featuredRoom == selected,
                    ) {
                        if (active) { clear(); returnToCall() } else select(featuredRoom.id)
                    }
                }
                if (moreRooms.isNotEmpty()) item(key = "more_rooms") {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        SettingsGroup(title = if (searching) stringResource(R.string.search_matches, moreRooms.size, rooms.size)
                            else stringResource(R.string.more_rooms)) {
                            moreRooms.forEachIndexed { index, room ->
                                if (index != 0) SettingsDivider(inset = 78.dp)
                                val active = activeID == room.id
                                CompactRoomRow(
                                    room = room,
                                    state = state,
                                    returnLabel = if (active) call.directoryStatus else null,
                                    selected = split && room == selected,
                                    search = needle,
                                ) {
                                    if (active) { clear(); returnToCall() } else select(room.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }, detail = { split ->
        if (!split) {
            // Keep the preview only for the lifetime of the exiting pane, at any animation scale.
            var lastSelected by remember(state.sessionId) { mutableStateOf(selected) }
            if (selected != null) SideEffect { lastSelected = selected }
            val current = selected ?: lastSelected
            if (current != null) key(current.id) {
                RoomDetail(current, state, call, model, clear) {
                    clear()
                    returnToCall()
                }
            }
        } else {
            DetailContent(
                targetState = selected?.id,
                depth = { if (it == null) 0 else 1 },
                label = "Room detail",
            ) { roomId ->
                val current = rooms.firstOrNull { it.id == roomId }
                if (current == null) Box(Modifier.fillMaxSize().safeDrawingPadding(), contentAlignment = Alignment.Center) {
                    EmptyState(
                        stringResource(R.string.select_room),
                        stringResource(R.string.room_preview_hint),
                        gull = GullPose.Friends,
                    )
                } else {
                    RoomDetail(current, state, call, model, clear) {
                        clear()
                        returnToCall()
                    }
                }
            }
        }
    })
}

@Composable
private fun RoomCover(
    room: LobbyRoom,
    status: String,
    active: Boolean = false,
    preview: Boolean = false,
    titleBelow: Boolean = false,
    showDescription: Boolean = false,
) {
    val palette = LocalChirpPalette.current
    val access = stringResource(if (room.passwordRequired) R.string.password_present else R.string.no_password)
    val label = if (room.isDefault) stringResource(R.string.default_room_label) + " · " + access else access
    CoastalRoomBanner(
        scene = coastSceneFor(room.id),
        minHeight = when {
            titleBelow -> 116.dp
            preview -> 164.dp
            else -> 152.dp
        },
    ) {
        Surface(
            shape = CircleShape,
            color = palette.glassOverlay,
            contentColor = Color.White,
            border = BorderStroke(0.5.dp, palette.glassRim),
        ) {
            Row(
                Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Glyph(if (room.passwordRequired) R.drawable.ic_lock else R.drawable.ic_waveform, Modifier.size(13.dp))
                Text(label, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (!titleBelow) {
            Text(
                room.title(),
                Modifier.semantics { heading() },
                style = MaterialTheme.typography.headlineSmall,
                color = Color.White,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (showDescription && room.description.isNotBlank()) Text(
            room.description,
            style = MaterialTheme.typography.bodyMedium,
            color = Color.White.copy(alpha = .94f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Glyph(if (active) R.drawable.ic_waveform else R.drawable.ic_group_outlined, Modifier.size(15.dp),
                tint = Color.White.copy(alpha = .92f))
            Text(
                status,
                Modifier.weight(1f, fill = false),
                style = if (titleBelow) MaterialTheme.typography.titleMedium else MaterialTheme.typography.labelLarge,
                color = Color.White.copy(alpha = .95f),
            )
        }
    }
}

/** Measure against the actual text column of CoastalRoomBanner, including its horizontal insets. */
@Composable
private fun BoxWithConstraintsScope.titleOverflowsCover(title: String): Boolean {
    val textWidth = with(LocalDensity.current) { (maxWidth * .64f - 28.dp).roundToPx() }
    return rememberTextMeasurer().measure(
        title,
        MaterialTheme.typography.headlineSmall,
        maxLines = 2,
        constraints = Constraints(maxWidth = textWidth.coerceAtLeast(1)),
    ).hasVisualOverflow
}

/** Keep the entire name visible without stretching the banner to the height of a long title. */
@Composable
private fun RoomPreviewCover(room: LobbyRoom) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val title = room.title()
        val titleBelow = titleOverflowsCover(title)
        val coverShape = RoundedCornerShape(24.dp)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.chirpShadow(coverShape, elevation = 4.dp).clip(coverShape)) {
                RoomCover(
                    room,
                    stringResource(R.string.people_waiting, room.members.size, room.waiting),
                    preview = true,
                    titleBelow = titleBelow,
                )
            }
            if (titleBelow) Text(title, Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun FeaturedRoomCard(
    room: LobbyRoom,
    state: MainState,
    returnLabel: Int?,
    selected: Boolean,
    open: () -> Unit,
) {
    val active = returnLabel != null
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val palette = LocalChirpPalette.current
    val shape = RoundedCornerShape(24.dp)
    val container = when {
        active -> lerp(colors.surfaceContainerLow, tones.mint.container, if (palette.dark) .46f else .52f)
        selected -> lerp(colors.surfaceContainerLow, colors.primaryContainer, .65f)
        else -> colors.surfaceContainerLow
    }
    val border = when {
        active -> BorderStroke(1.5.dp, tones.mint.ink)
        selected -> BorderStroke(1.5.dp, colors.primary)
        else -> palette.cardBorder
    }
    val status = when {
        returnLabel != null -> stringResource(returnLabel)
        state.maintenance.active -> stringResource(R.string.room_details)
        room.hasPlace -> stringResource(R.string.place_reserved)
        room.full -> stringResource(R.string.room_full)
        room.occupied == 0 -> stringResource(R.string.empty_room_title)
        else -> pluralStringResource(R.plurals.open_seats, 10 - room.occupied, 10 - room.occupied)
    }
    Surface(
        onClick = open,
        modifier = Modifier
            .fillMaxWidth()
            .chirpShadow(shape, elevation = if (palette.dark) 0.dp else 4.dp)
            .semantics { this.selected = selected },
        color = container,
        shape = shape,
        border = border,
    ) {
        Column {
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val separate = room.description.isNotBlank() && titleOverflowsCover(room.title())
                Column {
                    RoomCover(room, status, active = active, showDescription = !separate)
                    if (separate) Text(room.description, Modifier.padding(start = 16.dp, top = 14.dp, end = 16.dp),
                        style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (room.occupied > 0) SeatMeter(room)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    val people = room.members
                    if (people.isNotEmpty()) {
                        AvatarStack(
                            people.map { it.account to it.name },
                            state.signed?.profiles.orEmpty(),
                            state.images?.let { it::forDisplay },
                            container,
                        )
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        if (people.isNotEmpty()) {
                            val locale = LocalConfiguration.current.locales[0]
                            val names = remember(people, locale) {
                                if (locale.language == "zh") people.joinToString("、") { it.name }
                                else ListFormatter.getInstance(locale).format(people.map { it.name })
                            }
                            Text(names, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (room.occupied > 0) {
                            SeatLegend(room)
                        } else {
                            val help = if (room.description.isBlank() && !active && !state.maintenance.active)
                                stringResource(R.string.empty_room_hint) else stringResource(R.string.seats, 0)
                            Text(help, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                        }
                    }
                    if (room.full && (active || room.hasPlace || state.maintenance.active))
                        StatusPill(stringResource(R.string.room_full), ChirpTone.Amber)
                    Surface(color = if (active) tones.mint.container else colors.surfaceContainer, shape = CircleShape) {
                        Glyph(R.drawable.ic_chevron, Modifier.padding(7.dp).size(18.dp),
                            tint = if (active) tones.mint.ink else colors.primary)
                    }
                }
            }
        }
    }
}

@Composable
private fun highlightedMatch(text: String, search: String) = buildAnnotatedString {
    append(text)
    if (search.isEmpty()) return@buildAnnotatedString
    val color = MaterialTheme.colorScheme.primary
    var from = text.indexOf(search, ignoreCase = true)
    while (from >= 0) {
        addStyle(SpanStyle(color = color, fontWeight = FontWeight.Bold), from, from + search.length)
        from = text.indexOf(search, startIndex = from + search.length, ignoreCase = true)
    }
}

@Composable
private fun CompactRoomRow(
    room: LobbyRoom,
    state: MainState,
    returnLabel: Int?,
    selected: Boolean,
    search: String,
    open: () -> Unit,
) {
    val active = returnLabel != null
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val palette = LocalChirpPalette.current
    val rowBg = when {
        active -> lerp(colors.surfaceContainerLow, tones.mint.container, if (palette.dark) .42f else .46f)
        selected -> lerp(colors.surfaceContainerLow, colors.primaryContainer, .55f)
        else -> Color.Transparent
    }
    val cutout = if (rowBg == Color.Transparent) colors.surfaceContainerLow else rowBg
    val locale = LocalConfiguration.current.locales[0]
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(rowBg)
            .clickable(role = Role.Button, onClick = open)
            .semantics { this.selected = selected }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box {
            RoomThumbnail(coastSceneFor(room.id), size = 50.dp)
            if (room.passwordRequired || active) {
                Surface(
                    Modifier.align(Alignment.BottomEnd).offset(3.dp, 3.dp),
                    shape = CircleShape, color = LocalTidePainting.current.sea,
                    contentColor = Color.White,
                    border = if (palette.dark) BorderStroke(1.dp, Color.White.copy(alpha = .62f)) else BorderStroke(1.5.dp, cutout),
                ) {
                    Glyph(if (active) R.drawable.ic_waveform else R.drawable.ic_lock, Modifier.padding(5.dp).size(13.dp),
                        label = stringResource(if (active) R.string.return_to_call else R.string.password_present))
                }
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    highlightedMatch(room.title(), search),
                    Modifier.weight(1f, fill = false),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (room.isDefault) {
                    StatusPill(stringResource(R.string.default_room_label), ChirpTone.Neutral)
                }
            }
            when {
                search.isNotEmpty() && room.description.contains(search, true) && !room.title().contains(search, true) -> {
                    val start = room.description.indexOf(search, ignoreCase = true)
                    val excerpt = if (start > 6) "…" + room.description.substring(start) else room.description
                    Text(highlightedMatch(excerpt, search), style = MaterialTheme.typography.bodySmall,
                        color = colors.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                room.members.isNotEmpty() -> {
                    val people = remember(room.members, search) {
                        if (search.isEmpty()) room.members else room.members.sortedByDescending { it.name.contains(search, true) }
                    }
                    val names = remember(people, locale) { ListFormatter.getInstance(locale).format(people.map { it.name }) }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (search.isEmpty()) AvatarStack(
                            people.map { it.account to it.name },
                            state.signed?.profiles.orEmpty(),
                            state.images?.let { it::forDisplay },
                            cutout,
                        )
                        Text(
                            highlightedMatch(names, search),
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                room.description.isNotBlank() -> Text(
                    room.description,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                else -> Text(
                    stringResource(R.string.empty_room_title),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (room.full && (active || room.hasPlace)) {
                Text(
                    stringResource(R.string.room_full),
                    style = MaterialTheme.typography.labelSmall,
                    color = tones.amber.ink,
                )
            }
            if (room.waiting > 0) {
                val compactCount = !room.hasPlace && !room.full && !active && !state.maintenance.active
                Text(
                    if (compactCount) stringResource(R.string.occupied_breakdown,
                        room.occupied, room.members.size, room.waiting)
                    else stringResource(R.string.people_waiting, room.members.size, room.waiting),
                    style = MaterialTheme.typography.labelSmall,
                    color = colors.onSurfaceVariant,
                )
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            when {
                returnLabel != null -> StatusPill(stringResource(returnLabel), ChirpTone.Mint)
                state.maintenance.active -> Text(
                    stringResource(R.string.room_details), style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
                room.hasPlace -> StatusPill(stringResource(R.string.place_reserved), ChirpTone.Mint)
                room.full -> StatusPill(stringResource(R.string.room_full), ChirpTone.Amber)
                room.occupied > 0 && room.waiting == 0 -> StatusPill(stringResource(R.string.seats_short, room.occupied), ChirpTone.Blue)
            }
            Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = colors.onSurfaceVariant.copy(alpha = .72f))
        }
    }
}

@Composable
private fun SeatLegend(room: LobbyRoom) {
    val tones = LocalChirpTones.current
    FlowRow(Modifier.semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        @Composable
        fun count(color: Color, text: String) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Box(Modifier.size(7.dp).background(color, CircleShape))
                Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        count(tones.mint.ink, stringResource(R.string.in_room_count, room.members.size))
        if (room.waiting > 0) count(tones.amber.ink, stringResource(R.string.room_waiting_count, room.waiting))
    }
}

@Composable
private fun RoomOccupancy(room: LobbyRoom) {
    SectionHeading(
        stringResource(R.string.seats, room.occupied),
        trailing = if (room.waiting > 0) stringResource(R.string.waiting_included, room.waiting) else null,
    )
    SeatMeter(room)
}

@Composable
private fun SeatMeter(room: LobbyRoom) {
    val tones = LocalChirpTones.current
    Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        repeat(10) { index ->
            val fill = when {
                index < room.members.size -> tones.mint.ink
                index < room.occupied -> tones.amber.ink
                else -> MaterialTheme.colorScheme.let { colors ->
                    if (LocalChirpPalette.current.dark) lerp(colors.surfaceContainerHighest, colors.onSurface, .13f)
                    else colors.surfaceContainerHighest
                }
            }
            Box(Modifier.weight(1f).height(6.dp).background(fill, CircleShape))
        }
    }
}

@Composable
private fun RoomIntroduction(room: LobbyRoom) {
    val expanded = remember(room.id, room.description) { mutableStateOf(false) }
    var clipped by remember(room.id, room.description) { mutableStateOf(false) }
    Text(room.description, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = if (expanded.value) Int.MAX_VALUE else 3, overflow = TextOverflow.Ellipsis,
        onTextLayout = { if (!expanded.value) clipped = it.hasVisualOverflow })
    if (clipped) {
        TextButton({ expanded.value = !expanded.value }, contentPadding = PaddingValues(horizontal = 4.dp)) {
            Text(stringResource(if (expanded.value) R.string.collapse else R.string.show_introduction))
            Spacer(Modifier.width(4.dp))
            DisclosureArrow(expanded.value, tint = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
private fun JoinMicrophone(muted: Boolean) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        Glyph(if (muted) R.drawable.ic_mic_off else R.drawable.ic_mic,
            Modifier.size(17.dp), tint = MaterialTheme.colorScheme.primary)
        Detail(stringResource(if (muted) R.string.rejoin_muted else R.string.join_microphone))
    }
}

@Composable
private fun RoomDetail(
    room: LobbyRoom, state: MainState, call: CallState, model: MainViewModel, close: () -> Unit, returnToCall: () -> Unit,
) {
    val own = room.id == call.room?.id
    val switching = !own && call.room != null
    val available = room.canEnter(state.maintenance, call)
    val focus = LocalFocusManager.current
    val acceptsPassword = !call.needsExitCheck && !own && !state.maintenance.active &&
        room.passwordRequired && room.canRequestPlace
    val password = remember(state.sessionId, room.id, room.name, acceptsPassword, call.entryID, state.ticket) { TextFieldState() }
    var rejection by remember(password) { mutableStateOf<ClientFailure?>(null) }
    val denial = state.entryDenialFor(room.id, call)
    LaunchedEffect(password, denial, state.ticket) {
        if (denial != null) {
            rejection = denial
            model.consumeEntryDenial(state.ticket)
        }
    }
    LaunchedEffect(password, rejection) {
        if (rejection != null) {
            snapshotFlow { password.text }.drop(1).first()
            rejection = null
        }
    }
    DisposableEffect(password) {
        onDispose { password.edit { replace(0, length, "") } }
    }
    val destination = room.title()
    // Keep the destination distinct from the ongoing call shown just above the keyboard.
    // Reserve the compact layout from the start of the keyboard animation. The
    // first inset can arrive before Android reports a fully visible keyboard.
    val enteringPassword = acceptsPassword && (WindowInsets.isImeVisible ||
        WindowInsets.imeAnimationTarget.getBottom(LocalDensity.current) > 0)
    SettingsPage(stringResource(R.string.room_details), close,
        subtitle = if (enteringPassword) destination else null) {
        if (!enteringPassword) SelectionContainer {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                RoomPreviewCover(room)
                if (room.description.isNotBlank()) RoomIntroduction(room)
            }
        }
        if (state.maintenance.active) MaintenanceNotice(state.maintenance)
        SettingsCard {
            RoomOccupancy(room)
            when {
                call.needsExitCheck -> {
                    val exit = checkNotNull(call.departure)
                    Note(if (exit.status == ExitStatus.Unknown) R.drawable.ic_notice else R.drawable.ic_clock,
                        stringResource(exit.status.label), color = LocalChirpTones.current.amber.ink)
                    if (room.passwordRequired) Detail(stringResource(R.string.check_before_password))
                    else JoinMicrophone(room.id == exit.mutedRoom)
                    val label = if (room.passwordRequired) R.string.check_exit else R.string.check_exit_and_join
                    WideButton(stringResource(label), R.drawable.ic_refresh,
                        enabled = state.canJoin && room.canRequestPlace,
                        modifier = Modifier.semantics { stateDescription = destination }) {
                        model.checkExit(state.sessionId, room)
                    }
                }
                own -> WideButton(stringResource(call.returnLabel), R.drawable.ic_waveform, click = returnToCall)
                switching && !call.canSwitchRooms -> {
                    val leaving = call.phase == CallPhase.Leaving
                    if (leaving || call.admitted) {
                        val source = call.room.title()
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Note(R.drawable.ic_clock, stringResource(
                                if (leaving) R.string.exiting_named_room else R.string.connecting_named_room, source),
                                color = LocalChirpTones.current.amber.ink)
                            Detail(stringResource(if (leaving) R.string.switch_wait_for_release else R.string.switch_wait_for_audio))
                        }
                    } else Note(R.drawable.ic_notice, stringResource(R.string.finish_request_first))
                }
                else -> {
                    val valid = !room.passwordRequired || RoomInput.password(password.text)
                    val ready = state.canJoin && available && valid
                    val submit = {
                        if (ready) {
                            focus.clearFocus()
                            rejection = null
                            val value = password.text.toString()
                            password.edit { replace(0, length, "") }
                            val source = call.room?.let { current -> call.entryID?.let { Admission(current.id, it) } }
                            model.enter(state.sessionId, source, room, value)
                        }
                    }
                    FieldsWithActions {
                        if (room.passwordRequired && available) {
                            val invalid = password.text.isNotEmpty() && !valid
                            PasswordField(password, R.string.room_password, enabled = !state.blocking,
                                isError = invalid || rejection != null, onDone = submit)
                            val rejected = rejection
                            if (rejected != null) {
                                Text(errorMessage(rejected), Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                                    color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium)
                            } else if (invalid) {
                                val length = Character.codePointCount(password.text, 0, password.text.length)
                                Detail(stringResource(when {
                                    length < 8 -> R.string.room_password_minimum
                                    length > 128 -> R.string.room_password_maximum
                                    else -> R.string.join_password_hint
                                }), error = true)
                            } else if (password.text.isEmpty()) Detail(stringResource(R.string.room_password_length))
                        }
                        if (room.hasPlace) StatusPill(stringResource(R.string.place_reserved), ChirpTone.Mint, icon = R.drawable.ic_check)
                        else if (room.full && !state.maintenance.active) {
                            val tone = LocalChirpTones.current.amber
                            Surface(shape = MaterialTheme.shapes.medium, color = tone.container) {
                                Note(R.drawable.ic_group_outlined, stringResource(R.string.room_full_help),
                                    Modifier.fillMaxWidth().padding(12.dp), color = tone.ink)
                            }
                        }
                        if (available) JoinMicrophone(call.departure?.mutedRoom == room.id)
                        WideButton(stringResource(if (switching) R.string.switch_to_room else R.string.join_room),
                            if (switching) R.drawable.ic_swap_rooms else R.drawable.ic_waveform,
                            enabled = ready, modifier = Modifier.semantics { stateDescription = destination }, click = submit)
                    }
                }
            }
        }
        if (room.members.isNotEmpty()) SettingsGroup(stringResource(R.string.room_members)) {
            room.members.forEachIndexed { index, person ->
                if (index != 0) SettingsDivider(inset = 68.dp)
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    UserAvatar(state, person.account, size = 40)
                    Text(person.name, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        // The occupancy meter already reports zero. Leave the keyboard clear of a half-visible empty state.
        if (room.members.isEmpty() && !enteringPassword) SettingsCard {
            Column(
                Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                GullIllustration(GullPose.Friends, size = 72.dp)
                Text(stringResource(R.string.empty_room_title), style = MaterialTheme.typography.titleSmall)
                if (available && room.waiting == 0) {
                    Text(
                        stringResource(R.string.empty_room_hint),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
internal fun SwitchPrompt(next: RoomSwitch, state: MainState, call: CallState, model: MainViewModel) {
    val lobby = state.signed?.lobby
    val source = next.source.takeIf { it.room == call.room?.id && it.entry == call.entryID && call.canSwitchRooms }
    val reason = if (lobby == null) "GROUP_STATE_CHANGED" else next.invalidReason(source, lobby)
    Decision(stringResource(R.string.switch_confirm), stringResource(R.string.switch_and_leave), { model.cancelSwitch(next) }, { model.confirmSwitch(next) },
        enabled = reason == null && state.idle, danger = true, icon = R.drawable.ic_swap_rooms,
        dismissLabel = stringResource(if (reason == null) R.string.cancel_switch else R.string.return_and_check)) {
        val original = lobby?.rooms?.singleOrNull { it.id == next.source.room } ?: call.room
        if (original != null) Text(stringResource(R.string.switch_source, original.title()))
        Text(stringResource(R.string.switch_target, next.target.title()), style = MaterialTheme.typography.titleMedium)
        Note(R.drawable.ic_notice, stringResource(R.string.leave_effect))
        Text(stringResource(R.string.switch_effects))
        Note(R.drawable.ic_mic, stringResource(R.string.join_microphone), color = MaterialTheme.colorScheme.onSurface)
        if (reason != null) ErrorNote(reason)
    }
}
