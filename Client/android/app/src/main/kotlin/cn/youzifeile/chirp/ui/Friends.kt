@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package cn.youzifeile.chirp.ui

import android.content.res.Resources
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*

internal fun Resources.friendSummary(friends: Int, devices: Int): String =
    getQuantityString(R.plurals.friend_count, friends, friends,
        getQuantityString(R.plurals.registered_device_count, devices, devices))

internal fun Resources.blacklistSummary(accounts: Int, devices: Int): String =
    getQuantityString(R.plurals.blacklist_description, accounts, accounts,
        getQuantityString(R.plurals.restricted_device_count, devices, devices))

@Composable
internal fun Friends(
    state: MainState, model: MainViewModel, inCall: Boolean = false,
    loadUsage: ((TrustUsage) -> Unit) -> Unit = model::loadTrustUsage, rooms: () -> Unit,
) {
    val signed = state.signed ?: return
    LogScreen(LogEvent.friends)
    var blacklist by remember(state.sessionId) { mutableStateOf(false) }
    // The blacklist uses a different atlas from the one preloaded on sign-in.
    val privacy = LocalCoastalArt.current.gulls.getValue(GullPose.Privacy.sheet)
    val assets = LocalContext.current.assets
    LaunchedEffect(privacy, assets) { privacy.load(assets) }
    var editing by remember(state.sessionId) { mutableStateOf<Friend?>(null) }
    var removing by remember(state.sessionId) { mutableStateOf<Friend?>(null) }
    var usage by remember(state.sessionId) { mutableStateOf<TrustUsage?>(null) }
    val accounts = remember(signed.friends, signed.allowed) { signed.friendAccounts() }
    val blocked = remember(signed.blocked) {
        signed.blocked.values.sortedWith(compareByDescending<BlockedDevice> { it.banned }
            .thenBy { it.ref.account }.thenBy { it.ref.id }).groupBy { it.ref.account }
    }
    val current = usage
    if (current != null && current.devices.isNotEmpty()) {
        ManageSeen(state, current, model::previewForget, model::forgetSeen) { usage = null }
        return
    }
    if (current != null) {
        val dialogShape = MaterialTheme.shapes.extraLarge
        val palette = LocalChirpPalette.current
        BasicAlertDialog(onDismissRequest = { usage = null }) {
            Surface(
                modifier = Modifier.chirpShadow(dialogShape, elevation = 14.dp),
                shape = dialogShape,
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = palette.cardBorder,
            ) {
                Column(Modifier.padding(horizontal = 22.dp, vertical = 18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.manage_seen), Modifier.weight(1f).semantics { heading() },
                            style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                        IconButton({ usage = null }) {
                            Glyph(R.drawable.ic_close, label = stringResource(R.string.close))
                        }
                    }
                    Note(R.drawable.ic_check, stringResource(R.string.no_seen), color = LocalChirpTones.current.mint.ink)
                    TrustSpace(current.used, current.reclaimable)
                }
            }
        }
    }
    fun freeSpace() = loadUsage { usage = it }
    val nearTrustLimit = signed.trustUsed >= (TRUST_LIMIT * 3L) / 4L
    val bottomPadding = floatingBottomPadding() + 24.dp
    val resources = LocalResources.current
    FormPane {
        Scaffold(
            contentWindowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
            topBar = {
                Column {
                    ScreenBar(stringResource(R.string.friends_tab), largeTitle = true, actions = {
                        ManageSeenAction(visible = !blacklist, enabled = !state.blocking, onClick = ::freeSpace)
                    })
                    FriendsSegmentBar(blacklist = blacklist, onSelect = { blacklist = it })
                }
            },
        ) { inner ->
            TabContent(
                targetState = blacklist,
                modifier = Modifier.padding(inner).consumeWindowInsets(inner).fillMaxSize(),
                label = "Friends tab",
            ) { showingBlacklist ->
                // Keep the outgoing list expanded until its last frame.
                var expanded by remember(state.sessionId) { mutableStateOf(emptySet<String>()) }
                fun toggle(id: String) { expanded = if (id in expanded) expanded - id else expanded + id }
                LazyColumn(
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, bottomPadding),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (state.maintenance.active) item("maintenance", contentType = "maintenance") { MaintenanceNotice(state.maintenance) }
                    if (showingBlacklist) {
                        if (blocked.isNotEmpty()) item("blocked-summary", contentType = "summary") {
                            ItemHeading(resources.blacklistSummary(blocked.size, signed.blocked.size),
                                stringResource(R.string.blacklist_source), GullPose.Privacy)
                        }
                        if (blocked.isEmpty()) item("blocked-empty", contentType = "empty") {
                            Spacer(Modifier.fillParentMaxHeight(.16f))
                            EmptyState(stringResource(R.string.blacklist_empty),
                                stringResource(R.string.no_denials), gull = GullPose.Privacy)
                        }
                        for ((id, rows) in blocked) {
                            item("blocked-head-$id", contentType = "account") {
                                val reasons = rows.flatMap { it.reasons() }.distinct().joinToString(" · ")
                                AccountCard(state, id, signed.name(id), reasons, rows.size, id in expanded,
                                    isBlocked = true, modifier = Modifier.accountItemMotion(this), toggle = { toggle(id) }) {
                                    for (row in rows) key(row.ref.id) {
                                        HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            Detail(stringResource(R.string.seen_device, row.ref.id.shortID()), Modifier.weight(1f))
                                            if (rows.size > 1) StatusPill(row.reasons().joinToString(" · "), ChirpTone.Rose,
                                                icon = R.drawable.ic_notice)
                                        }
                                        CopyValue(stringResource(R.string.device_fingerprint), row.ref.fingerprint)
                                        DeviceNumbers(row.ref)
                                    }
                                }
                            }
                        }
                    } else {
                        if (accounts.isNotEmpty()) item("friend-summary", contentType = "summary") {
                            ItemHeading(resources.friendSummary(accounts.size, signed.friends.entries.size),
                                stringResource(R.string.friend_verification_hint), GullPose.Friends)
                        }
                        if (accounts.isEmpty()) item("friends-empty", contentType = "empty") {
                            Spacer(Modifier.fillParentMaxHeight(.16f))
                            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                EmptyState(stringResource(R.string.no_friends),
                                    stringResource(if (inCall) R.string.trust_in_room else R.string.trust_explanation),
                                    gull = GullPose.Friends)
                                if (!inCall) WideButton(stringResource(R.string.browse_rooms), R.drawable.ic_waveform,
                                    Modifier.widthIn(max = 250.dp), click = rooms)
                            }
                        }
                        if (nearTrustLimit) item("trust-usage", contentType = "usage") {
                            Banner(
                                stringResource(R.string.manage_seen),
                                stringResource(R.string.trust_usage, signed.trustUsed, TRUST_LIMIT),
                                warning = true,
                            ) {
                                TextButton(::freeSpace, enabled = !state.blocking) {
                                    Text(stringResource(R.string.manage_seen))
                                }
                            }
                        }
                        for (account in accounts) {
                            val id = account.account
                            item("friend-head-$id", contentType = "account") {
                                val name = signed.name(id)
                                AccountCard(state, id, account.label,
                                    if (name == account.label) null else stringResource(R.string.site_nickname, name),
                                    account.devices.size, id in expanded, isBlocked = false, modifier = Modifier.accountItemMotion(this),
                                    inactive = account.devices.count { signed.allowed[it.ref.id] != it.ref },
                                    toggle = { toggle(id) }) {
                                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        Detail(stringResource(R.string.pair_account, id.shortID()), Modifier.weight(1f))
                                        ChirpSoftButton(
                                            onClick = { editing = account.devices.first() },
                                            enabled = !state.blocking,
                                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                                        ) {
                                            Glyph(R.drawable.ic_edit, Modifier.size(17.dp))
                                            Spacer(Modifier.width(5.dp))
                                            Text(stringResource(R.string.edit_note))
                                        }
                                    }
                                    for (friend in account.devices) key(friend.ref.id) {
                                        val valid = signed.allowed[friend.ref.id] == friend.ref
                                        HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                                        TrustedDevice(friend, valid, account.devices.size > 1, !state.blocking) { removing = friend }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    editing?.let { friend ->
        var field by remember(friend) {
            mutableStateOf(TextFieldValue(friend.label, TextRange(friend.label.length)))
        }
        val next = field.text.trim()
        val valid = Friend.validLabel(next)
        val count = next.codePointCount(0, next.length)
        val focus = remember(friend) { FocusRequester() }
        val known = signed.friends.known(friend.ref) == friend
        Decision(stringResource(R.string.edit_note), stringResource(R.string.save), { editing = null }, {
            editing = null
            model.editFriend(friend, next)
        }, enabled = known && !state.blocking && valid && next != friend.label, icon = R.drawable.ic_account) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val id = friend.ref.account
                Avatar(id, friend.label, signed.profiles[id], state.images?.let { it::forDisplay }, 44.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(stringResource(R.string.site_nickname, signed.name(id)), style = MaterialTheme.typography.titleSmall)
                    Detail(stringResource(R.string.pair_account, id.shortID()))
                }
            }
            Detail(stringResource(R.string.note_sync))
            LaunchedEffect(friend) { focus.requestFocus() }
            OutlinedTextField(field, { if (it.text.length <= NOTE_DRAFT_LIMIT) field = it },
                Modifier.fillMaxWidth().focusRequester(focus),
                label = { Text(stringResource(R.string.private_label)) }, maxLines = 4,
                shape = MaterialTheme.shapes.medium,
                colors = chirpInputColors(),
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Done),
                isError = !valid, supportingText = {
                    Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        val message = when {
                            next.isEmpty() -> stringResource(R.string.label_required)
                            count > 80 -> stringResource(R.string.note_too_long, count - 80)
                            !valid -> stringResource(R.string.label_invalid)
                            next == friend.label -> stringResource(R.string.note_unchanged)
                            count == 80 -> stringResource(R.string.note_length_limit)
                            else -> ""
                        }
                        Text(message, Modifier.weight(1f))
                        Text("$count / 80")
                    }
                })
            if (!known) ErrorNote("TRUST_CHANGED")
        }
    }
    removing?.let { friend ->
        val known = signed.friends.known(friend.ref) == friend
        Decision(stringResource(R.string.remove_trust), stringResource(R.string.remove_trust), { removing = null }, {
            removing = null
            model.editFriend(friend, null)
        }, enabled = known && !state.blocking, danger = true, icon = R.drawable.ic_delete) {
            Surface(shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceContainer) {
                Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    val id = friend.ref.account
                    Avatar(id, friend.label, signed.profiles[id], state.images?.let { it::forDisplay }, 44.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(friend.label, style = MaterialTheme.typography.titleMedium)
                        Detail(stringResource(R.string.seen_device, friend.ref.id.shortID()))
                    }
                    if (platformIconRes(friend.platform) != null) PlatformBadge(friend.platform, subtle = true)
                }
            }
            Text(stringResource(R.string.remove_effect))
            CopyValue(stringResource(R.string.device_fingerprint), friend.ref.fingerprint)
            DeviceNumbers(friend.ref)
            if (!known) ErrorNote("TRUST_CHANGED")
        }
    }
}

