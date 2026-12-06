package cn.youzifeile.chirp.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.Directory
import cn.youzifeile.chirp.data.Profile
import cn.youzifeile.chirp.data.RoomInfo
import cn.youzifeile.chirp.media.CallPhase
import cn.youzifeile.chirp.media.CallState

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DirectoryScreen(
    directory: Directory?,
    call: CallState,
    openRoom: (String) -> Unit,
    openAccount: () -> Unit,
    selected: String?,
    initialSyncFailed: Boolean = false,
    account: Profile? = null,
    loadAvatar: (suspend (Profile) -> android.graphics.Bitmap?)? = null,
) {
    val bar = TopAppBarDefaults.pinnedScrollBehavior()
    val rooms = directory?.rooms.orEmpty()
    val profileMap = remember(directory?.members) { directory?.members.orEmpty().associateBy(Profile::id) }
    Scaffold(
        modifier = Modifier.nestedScroll(bar.nestedScrollConnection),
        topBar = { DirectoryBar(bar, openAccount, account, loadAvatar) },
    ) { insets ->
        Box(Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets), contentAlignment = Alignment.TopCenter) {
            LazyColumn(
                Modifier.widthIn(max = 680.dp).fillMaxSize(),
                contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item { DirectoryIntro() }
                if (initialSyncFailed) {
                    item {
                        EmptyState(
                            R.drawable.ic_link,
                            stringResource(R.string.directory_retry_title),
                            stringResource(R.string.directory_retry_detail),
                        )
                    }
                } else if (directory == null) {
                    item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                    item { Text(stringResource(R.string.room_loading), Modifier.padding(16.dp)) }
                } else {
                    val loading = !directory.fresh && rooms.firstOrNull()?.mediaStatus == "loading"
                    if (loading) item {
                        LinearProgressIndicator(Modifier.fillMaxWidth())
                    } else if (!directory.fresh) item {
                        Notice(stringResource(R.string.room_list_stale_help), icon = R.drawable.ic_link)
                    }
                    if (rooms.isEmpty()) item {
                        EmptyState(
                            R.drawable.ic_waveform,
                            stringResource(R.string.directory_empty),
                            stringResource(R.string.directory_empty_detail),
                        )
                    } else {
                        if (!loading) item {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    stringResource(R.string.room_select),
                                    Modifier.weight(1f).semantics { heading() },
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Surface(shape = CircleShape, color = MaterialTheme.colorScheme.secondaryContainer) {
                                    Text(
                                        pluralStringResource(R.plurals.room_count, rooms.size, rooms.size),
                                        Modifier.padding(horizontal = 11.dp, vertical = 4.dp),
                                        maxLines = 1,
                                        style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                                    )
                                }
                            }
                        }
                        items(rooms, key = RoomInfo::id) { room ->
                            DirectoryRoom(
                                room = room,
                                fresh = directory.fresh,
                                isSelected = room.id == selected,
                                call = call.takeIf { it.room?.id == room.id },
                                profiles = profileMap,
                                loadAvatar = loadAvatar,
                                open = { openRoom(room.id) },
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DirectoryBar(
    scrollBehavior: TopAppBarScrollBehavior,
    openAccount: () -> Unit,
    account: Profile?,
    loadAvatar: (suspend (Profile) -> android.graphics.Bitmap?)?,
) {
    val colors = MaterialTheme.colorScheme
    val accountLabel = stringResource(R.string.account)
    CenterAlignedTopAppBar(
        title = {
            Text(
                stringResource(R.string.rooms),
                Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        navigationIcon = {
            Row(
                Modifier.padding(horizontal = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(9.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ChirpAppIcon()
                Text(
                    stringResource(R.string.app_name),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
            }
        },
        actions = {
            if (account != null) {
                IconButton(
                    onClick = openAccount,
                    modifier = Modifier.padding(end = 6.dp).semantics { contentDescription = accountLabel },
                ) {
                    Avatar(account.id, account.name, account, loadAvatar, size = 32.dp, padded = false)
                }
            } else {
                FilledTonalIconButton(
                    onClick = openAccount,
                    modifier = Modifier.padding(end = 8.dp),
                    colors = IconButtonDefaults.filledTonalIconButtonColors(
                        containerColor = colors.secondaryContainer,
                        contentColor = colors.primary,
                    ),
                ) {
                    Glyph(R.drawable.ic_account, label = accountLabel)
                }
            }
        },
        colors = TopAppBarDefaults.topAppBarColors(
            containerColor = colors.surface,
            scrolledContainerColor = colors.surfaceContainer,
        ),
        expandedHeight = if (compactWindowHeight()) 48.dp else TopAppBarDefaults.TopAppBarExpandedHeight,
        scrollBehavior = scrollBehavior,
    )
}

@Composable
private fun DirectoryIntro() {
    val colors = MaterialTheme.colorScheme
    val shape = RoundedCornerShape(26.dp)
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = shape,
        color = colors.surfaceContainerLow,
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(
                    Brush.horizontalGradient(
                        listOf(colors.surfaceContainerLow, colors.primaryContainer.copy(alpha = .62f)),
                    ),
                ),
        ) {
            if (LocalDensity.current.fontScale <= 1.35f) {
                SignalArtwork(
                    Modifier.matchParentSize(),
                    ink = colors.primary,
                    accent = colors.tertiary,
                    trailing = true,
                    emphasis = .22f,
                )
            }
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Spacer(Modifier.size(width = 18.dp, height = 3.dp).background(colors.primary, CircleShape))
                    Text(
                        stringResource(R.string.rooms_intro_eyebrow),
                        color = colors.primary,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        letterSpacing = 1.sp,
                    )
                }
                Text(
                    stringResource(R.string.rooms_intro),
                    Modifier.semantics { heading() },
                    style = MaterialTheme.typography.headlineMedium,
                )
                Text(
                    stringResource(R.string.rooms_intro_body),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.onSurfaceVariant,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DirectoryRoom(
    room: RoomInfo,
    fresh: Boolean,
    isSelected: Boolean,
    call: CallState?,
    profiles: Map<String, Profile>,
    loadAvatar: (suspend (Profile) -> android.graphics.Bitmap?)?,
    open: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val people = room.participants
    val online = fresh && !people.isNullOrEmpty()
    val inCall = call != null
    val summary = when {
        !fresh && room.mediaStatus == "loading" -> stringResource(R.string.room_loading)
        !fresh -> stringResource(R.string.room_stale)
        people == null -> stringResource(R.string.room_unavailable)
        people.isEmpty() -> stringResource(R.string.room_quiet)
        else -> pluralStringResource(R.plurals.people_online, people.size, people.size)
    }
    val names = if (fresh) people.orEmpty().take(4).joinToString(" · ") { it.name } else ""
    val status = listOfNotNull(call?.status(), summary).joinToString(" · ")
    val locked = room.passwordRequired
    val type = stringResource(if (locked) R.string.room_kind_locked else R.string.room_kind_open)
    val icon = if (locked) R.drawable.ic_lock else R.drawable.ic_waveform
    val targetFill = when {
        inCall -> colors.primaryContainer
        isSelected -> colors.secondaryContainer
        else -> colors.surfaceContainerLow
    }
    val fill by animateColorAsState(targetFill, animationSpec = tween(180), label = "Room card container")
    val badgeFill = when {
        inCall -> colors.primary
        online -> colors.primaryContainer
        else -> colors.surfaceContainer
    }
    val badgeInk = when {
        inCall -> colors.onPrimary
        online -> colors.primary
        else -> colors.onSurfaceVariant
    }
    val someoneSpeaking = inCall && call.members.any { it.speaking && it.microphoneEnabled == true } &&
        call.phase == CallPhase.Connected && !call.held

    Surface(
        onClick = open,
        modifier = Modifier.fillMaxWidth().semantics {
            role = Role.Button
            selected = isSelected
        },
        shape = MaterialTheme.shapes.large,
        color = fill,
        border = when {
            inCall -> BorderStroke(1.5.dp, colors.primary.copy(alpha = .55f))
            isSelected -> BorderStroke(1.dp, colors.primary.copy(alpha = .40f))
            else -> null
        },
    ) {
        Column(Modifier.fillMaxWidth().padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                Surface(shape = RoundedCornerShape(16.dp), color = badgeFill, contentColor = badgeInk) {
                    if (someoneSpeaking) {
                        SpeechSignal(badgeInk, Modifier.padding(11.dp).size(22.dp))
                    } else {
                        Glyph(icon, Modifier.padding(11.dp).size(22.dp))
                    }
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        room.title(),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.onSurface,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(type, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                }
                Surface(
                    shape = CircleShape,
                    color = if (inCall) colors.primary.copy(alpha = .14f) else colors.surfaceContainer,
                    contentColor = if (inCall || online) colors.primary else colors.onSurfaceVariant,
                ) {
                    Glyph(R.drawable.ic_chevron, Modifier.padding(7.dp).size(18.dp))
                }
            }
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (online) {
                    AvatarStack(
                        members = people.map { it.id to it.name },
                        profiles = profiles,
                        load = loadAvatar,
                        cutoutColor = fill,
                    )
                }
                FlowRow(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (inCall || online) {
                        Surface(
                            shape = CircleShape,
                            color = if (inCall) colors.primary else colors.secondaryContainer,
                            contentColor = if (inCall) colors.onPrimary else colors.primary,
                        ) {
                            Text(
                                status,
                                Modifier.padding(horizontal = 9.dp, vertical = 3.dp),
                                style = MaterialTheme.typography.labelMedium,
                            )
                        }
                    } else {
                        Text(status, style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
                    }
                    if (names.isNotEmpty()) {
                        Text(
                            names,
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun ReturnToCall(
    call: CallState,
    onClick: () -> Unit,
    onToggleMic: (() -> Unit)? = null,
) {
    val room = call.room ?: return
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    val ready = call.phase == CallPhase.Connected && !call.held && !call.trust.pending
    val canToggleMic = onToggleMic != null && (call.micRequested || (ready && !call.micChanging))
    Box(
        Modifier
            .fillMaxWidth()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
            .padding(horizontal = 16.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            modifier = Modifier.widthIn(max = 640.dp).fillMaxWidth(),
            shape = RoundedCornerShape(28.dp),
            color = colors.primaryContainer,
            contentColor = colors.onPrimaryContainer,
            shadowElevation = 3.dp,
        ) {
            Row(
                Modifier.fillMaxWidth().padding(start = 8.dp, end = 10.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Surface(
                    onClick = onClick,
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(22.dp),
                    color = colors.primaryContainer,
                    contentColor = colors.onPrimaryContainer,
                ) {
                    Row(
                        Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = colors.primary,
                            contentColor = colors.onPrimary,
                        ) {
                            if (call.members.any { it.speaking && it.microphoneEnabled == true } &&
                                call.phase == CallPhase.Connected && !call.held
                            ) {
                                SpeechSignal(LocalContentColor.current, Modifier.padding(9.dp).size(20.dp))
                            } else {
                                Glyph(R.drawable.ic_waveform_filled, Modifier.padding(9.dp).size(20.dp))
                            }
                        }
                        Column(Modifier.weight(1f)) {
                            Text(
                                room.title(),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                call.status(),
                                style = MaterialTheme.typography.labelMedium,
                                color = colors.primary,
                            )
                        }
                        Glyph(
                            R.drawable.ic_chevron,
                            Modifier.size(18.dp),
                            label = stringResource(R.string.return_room_status, room.title(), call.status()),
                            tint = colors.primary,
                        )
                    }
                }
                if (onToggleMic != null) {
                    FilledIconButton(
                        onClick = {
                            view.chirpHaptic(confirm = true)
                            onToggleMic()
                        },
                        enabled = canToggleMic,
                        colors = IconButtonDefaults.filledIconButtonColors(
                            containerColor = if (call.micOn) colors.primary else colors.surfaceContainerLow,
                            contentColor = if (call.micOn) colors.onPrimary else colors.onSurface,
                        ),
                    ) {
                        Glyph(
                            if (call.micOn) R.drawable.ic_mic else R.drawable.ic_mic_off,
                            Modifier.size(20.dp),
                            label = stringResource(
                                when {
                                    call.micRequested -> R.string.mute_mic
                                    call.micChanging -> R.string.mic_changing
                                    else -> R.string.enable_mic
                                },
                            ),
                        )
                    }
                }
            }
        }
    }
}
