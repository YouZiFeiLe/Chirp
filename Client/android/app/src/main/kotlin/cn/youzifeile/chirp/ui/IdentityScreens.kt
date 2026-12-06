package cn.youzifeile.chirp.ui

import cn.youzifeile.chirp.data.LogEvent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.launch

@Composable internal fun ResetLocal(model: MainViewModel, resetting: Boolean) {
    var confirm by remember { mutableStateOf(false) }
    if (resetting) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.reset_in_progress))
            LinearProgressIndicator(Modifier.fillMaxWidth().clip(CircleShape))
        }
        return
    }
    SettingRow(R.drawable.ic_notice, stringResource(R.string.reset_local), stringResource(R.string.local_reset_hint),
        onClick = { confirm = true }, destructive = true)
    if (confirm) ConfirmDestructiveAction(
        R.string.reset_confirm, stringResource(R.string.reset_local_warning), R.string.reset_local,
        close = { confirm = false }, action = model::resetLocal,
    )
}

@Composable internal fun LocalIdentityContents(state: MainState, model: MainViewModel, onStorage: () -> Unit) {
    val account = state.account ?: return
    state.accountDevice?.let { device ->
        SettingsGroup {
            key(device.accountKey) {
                SettingsDisclosure(R.drawable.ic_key, stringResource(R.string.parity_account_fingerprint), account.name) {
                    SelectionContainer { Text(account.id) }
                    IdentityFingerprint(device.accountKey)
                }
            }
        }
    }
    SettingsGroup {
        SettingRow(R.drawable.ic_attach, stringResource(R.string.storage_cache), stringResource(R.string.storage_settings_detail), onStorage)
    }
    SettingsGroup { ResetLocal(model, state.resettingLocal) }
    state.error?.let { ErrorNote(it) }
}

@Composable internal fun IdentityFingerprint(key: String) {
    LogScreen(LogEvent.fingerprint)
    FingerprintText(remember(key) { sha256(key.base64Bytes(32)).toHexString() })
}

@Composable private fun FingerprintText(fingerprint: String) {
    Surface(shape = RoundedCornerShape(10.dp), color = MaterialTheme.colorScheme.surface) {
        SelectionContainer {
            Text(
                fingerprint,
                Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
            )
        }
    }
}

internal fun displayTime(ms: Long) = DateFormat.getDateTimeInstance().format(Date(ms))

@Composable
internal fun FriendsScreen(state: MainState, model: MainViewModel, friend: Friend?, onSelect: (String?) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    BackHandler(enabled = friend != null) { onSelect(null) }
    if (friend == null) {
        LogScreen(LogEvent.friends)
        FormPane { FriendDirectory(state, model, query, onQuery = { query = it }, onSelect = onSelect) }
    } else {
        FriendDetailScreen(state, model, friend, back = { onSelect(null) })
    }
}