@Composable
private fun DeviceNumbers(ref: DeviceRef) {
    SettingsDisclosure(R.drawable.ic_account, stringResource(R.string.admin_device_details), null) {
        CopyValue(stringResource(R.string.account_id), ref.account)
        CopyValue(stringResource(R.string.device_id), ref.id)
    }
}

@Composable
private fun TrustedDevice(friend: Friend, valid: Boolean, multiple: Boolean, enabled: Boolean, remove: () -> Unit) {
    var open by remember(friend.ref) { mutableStateOf(false) }
    val details = remember { BringIntoViewRequester() }
    val description = stringResource(if (open) R.string.settings_expanded else R.string.settings_collapsed)
    Column(Modifier.fillMaxWidth().bringIntoViewRequester(details)) {
        val toggle = if (multiple) Modifier.clip(MaterialTheme.shapes.small)
            .clickable(role = Role.Button) { open = !open }
            .semantics { stateDescription = description }.heightIn(min = 52.dp) else Modifier
        Row(Modifier.fillMaxWidth().then(toggle), horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                PlatformBadge(friend.platform, showText = true)
                if (multiple) Detail(stringResource(R.string.seen_device, friend.ref.id.shortID()))
            }
            StatusPill(
                text = stringResource(if (valid) R.string.authorized else R.string.unauthorized),
                tone = if (valid) ChirpTone.Mint else ChirpTone.Rose,
                icon = if (valid) R.drawable.ic_check else R.drawable.ic_notice,
            )
            if (multiple) DisclosureArrow(open, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        DisclosureContent(!multiple || open, onExpanded = { if (multiple) details.bringIntoView() }) {
            Column(Modifier.fillMaxWidth().padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                CopyValue(stringResource(R.string.device_fingerprint), friend.ref.fingerprint)
                TextButton(remove, Modifier.align(Alignment.End).heightIn(min = 48.dp), enabled = enabled,
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                    Text(stringResource(R.string.remove_trust))
                }
            }
        }
    }
}

@Composable
private fun ManageSeenAction(visible: Boolean, enabled: Boolean, onClick: () -> Unit) {
    // Measure the same action in both tabs, including when large text wraps on a narrow screen.
    val opacity by animateFloatAsState(if (visible) 1f else 0f, tween(150), label = "Manage seen")
    TextButton(
        onClick = onClick,
        enabled = visible && enabled,
        modifier = Modifier.graphicsLayer { alpha = opacity }
            .then(if (visible) Modifier else Modifier.clearAndSetSemantics { hideFromAccessibility() }),
    ) {
        Text(stringResource(R.string.manage_seen),
            color = if (enabled) MaterialTheme.colorScheme.primary else LocalContentColor.current)
    }
}

@Composable
private fun FriendsSegmentBar(blacklist: Boolean, onSelect: (Boolean) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val view = LocalView.current
    val trackColor = if (palette.dark) colors.surfaceContainerLow else colors.surfaceContainer
    val activeFill = if (palette.dark) colors.surfaceContainerHighest else colors.surfaceContainerLow
    Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Surface(
            Modifier.fillMaxWidth(),
            shape = CircleShape,
            color = trackColor,
            border = if (palette.highContrast) BorderStroke(1.dp, colors.outlineVariant)
                else if (palette.dark) palette.cardBorder else null,
        ) {
            SlidingTabRow(
                selectedIndex = if (blacklist) 1 else 0,
                tabCount = 2,
                modifier = Modifier.padding(4.dp),
                indicator = Modifier.padding(vertical = 4.dp)
                    .chirpShadow(CircleShape, elevation = if (palette.dark) 0.dp else 2.dp)
                    .background(activeFill, CircleShape),
            ) {
                SegmentTab(
                    label = stringResource(R.string.verified_devices),
                    selected = !blacklist,
                    modifier = Modifier.weight(1f),
                    onClick = { if (blacklist) { view.chirpHaptic(); onSelect(false) } },
                )
                SegmentTab(
                    label = stringResource(R.string.blacklist),
                    selected = blacklist,
                    modifier = Modifier.weight(1f),
                    onClick = { if (!blacklist) { view.chirpHaptic(); onSelect(true) } },
                )
            }
        }
    }
}

@Composable
private fun SegmentTab(label: String, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val tint by animateColorAsState(
        if (selected) colors.primary else colors.onSurfaceVariant, tween(180), label = "Friends tab tint",
    )
    Box(
        modifier.heightIn(min = 48.dp).clip(CircleShape)
            .selectable(selected, interactionSource = null, indication = null, role = Role.Tab, onClick = onClick)
            .padding(12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            color = { tint },
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun BlockedDevice.reasons() = listOfNotNull(
    if (banned) stringResource(R.string.banned) else null,
    if (revoked) stringResource(R.string.revoked) else null,
)

private fun Modifier.accountItemMotion(scope: LazyItemScope) = with(scope) {
    this@accountItemMotion.animateItem(
        fadeInSpec = tween(150, delayMillis = 60), placementSpec = tween(220), fadeOutSpec = tween(90),
    )
}

@Composable
private fun AccountCard(
    state: MainState,
    id: String,
    title: String,
    subtitle: String?,
    devices: Int,
    expanded: Boolean,
    isBlocked: Boolean,
    modifier: Modifier,
    inactive: Int = 0,
    toggle: () -> Unit,
    details: @Composable ColumnScope.() -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val shape = MaterialTheme.shapes.large
    val description = stringResource(if (expanded) R.string.settings_expanded else R.string.settings_collapsed)
    Surface(
        modifier = modifier.fillMaxWidth().chirpShadow(shape),
        shape = shape,
        color = colors.surfaceContainerLow,
        border = if (expanded) BorderStroke(1.dp, colors.primary.copy(alpha = .45f)) else palette.cardBorder,
    ) {
        Column {
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = toggle)
                    .semantics { stateDescription = description }.padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Avatar(id, title.ifEmpty { id.take(1) }, state.signed?.profiles?.get(id), state.images?.let { it::forDisplay }, 44.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (subtitle != null) Detail(subtitle)
                }
                StatusPill(
                    text = when {
                        inactive > 0 && inactive == devices -> stringResource(R.string.all_device_access_lost, devices)
                        inactive > 0 -> stringResource(R.string.inactive_friend_devices, inactive, devices)
                        else -> pluralStringResource(R.plurals.registered_device_count, devices, devices)
                    },
                    tone = when {
                        isBlocked -> ChirpTone.Rose
                        inactive > 0 -> ChirpTone.Amber
                        else -> ChirpTone.Mint
                    },
                    icon = if (isBlocked || inactive > 0) R.drawable.ic_notice else R.drawable.ic_shield,
                )
                DisclosureArrow(expanded, tint = colors.onSurfaceVariant)
            }
            if (expanded) Column(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp), content = details,
            )
        }
    }
}