@Composable
internal fun FriendDetailScreen(state: MainState, model: MainViewModel, friend: Friend, back: (() -> Unit)?) {
    LogScreen(LogEvent.friendDetails, friend.root)
    var change by remember(friend.root) { mutableStateOf<SocialChange?>(null) }
    val colors = MaterialTheme.colorScheme
    SettingsPage(friend.name, back) {
        if (state.identity.bans.any { it.blocks(friend.id, friend.root) }) {
            Notice(stringResource(R.string.ban_account), isError = true)
        }
        Surface(shape = MaterialTheme.shapes.large, color = colors.surfaceContainerLow) {
            Row(
                Modifier.fillMaxWidth().padding(18.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Avatar(
                    friend.id,
                    friend.name,
                    state.directory?.members?.find { it.id == friend.id },
                    model::avatar,
                    size = 54.dp,
                    padded = false,
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(friend.name, style = MaterialTheme.typography.titleLarge)
                    SettingsDescription(stringResource(R.string.friend_private_status))
                }
            }
        }
        SettingsGroup(stringResource(R.string.friend_manage_title)) {
            key(friend.root) {
                SettingsDisclosure(R.drawable.ic_account, stringResource(R.string.parity_account_fingerprint), friend.id) {
                    IdentityFingerprint(friend.root)
                }
            }
            if (friend.devices.isEmpty()) {
                SettingsDivider()
                SettingRow(R.drawable.ic_key, stringResource(R.string.no_verified_devices), stringResource(R.string.friend_trust_help))
            }
            for (device in friend.devices.sorted()) key(device) {
                SettingsDivider()
                val revoked = state.identity.bans.any { it.blocks(friend.id, friend.root, device) }
                val fingerprint = remember(device) { sha256(device.base64Bytes(32)).toHexString() }
                SettingsDisclosure(
                    R.drawable.ic_key,
                    stringResource(if (revoked) R.string.device_revoked else R.string.trust_saved),
                    fingerprint.take(12).chunked(4).joinToString(" "),
                    summaryColor = if (revoked) colors.error else colors.onSurfaceVariant,
                ) {
                    Text(stringResource(R.string.verification_device_fp), style = MaterialTheme.typography.labelLarge)
                    FingerprintText(fingerprint)
                    TextButton({ change = SocialChange("untrust", friend.id, friend.root, device, friend.name) }) {
                        Text(stringResource(R.string.untrust_device), color = colors.error)
                    }
                }
            }
        }
        SettingsGroup {
            SettingRow(
                R.drawable.ic_group,
                stringResource(R.string.remove_friend),
                destructive = true,
                onClick = { change = SocialChange("remove_friend", friend.id, friend.root, "", friend.name) },
            )
        }
        IdentityStatus(state, model)
    }
    change?.let { event ->
        val actionLabel = if (event.operation == "untrust") R.string.untrust_device else R.string.friend_remove_all
        ConfirmDestructiveAction(
            actionLabel,
            stringResource(R.string.friend_sync_warning),
            actionLabel,
            close = { change = null },
            action = { model.accountAction { it.change(event) } },
            icon = R.drawable.ic_group,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FriendDirectory(
    state: MainState,
    model: MainViewModel,
    query: String,
    onQuery: (String) -> Unit,
    onSelect: (String) -> Unit,
    selectedRoot: String? = null,
) {
    val friends = state.identity.friends
    val search = query.trim()
    val matches = remember(friends, search) {
        friends.filter { it.name.contains(search, true) || it.id.contains(search, true) }.sortedBy { it.name }
    }
    val bar = TopAppBarDefaults.pinnedScrollBehavior()
    val focus = LocalFocusManager.current
    val colors = MaterialTheme.colorScheme
    Scaffold(
        Modifier.nestedScroll(bar.nestedScrollConnection),
        topBar = {
            ScreenBar(stringResource(R.string.friends), scrollBehavior = bar) {
                TextButton(
                    onClick = { model.accountAction { it.refresh() } },
                    enabled = !state.identity.refreshing,
                ) {
                    Text(stringResource(R.string.identity_sync))
                }
            }
        },
    ) { insets ->
        PullToRefreshBox(
            isRefreshing = state.identity.refreshing,
            onRefresh = { model.accountAction { it.refresh() } },
            modifier = Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets).imePadding(),
            contentAlignment = Alignment.TopCenter,
        ) {
            LazyColumn(
                Modifier.widthIn(max = 640.dp).fillMaxSize(),
                contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (friends.isNotEmpty()) {
                    item {
                        val hint = stringResource(R.string.friends_search)
                        TextField(
                            query,
                            onQuery,
                            Modifier.fillMaxWidth(),
                            singleLine = true,
                            placeholder = { Text(hint, color = colors.onSurfaceVariant) },
                            leadingIcon = { Glyph(R.drawable.ic_search, tint = colors.onSurfaceVariant) },
                            trailingIcon = if (query.isEmpty()) null else ({
                                IconButton({ onQuery("") }) {
                                    Glyph(R.drawable.ic_close, label = stringResource(R.string.clear_search))
                                }
                            }),
                            shape = CircleShape,
                            colors = TextFieldDefaults.colors(
                                focusedContainerColor = colors.surfaceContainerHigh,
                                unfocusedContainerColor = colors.surfaceContainerHigh,
                                focusedIndicatorColor = Color.Transparent,
                                unfocusedIndicatorColor = Color.Transparent,
                            ),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                            keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
                        )
                    }
                    if (state.identity.synced) item {
                        SectionHeading(
                            stringResource(R.string.friends_total, matches.size),
                            Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
                if (matches.isEmpty() && state.identity.synced) item {
                    EmptyState(
                        if (search.isEmpty()) R.drawable.ic_group_outlined else R.drawable.ic_search,
                        stringResource(if (search.isEmpty()) R.string.friends_empty_title else R.string.friends_no_matches),
                        stringResource(if (search.isEmpty()) R.string.friends_guide else R.string.friends_search_help),
                    )
                }
                if (matches.isNotEmpty()) {
                    item {
                        SettingsGroup {
                            matches.forEachIndexed { index, item ->
                                key(item.root) {
                                    if (index > 0) SettingsDivider()
                                    val blocked = state.identity.bans.any { it.blocks(item.id, item.root) }
                                    val hasRevokedDevice = item.devices.any { dev ->
                                        state.identity.bans.any { it.blocks(item.id, item.root, dev) }
                                    }
                                    val summary = when {
                                        blocked -> stringResource(R.string.ban_account)
                                        item.devices.isEmpty() -> stringResource(R.string.no_verified_devices)
                                        else -> stringResource(R.string.friend_device_count, item.devices.size)
                                    }
                                    val isSelected = item.root == selectedRoot
                                    val rowFill by animateColorAsState(
                                        if (isSelected) colors.secondaryContainer else Color.Transparent,
                                        animationSpec = tween(160),
                                        label = "Friend selection",
                                    )
                                    ListItem(
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(6.dp))
                                            .clickable(role = Role.Button) {
                                                focus.clearFocus()
                                                onSelect(item.root)
                                            }
                                            .semantics { selected = isSelected },
                                        content = {
                                            Text(
                                                item.name,
                                                style = MaterialTheme.typography.titleMedium,
                                                fontWeight = FontWeight.SemiBold,
                                            )
                                        },
                                        supportingContent = {
                                            Text(
                                                summary,
                                                color = when {
                                                    blocked || hasRevokedDevice -> colors.error
                                                    item.devices.isNotEmpty() -> colors.primary
                                                    else -> colors.onSurfaceVariant
                                                },
                                                style = MaterialTheme.typography.bodyMedium,
                                            )
                                        },
                                        leadingContent = {
                                            Avatar(
                                                item.id,
                                                item.name,
                                                state.directory?.members?.find { it.id == item.id },
                                                model::avatar,
                                                size = 44.dp,
                                                padded = false,
                                            )
                                        },
                                        trailingContent = { Glyph(R.drawable.ic_chevron, Modifier.size(18.dp)) },
                                        colors = ListItemDefaults.colors(containerColor = rowFill),
                                    )
                                }
                            }
                        }
                    }
                }
                item { IdentityStatus(state, model, showSyncButton = false) }
            }
        }
    }
}

@Composable
private fun IdentityStatus(state: MainState, model: MainViewModel, showSyncButton: Boolean = true) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (state.identity.refreshing) {
            LinearProgressIndicator(Modifier.fillMaxWidth().clip(CircleShape))
            Text(stringResource(R.string.identity_refreshing), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else if (!state.identity.synced) {
            Notice(stringResource(R.string.identity_unsynced), icon = R.drawable.ic_link)
        }
        if (state.identity.pending) {
            Notice(stringResource(if (state.identity.pendingRevoke != null) R.string.device_revoke_pending else R.string.sync_pending))
        }
        state.error?.let { ErrorNote(it) }
        if (showSyncButton) {
            FilledTonalButton(
                onClick = { model.accountAction { it.refresh() } },
                enabled = !state.identity.refreshing,
                shape = CircleShape,
            ) {
                Text(stringResource(R.string.identity_sync))
            }
        }
    }
}

@Composable internal fun DevicesScreen(state: MainState, model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.devices)
    var revoke by remember { mutableStateOf<String?>(null) }
    var edit by rememberSaveable(state.account?.id) { mutableStateOf<String?>(null) }
    var name by rememberSaveable(state.account?.id) { mutableStateOf("") }
    val identity = state.identity
    SettingsPage(stringResource(R.string.devices), back) {
        SettingsGroup(stringResource(R.string.devices_title), inset = true) {
            Text(stringResource(R.string.devices_intro), style = MaterialTheme.typography.titleMedium)
            SettingsDescription(stringResource(R.string.device_minimum))
        }
        if (identity.synced && identity.devices.isEmpty()) {
            EmptyState(R.drawable.ic_key, stringResource(R.string.devices_empty_title), stringResource(R.string.devices_empty))
        }
        if (identity.devices.isNotEmpty()) SettingsGroup {
            val devices = identity.devices.entries.sortedByDescending { it.key == identity.currentKey }
            devices.forEachIndexed { index, (device, label) ->
                key(device) {
                    if (index > 0) SettingsDivider()
                    DeviceSettingsRow(device, label, identity, onRename = { name = label?.name.orEmpty(); edit = device },
                        onRevoke = { revoke = device })
                }
            }
        }
        IdentityStatus(state, model)
    }
    revoke?.let { key ->
        ConfirmDestructiveAction(
            R.string.revoke_authority, stringResource(R.string.device_revoke_warning), R.string.revoke_device,
            close = { revoke = null }, action = { model.accountAction { it.revoke(key) } }, icon = R.drawable.ic_key,
        )
    }
    edit?.let { key ->
        val scope = rememberCoroutineScope()
        var saving by remember(key) { mutableStateOf(false) }
        var failure by remember(key) { mutableStateOf<ClientFailure?>(null) }
        val trimmed = name.trim()
        val changed = validName(trimmed) && trimmed != state.identity.devices[key]?.name.orEmpty()
        val close = { if (!saving) edit = null }
        ChirpDialog(icon = R.drawable.ic_tune, onDismissRequest = close, title = { Text(stringResource(R.string.device_rename)) },
            text = { Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(stringResource(R.string.rename_device_hint))
                val invalid = name.isNotBlank() && !validName(trimmed)
                OutlinedTextField(name, { name = it; failure = null }, Modifier.fillMaxWidth(),
                    enabled = !saving, singleLine = true, isError = invalid,
                    shape = MaterialTheme.shapes.medium,
                    label = { Text(stringResource(R.string.device_name)) },
                    supportingText = { if (invalid) Text(stringResource(R.string.device_name_rules)) })
                failure?.let { ErrorNote(it) }
            } },
            confirmButton = { Button({
                saving = true
                scope.launch {
                    try {
                        failure = model.renameDevice(key, trimmed)
                        if (failure == null) edit = null
                    } finally { saving = false }
                }
            }, enabled = changed && !saving) { Text(stringResource(R.string.save)) } },
            dismissButton = { TextButton(close, enabled = !saving) { Text(stringResource(R.string.cancel)) } })
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeviceSettingsRow(device: String, label: DeviceLabel?, identity: AccountView, onRename: () -> Unit, onRevoke: () -> Unit) {
    val platform = label?.platform?.takeIf { it.isNotBlank() }
    val title = label?.name?.takeIf { it.isNotBlank() } ?: platform ?: stringResource(R.string.device_unnamed)
    val current = device == identity.currentKey
    val revoking = device == identity.pendingRevoke
    val revoked = device in identity.revoked
    val status = when {
        revoking -> stringResource(R.string.device_revoking)
        revoked -> stringResource(R.string.device_revoked)
        !current && identity.synced -> stringResource(R.string.device_authorized)
        else -> null
    }
    val summary = listOfNotNull(platform?.takeIf { it != title },
        if (current) stringResource(R.string.device_current) else null, status).joinToString(" · ").ifEmpty { null }
    SettingsDisclosure(R.drawable.ic_key, title, summary, summaryColor = when {
        revoked || revoking -> MaterialTheme.colorScheme.error
        current -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurfaceVariant
    }) {
        if (device in identity.enrollingDevices) Note(R.drawable.ic_key, stringResource(R.string.device_can_enroll))
        Text(stringResource(R.string.verification_device_fp), style = MaterialTheme.typography.labelLarge)
        IdentityFingerprint(device)
        val unknown = stringResource(R.string.device_no_record)
        SettingsDescription(stringResource(R.string.device_registered, label?.created?.takeIf { it > 0 }?.let { displayTime(it * 1000) } ?: unknown))
        SettingsDescription(stringResource(R.string.device_last_login, label?.lastLogin?.takeIf { it > 0 }?.let { displayTime(it * 1000) } ?: unknown))
        SettingsDescription(stringResource(R.string.devices_login_help))
        if (!revoking && !revoked) {
            if (current) SettingsDescription(stringResource(R.string.device_no_self_revoke))
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton(onRename, shape = CircleShape) { Text(stringResource(R.string.device_rename)) }
                if (!current) TextButton(onRevoke, enabled = identity.currentKey in identity.enrollingDevices,
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                    Text(stringResource(R.string.revoke_device))
                }
            }
        }
    }
}

@Composable internal fun BlacklistScreen(state: MainState, model: MainViewModel, back: () -> Unit) {
    LogScreen(LogEvent.blacklist)
    SettingsPage(stringResource(R.string.blocked_identities), back) {
        SettingsGroup(inset = true) {
            Text(stringResource(R.string.blacklist_intro), style = MaterialTheme.typography.titleMedium)
            SettingsDescription(stringResource(R.string.blacklist_explain))
            if (state.identity.synced) Note(R.drawable.ic_check, stringResource(R.string.blacklist_synced))
        }
        val groups = state.identity.bans.sortedBy(Ban::sequence).groupBy { it.account to it.root }
        if (groups.isEmpty() && state.identity.synced) {
            SettingsGroup { SettingRow(R.drawable.ic_lock, stringResource(R.string.no_bans)) }
        }
        if (groups.isNotEmpty()) SettingsGroup(stringResource(R.string.banned_users) + " · " + stringResource(R.string.blacklist_count, groups.size)) {
            groups.entries.sortedByDescending { it.value.last().sequence }.forEachIndexed { index, (identity, records) ->
                key(identity) {
                    if (index > 0) SettingsDivider()
                    val accountBlocked = records.any { it.kind == "account" }
                    val name = records.lastOrNull { it.username.isNotBlank() }?.username ?: identity.first
                    SettingsDisclosure(R.drawable.ic_lock, name, stringResource(if (accountBlocked) R.string.ban_account else R.string.banned_device),
                        summaryColor = MaterialTheme.colorScheme.error) {
                        SelectionContainer { Text(identity.first) }
                        if (accountBlocked) SettingsDescription(stringResource(R.string.account_ban_applies_to_all))
                        val devices = records.filter { it.kind == "device" }
                        if (devices.isEmpty()) {
                            SettingsDescription(stringResource(R.string.device_fingerprint_empty))
                            if (identity.second.isNotEmpty()) {
                                Text(stringResource(R.string.parity_account_fingerprint), style = MaterialTheme.typography.labelLarge)
                                IdentityFingerprint(identity.second)
                            }
                        } else {
                            Text(stringResource(R.string.verification_device_fp), style = MaterialTheme.typography.labelLarge)
                            devices.forEach { device ->
                                IdentityFingerprint(device.subject)
                                SettingsDescription(displayTime(device.createdAt * 1000))
                            }
                        }
                    }
                }
            }
        }
        IdentityStatus(state, model)
    }
}