@Composable
private fun TrustSpace(used: Int, reclaimable: Int?, allSelected: Boolean = false) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(R.string.trust_used), style = MaterialTheme.typography.labelLarge, color = colors.onSurfaceVariant)
                Text(fileSizeLabel(used.toLong()), style = MaterialTheme.typography.titleLarge, color = colors.primary,
                    fontWeight = FontWeight.SemiBold)
            }
            VerticalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                val label = when {
                    reclaimable == 0 -> R.string.trust_releasable
                    allSelected -> R.string.trust_selected
                    else -> R.string.trust_reclaimable
                }
                Text(stringResource(label), style = MaterialTheme.typography.labelLarge, color = colors.onSurfaceVariant)
                Text(reclaimable?.let { fileSizeLabel(it.toLong()) } ?: "—", style = MaterialTheme.typography.titleLarge,
                    color = LocalChirpTones.current.mint.ink, fontWeight = FontWeight.SemiBold)
            }
        }
        LinearProgressIndicator(progress = { used.toFloat() / TRUST_LIMIT }, modifier = Modifier.fillMaxWidth().height(6.dp),
            color = colors.primary, trackColor = colors.secondaryContainer, gapSize = 0.dp, drawStopIndicator = {})
        Text(stringResource(R.string.trust_capacity, fileSizeLabel(TRUST_LIMIT.toLong())),
            style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
    }
}

@Composable
internal fun ManageSeen(
    state: MainState, usage: TrustUsage, reviewSelection: (Long, List<SeenDevice>, (ForgetPreview) -> Unit) -> Unit,
    forget: (ForgetPreview) -> Unit, close: () -> Unit,
) {
    val signed = state.signed ?: return
    var selected by remember(usage) { mutableStateOf(emptySet<SeenDevice>()) }
    var preview by remember(usage) { mutableStateOf<ForgetPreview?>(null) }
    val repeatedNames = remember(usage, signed.profiles) {
        usage.devices.groupingBy { signed.name(it.account) }.eachCount().filterValues { it > 1 }.keys
    }
    val review = preview
    val stale = signed.friends.version != usage.version || state.failure?.code == "TRUST_CHANGED"
    LaunchedEffect(stale) {
        if (stale) {
            selected = emptySet()
            preview = null
        }
    }
    val enabled = !state.blocking && !stale
    fun back() { if (review == null || stale) close() else preview = null }
    BackHandler(onBack = ::back)
    FormPane {
        Scaffold(topBar = { ScreenBar(stringResource(if (review == null) R.string.manage_seen else R.string.verify_removal), ::back) },
            bottomBar = {
                if (!stale) Surface {
                    Row(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (review != null) ChirpSoftButton(::back) { Text(stringResource(R.string.reselect_devices)) }
                        WideButton(stringResource(if (review == null) R.string.review_seen else R.string.confirm_forget,
                            selected.size), if (review == null) R.drawable.ic_forward else R.drawable.ic_delete,
                            enabled = enabled && selected.isNotEmpty(), danger = review != null,
                            modifier = Modifier.weight(1f)) {
                            if (review == null) reviewSelection(usage.version, selected.toList()) { preview = it }
                            else {
                                close()
                                forget(review)
                            }
                        }
                    }
                }
            }) { inner ->
            key(review) {
                LazyColumn(Modifier.padding(inner).consumeWindowInsets(inner).fillMaxSize(),
                    contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (stale || review == null) item {
                        SettingsCard {
                            TrustSpace(if (stale) signed.trustUsed else usage.used, usage.reclaimable.takeUnless { stale },
                                allSelected = !stale && selected.isNotEmpty() && selected.size == usage.devices.size)
                        }
                    }
                    when {
                        stale -> item { ErrorNote("TRUST_CHANGED") }
                        review == null -> {
                            item { Detail(stringResource(R.string.select_seen)) }
                            items(usage.devices, key = { it.id }) { row ->
                                val checked = row in selected
                                val itemShape = MaterialTheme.shapes.large
                                val colors = MaterialTheme.colorScheme
                                Surface(
                                    modifier = Modifier.chirpShadow(itemShape),
                                    shape = itemShape,
                                    color = if (checked) colors.primaryContainer else colors.surfaceContainerLow,
                                    border = if (checked) BorderStroke(1.2.dp, colors.primary) else LocalChirpPalette.current.cardBorder,
                                ) {
                                    Row(Modifier.fillMaxWidth().toggleable(checked, enabled, Role.Checkbox) {
                                        selected = if (it) selected + row else selected - row
                                    }.padding(12.dp), verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                        Checkbox(checked, null, enabled = enabled)
                                        Column {
                                            SeenDeviceTitle(row, signed, repeatedNames)
                                            Detail(stringResource(R.string.seen_device, row.id.shortID()))
                                            Detail(stringResource(R.string.fingerprint_prefix, row.fingerprint.shortID()))
                                        }
                                    }
                                }
                            }
                        }
                        else -> {
                            item {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(pluralStringResource(R.plurals.released_bytes, review.released, review.released),
                                        style = MaterialTheme.typography.titleMedium)
                                    Detail(stringResource(R.string.forget_effect))
                                    val count = review.lostRoots.size
                                    if (count > 0) Notice(pluralStringResource(R.plurals.forget_root, count, count))
                                }
                            }
                            items(review.selected, key = { it.id }) { row ->
                                SettingsCard {
                                    SeenDeviceTitle(row, signed, repeatedNames)
                                    if (row.account in review.lostRoots) Detail(stringResource(R.string.root_lost), error = true)
                                    CopyValue(stringResource(R.string.account_id), row.account)
                                    CopyValue(stringResource(R.string.device_id), row.id)
                                    CopyValue(stringResource(R.string.device_fingerprint), row.fingerprint)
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
private fun SeenDeviceTitle(row: SeenDevice, signed: SignedIn, repeated: Set<String>) {
    val name = signed.name(row.account)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(name, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (name in repeated) {
            StatusPill(stringResource(R.string.device_ending, row.id.takeLast(6)), ChirpTone.Blue)
        }
    }
}
