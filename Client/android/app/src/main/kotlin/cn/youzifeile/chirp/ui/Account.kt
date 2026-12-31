@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import androidx.activity.ComponentActivity
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.BuildConfig
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.launch

private const val PROJECT_REPOSITORY_URL = "https://github.com/YouZiFeiLe/Chirp"
private const val PRIVACY_URL = "$PROJECT_REPOSITORY_URL/blob/main/PRIVACY.md"

internal fun ComponentActivity.openProjectPage(url: String, model: MainViewModel) {
    try {
        startActivity(Intent(Intent.ACTION_VIEW, url.toUri()).addCategory(Intent.CATEGORY_BROWSABLE))
    } catch (_: ActivityNotFoundException) {
        model.report("BROWSER_MISSING")
    } catch (_: SecurityException) {
        model.report("BROWSER_MISSING")
    }
}

@Composable
internal fun Account(
    activity: ComponentActivity, state: MainState, model: MainViewModel, open: (Page) -> Unit,
    inCall: Boolean = false, closingAudio: String? = null,
) {
    val user = state.signed ?: return
    val site = state.site ?: return
    LogScreen(LogEvent.settings)
    var logout by remember { mutableStateOf(false) }
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val heroShape = RoundedCornerShape(24.dp)
    SettingsPage(stringResource(R.string.my_tab), largeTitle = true, spacing = 9.dp) {
        MaintenanceNotice(state.maintenance)
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .chirpShadow(heroShape, elevation = if (palette.dark) 0.dp else 3.dp),
            shape = heroShape,
            color = colors.surfaceContainerLow,
            contentColor = colors.onSurface,
            border = palette.cardBorder,
        ) {
            Column {
                CoastalHeading(CoastScene.Sail, minHeight = 92.dp) {
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        UserAvatar(state, user.ref.account, size = 62)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(user.me.name, style = MaterialTheme.typography.headlineSmall,
                                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                                if (user.admin) StatusPill(stringResource(R.string.account_admin_badge),
                                    ChirpTone.Blue, icon = R.drawable.ic_shield)
                            }
                            SensitiveSelection {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    Glyph(R.drawable.ic_lock, Modifier.size(13.dp), tint = colors.onSurfaceVariant)
                                    Text(
                                        site.authority,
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
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Button(
                        onClick = { open(Page.Profile) },
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                        shape = RoundedCornerShape(14.dp),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        Glyph(R.drawable.ic_edit, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.edit_profile), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    ChirpSoftButton(
                        onClick = { open(Page.Devices) },
                        modifier = Modifier.weight(1f),
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        Glyph(R.drawable.ic_qr, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.authorize_device), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        if (state.issuedUnavailable || state.issued.isNotEmpty()) {
            val tone = LocalChirpTones.current.amber
            Surface(onClick = { open(Page.Devices) }, shape = MaterialTheme.shapes.large,
                color = tone.container, contentColor = tone.ink) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Glyph(if (state.issuedUnavailable) R.drawable.ic_notice else R.drawable.ic_fingerprint, Modifier.size(22.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(if (state.issuedUnavailable) stringResource(R.string.issued_unavailable)
                            else pluralStringResource(R.plurals.device_review, state.issued.size, state.issued.size),
                            style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text(stringResource(if (state.issuedUnavailable) R.string.issued_unavailable_help else R.string.open_device_review),
                            style = MaterialTheme.typography.bodySmall)
                    }
                    Glyph(R.drawable.ic_chevron, Modifier.size(18.dp))
                }
            }
        }
        state.attempt?.let { attempt ->
            Banner(stringResource(R.string.check_pairing), stringResource(R.string.other_pairing), warning = true) {
                CopyValue(stringResource(R.string.last_paired_device), attempt.device)
            }
        }
        SettingsGroup(stringResource(R.string.account_security)) {
            SettingRow(R.drawable.ic_account, stringResource(R.string.my_devices), stringResource(R.string.devices_caption),
                onClick = { open(Page.Devices) }, tone = ChirpTone.Blue, gull = GullPose.Laptop)
            SettingsDivider()
            SettingSwitchRow(
                stringResource(R.string.auto_sign_in_next_time),
                state.autoSignIn,
                model::setAutoSignIn,
                supporting = stringResource(R.string.auto_sign_in_hint),
                titleWeight = FontWeight.Normal,
                enabled = state.idle,
                tone = ChirpTone.Mint, gull = GullPose.Key,
            )
        }
        PreferenceGroups(activity, state, model, open, inCall = inCall, closingAudio = closingAudio)
        SettingsGroup {
            SettingRow(R.drawable.ic_logout, stringResource(R.string.logout), stringResource(R.string.logout_info),
                { logout = true }, enabled = state.idle, gull = GullPose.SignOut)
            SettingsDivider()
            DeleteAccountSetting(state, inCall, model::deleteAccount)
        }
    }
    if (logout) Decision(stringResource(R.string.logout), stringResource(R.string.logout), { logout = false }, {
        logout = false
        model.logout()
    }, danger = true, icon = R.drawable.ic_logout, gull = GullPose.SignOut) {
        Text(stringResource(if (inCall) R.string.logout_confirm else R.string.logout_confirm_idle))
    }
}

@Composable
private fun DeleteAccountSetting(state: MainState, inCall: Boolean, submit: (AccountDeletionTarget) -> Unit) {
    // Never carry acknowledgement over to a resumed login or a different selection.
    val target = state.deletionTarget
    var reviewing by remember(target) { mutableStateOf(false) }
    val available = state.canChangeDevices && target != null
    SettingRow(
        R.drawable.ic_delete, stringResource(R.string.delete_account),
        stringResource(when {
            state.comparison != null -> R.string.delete_account_busy
            state.accountsUnavailable -> R.string.accounts_unavailable
            !available -> R.string.delete_account_unavailable
            else -> R.string.delete_account_hint
        }),
        { reviewing = true }, enabled = available, destructive = true, gull = GullPose.DeleteAccount,
    )
    if (reviewing && target != null) {
        var acknowledged by remember(target) { mutableStateOf(false) }
        Decision(
            stringResource(R.string.delete_account_title), stringResource(R.string.delete_account_permanently),
            dismiss = { reviewing = false },
            confirm = {
                reviewing = false
                submit(target)
            },
            enabled = available && acknowledged, danger = true, icon = R.drawable.ic_delete, gull = GullPose.DeleteAccount,
        ) {
            SensitiveSelection {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(target.name, style = MaterialTheme.typography.titleLarge)
                    Note(R.drawable.ic_link, target.site.origin)
                }
            }
            CopyValue(stringResource(R.string.account_id), target.ref.account)
            Text(stringResource(R.string.delete_account_effect))
            if (inCall) Notice(stringResource(R.string.delete_account_call))
            if (state.signed?.admin == true) Detail(stringResource(R.string.delete_account_admin))
            Detail(stringResource(R.string.delete_account_retention))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                GullIllustration(GullPose.Backup, size = 48.dp)
                Text(stringResource(R.string.delete_account_backup), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(
                Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    .toggleable(acknowledged, enabled = available, role = Role.Checkbox) { acknowledged = it },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Checkbox(acknowledged, null, enabled = available)
                Text(stringResource(R.string.delete_account_ack), fontWeight = FontWeight.Medium)
            }
        }
    }
}

@Composable
internal fun AccountDeletionFeedback(notice: AccountDeletionNotice, dismiss: () -> Unit) {
    val title = when (notice) {
        AccountDeletionNotice.Deleted -> R.string.account_deleted
        AccountDeletionNotice.LocalCleanupIncomplete -> R.string.account_cleanup_incomplete_title
        AccountDeletionNotice.Uncertain -> R.string.delete_account_uncertain
    }
    val deleted = notice == AccountDeletionNotice.Deleted
    ReadOnlyDialog(stringResource(title), dismiss, icon = if (deleted) R.drawable.ic_check else R.drawable.ic_notice) {
        if (notice == AccountDeletionNotice.Uncertain) {
            Note(R.drawable.ic_key, stringResource(R.string.delete_account_uncertain_detail),
                color = LocalChirpTones.current.amber.ink)
            Detail(stringResource(R.string.delete_account_uncertain_local))
        } else {
            Text(stringResource(if (deleted) R.string.account_deleted_detail else R.string.account_deleted_cleanup_incomplete))
            Note(R.drawable.ic_key, stringResource(R.string.deleted_backup_reminder), color = MaterialTheme.colorScheme.onSurface)
            Detail(stringResource(R.string.deleted_other_copies))
        }
    }
}

@Composable
internal fun LocalPreferences(
    activity: ComponentActivity, state: MainState, model: MainViewModel, open: (Page) -> Unit, back: () -> Unit,
) {
    SettingsPage(stringResource(R.string.settings), back, spacing = 8.dp) {
        CompositionLocalProvider(LocalSettingRowPadding provides 8.dp) {
            PreferenceGroups(activity, state, model, open)
        }
    }
}

@Composable
private fun ClearLocalDataSetting(state: MainState, model: MainViewModel) {
    var clear by remember { mutableStateOf(false) }
    val canClear = !state.blocking && state.signed == null && state.setup == null
    SettingRow(R.drawable.ic_delete, stringResource(R.string.erase_all),
        stringResource(if (state.checkingOnWake) R.string.checking_local_data else R.string.erase_all_note),
        { clear = true }, enabled = canClear, destructive = true)
    if (clear) {
        var understood by remember { mutableStateOf(false) }
        Decision(stringResource(R.string.erase_all), stringResource(R.string.unlock_erase), { clear = false }, {
            clear = false
            model.clearAll()
        }, enabled = canClear && understood, danger = true, icon = R.drawable.ic_delete, gull = GullPose.Backup) {
            Note(R.drawable.ic_delete, stringResource(R.string.erase_all_detail), color = MaterialTheme.colorScheme.onSurface)
            Note(R.drawable.ic_file_document, stringResource(R.string.erase_keeps))
            Notice(stringResource(R.string.erase_recovery))
            SettingsToggle(stringResource(R.string.backup_safe), understood, enabled = canClear) { understood = it }
            Row(Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                val checking = state.checkingOnWake
                val ink = if (checking) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                if (checking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp,
                    trackColor = ink.copy(alpha = .18f))
                else Glyph(R.drawable.ic_info, Modifier.size(18.dp), tint = ink)
                Text(stringResource(if (checking) R.string.checking_local_data else R.string.erase_only_here),
                    style = MaterialTheme.typography.bodyMedium, color = ink)
            }
        }
    }
}

@Composable
private fun ThemeSetting(current: ThemeMode, choose: (ThemeMode) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val choices = listOf(
        ThemeMode.System to stringResource(R.string.theme_system),
        ThemeMode.Light to stringResource(R.string.theme_light),
        ThemeMode.Dark to stringResource(R.string.theme_dark),
    )
    SettingRow(
        R.drawable.ic_palette,
        stringResource(R.string.theme),
        value = choices.first { it.first == current }.second,
        onClick = { open = true },
        avatar = { RoomThumbnail(if (LocalChirpPalette.current.dark) CoastScene.Moon else CoastScene.Sail, size = 42.dp) },
    )
    if (open) ChirpDialog(
        gull = GullPose.Palette,
        icon = R.drawable.ic_palette,
        onDismissRequest = { open = false },
        title = { Text(stringResource(R.string.theme)) },
        text = {
            Column(Modifier.selectableGroup()) {
                choices.forEach { (mode, label) ->
                    RadioSetting(label, current == mode, onSelect = {
                        open = false
                        choose(mode)
                    })
                }
            }
        },
        confirmButton = { TextButton({ open = false }) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
private fun PreferenceGroups(
    activity: ComponentActivity, state: MainState, model: MainViewModel, open: (Page) -> Unit,
    inCall: Boolean = false, closingAudio: String? = null,
) {
    val user = state.signed
    val site = state.site
    var identity by remember(state.sessionId) { mutableStateOf(false) }
    val detail = MaterialTheme.typography.bodyMedium
    SettingsGroup(stringResource(R.string.settings_general_login)) {
        if (user != null) {
            SettingRow(
                R.drawable.ic_speaker,
                stringResource(R.string.audio_settings),
                closingAudio ?: stringResource(if (inCall) R.string.in_call_audio_settings else R.string.local_test),
                onClick = { open(Page.Audio) },
                enabled = closingAudio == null,
                tone = ChirpTone.Mint,
                gull = GullPose.Music,
            )
            SettingsDivider()
            SettingRow(
                R.drawable.ic_attach,
                stringResource(R.string.storage_cache),
                stringResource(R.string.cache_auto_clear),
                onClick = { open(Page.Storage) },
                tone = ChirpTone.Amber,
                gull = GullPose.Folder,
            )
            SettingsDivider()
        }
        LanguageSetting(activity)
        SettingsDivider()
        ThemeSetting(state.themeMode, model::themeMode)
        if (user != null) {
            SettingsDivider()
            SettingSwitchRow(
                stringResource(R.string.dynamic_color),
                state.dynamicColor, model::dynamicColor,
                supporting = stringResource(R.string.dynamic_color_hint),
                titleWeight = FontWeight.Normal,
                tone = ChirpTone.Iris, gull = GullPose.Palette,
            )
        }
        if (Build.VERSION.SDK_INT >= 37) {
            SettingsDivider()
            LocalNetworkRow(activity)
        }
    }
    if (user == null) SettingsGroup { ClearLocalDataSetting(state, model) }
    SettingsGroup(stringResource(R.string.settings_support)) {
        if (user != null && site != null) {
            SettingRow(R.drawable.ic_fingerprint, stringResource(R.string.identity_details),
                supporting = stringResource(R.string.identity_details_hint),
                onClick = { identity = true }, tone = ChirpTone.Mint, gull = GullPose.Identity)
            SettingsDivider()
        }
        LogSettingsRow { open(Page.Logs) }
        SettingsDivider()
        SettingRow(
            R.drawable.ic_file_document,
            stringResource(R.string.open_source_licenses),
            stringResource(R.string.licenses_caption),
            onClick = { open(Page.Licenses) },
            tone = ChirpTone.Iris, gull = GullPose.License,
        )
    }
    if (identity && user != null && site != null) {
        ReadOnlyDialog(stringResource(R.string.identity_details), { identity = false }, icon = R.drawable.ic_fingerprint,
            gull = GullPose.Identity, compactHeader = true) {
            SectionHeading(stringResource(R.string.local_identity))
            IdentityDetails(user.ref)
            HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
            SectionHeading(stringResource(R.string.server_details))
            SiteDetails(site)
        }
    }
    SettingsGroup(stringResource(R.string.about)) {
        val status by model.updates.status.collectAsStateWithLifecycle()
        val checking = status == UpdateStatus.Checking
        val checkLabel = stringResource(R.string.check_for_updates)
        SettingRow(
            R.drawable.ic_chirp_avatar,
            stringResource(R.string.client_version),
            "${BuildConfig.VERSION_NAME} (${BuildConfig.CLIENT_BUILD})",
            onClick = { model.updates.check(automatic = false) },
            enabled = !checking,
            onClickLabel = checkLabel,
            action = { UpdateAction(checkLabel, checking) },
            titleWeight = FontWeight.Normal,
            supportingSelectable = true,
            fullColor = true,
            supportingStyle = detail.copy(fontFeatureSettings = "tnum"),
        )
        SettingsDivider()
        SettingRow(
            R.drawable.ic_github,
            stringResource(R.string.project_link),
            PROJECT_REPOSITORY_URL,
            onClick = { activity.openProjectPage(PROJECT_REPOSITORY_URL, model) },
            supportingColor = MaterialTheme.colorScheme.primary,
            supportingStyle = detail.copy(
                fontSize = 13.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp, lineBreak = LineBreak.Heading,
            ),
            onClickLabel = stringResource(R.string.view_project_on_github),
            navigationIcon = R.drawable.ic_open_external,
            tone = ChirpTone.Neutral,
        )
        SettingsDivider()
        SettingRow(
            R.drawable.ic_shield, stringResource(R.string.privacy_policy),
            stringResource(R.string.privacy_policy_hint),
            onClick = { activity.openProjectPage(PRIVACY_URL, model) },
            navigationIcon = R.drawable.ic_open_external,
            tone = ChirpTone.Mint, gull = GullPose.Privacy,
        )
    }
}

@Composable
private fun UpdateAction(label: String, checking: Boolean) {
    val colors = MaterialTheme.colorScheme
    val style = MaterialTheme.typography.bodyMedium
    BoxWithConstraints {
        // Reserve the resting label's size while checking, including wrapped lines at large font scales.
        val size = rememberTextMeasurer().measure(label, style, constraints = constraints).size
        val width = with(LocalDensity.current) { size.width.toDp() }
        val height = with(LocalDensity.current) { size.height.toDp() }
        val showIcon = width + 28.dp <= maxWidth
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.sizeIn(minWidth = width, minHeight = height), contentAlignment = Alignment.CenterStart) {
                Text(if (checking) stringResource(R.string.checking_updates) else label, style = style, color = colors.primary)
            }
            if (showIcon) {
                if (checking) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                else Glyph(R.drawable.ic_refresh, Modifier.size(16.dp), tint = colors.onSurfaceVariant.copy(alpha = .72f))
            }
        }
    }
}

@Composable
internal fun LocalNetworkRow(activity: ComponentActivity) {
    val lan = rememberLocalNetwork(activity)
    SettingRow(R.drawable.ic_link, stringResource(R.string.local_network), stringResource(when {
        lan.granted -> R.string.permission_granted
        lan.denied -> R.string.lan_retry
        else -> R.string.lan_explain
    }), onClick = if (lan.granted) null else lan.ask, tone = ChirpTone.Blue, gull = GullPose.Search)
}

@Composable
internal fun certificateReminder(user: SignedIn): Long? {
    val expiry = user.certificateExpiry?.takeIf { user.admin } ?: return null
    return onlineCertificateReminder(user.admin, expiry, wallSeconds(expiry))
}

@Composable
internal fun CertificateNotice(user: SignedIn) {
    val expiry = certificateReminder(user) ?: return
    val formatted = java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.LONG, java.text.DateFormat.FULL)
        .format(java.util.Date(expiry * 1000))
    Banner(stringResource(R.string.cert_renew), stringResource(R.string.certificate_message, formatted), R.drawable.ic_key, warning = true)
}

@Composable
internal fun Devices(activity: ComponentActivity, state: MainState, model: MainViewModel, back: () -> Unit) {
    val user = state.signed ?: return
    LogScreen(LogEvent.devices)
    var revoke by remember { mutableStateOf<RegisteredDevice?>(null) }
    var remove by remember { mutableStateOf<String?>(null) }
    val registeredOpen = rememberSaveable(state.sessionId) { mutableStateOf(false) }
    val firstDevice = remember { BringIntoViewRequester() }
    val scope = rememberCoroutineScope()
    val unmatched = state.issued.filter { key -> state.devices.orEmpty().none { it.fingerprint == key } }
    val matched = state.issued.size - unmatched.size
    val refresh = PageRefresh(state, state.canReadDevices, model::loadDevices)
    RefreshOnEntry(state.sessionId, refresh)
    SettingsPage(stringResource(R.string.my_devices), back, actions = {
        TextButton(refresh.action, Modifier.heightIn(min = 48.dp), enabled = refresh.enabled) {
            Glyph(R.drawable.ic_refresh, Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text(stringResource(R.string.refresh))
        }
    }, refresh = refresh) {
        ClockNotice(state.clock, model::retryClock)
        state.comparison?.let {
            Notice(stringResource(if (it.kind == ComparisonKind.Friend) R.string.finish_friend_verification
                else R.string.device_verification_pending), icon = R.drawable.ic_info)
        }
        SettingsCard {
            ItemHeading(stringResource(R.string.authorize_device), stringResource(R.string.issuer_help), GullPose.Key)
            Note(R.drawable.ic_lock, stringResource(R.string.authorize_own_device), color = MaterialTheme.colorScheme.tertiary)
            ScanButtons(activity, stringResource(R.string.scan_device), state.canChangeDevices && state.clock.ready,
                model::authorizeDevice, checkingOnWake = state.checkingOnWake)
        }
        if (state.issuedUnavailable) {
            Banner(stringResource(R.string.issued_unavailable), stringResource(R.string.issued_refresh_help), warning = true) {
                TextButton(refresh.action, Modifier.heightIn(min = 48.dp), enabled = refresh.enabled) { Text(stringResource(R.string.refresh)) }
            }
        }
        if (state.issued.isNotEmpty()) {
            // A matched authorization is listed only once, inside the registered devices group.
            if (!state.issuedUnavailable) {
                val hint = when {
                    state.devices == null -> stringResource(R.string.refresh_review)
                    unmatched.isEmpty() -> stringResource(if (registeredOpen.value) R.string.review_expanded_help
                        else R.string.review_registered_help)
                    matched > 0 -> stringResource(R.string.review_combined_help, unmatched.size, matched)
                    else -> stringResource(R.string.review_devices_help)
                }
                Banner(pluralStringResource(R.plurals.device_review, state.issued.size, state.issued.size), hint, warning = true) {
                    if (matched > 0 && unmatched.isNotEmpty()) TextButton({
                        if (registeredOpen.value) scope.launch { firstDevice.bringIntoView() }
                        else registeredOpen.value = true
                    }, Modifier.heightIn(min = 48.dp)) {
                        Text(stringResource(R.string.jump_to_registered))
                        Spacer(Modifier.width(6.dp))
                        Glyph(R.drawable.ic_forward, Modifier.size(16.dp))
                    }
                }
            }
            for ((index, fingerprint) in unmatched.withIndex()) key(fingerprint) {
                SettingsCard {
                    val status = stringResource(if (state.devices == null) R.string.review_waiting else R.string.review_unmatched)
                    val label = if (unmatched.size == 1) status else
                        stringResource(R.string.review_item, index + 1, unmatched.size, status)
                    Note(R.drawable.ic_clock, label, color = LocalChirpTones.current.amber.ink)
                    Detail(stringResource(if (state.devices == null) R.string.refresh_review else R.string.not_registered))
                    CopyValue(stringResource(R.string.issued_fingerprint), fingerprint)
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End)) {
                        if (state.devices != null) {
                            TextButton({ remove = fingerprint }, Modifier.heightIn(min = 48.dp), enabled = state.idle) {
                                Text(stringResource(R.string.remove_this_reminder))
                            }
                        }
                        ChirpSoftButton(refresh.action, enabled = refresh.enabled) {
                            Glyph(R.drawable.ic_refresh, Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(stringResource(R.string.refresh))
                        }
                    }
                }
            }
        }
        SettingsGroup {
            SettingsDisclosure(
                R.drawable.ic_shield, stringResource(R.string.site_devices),
                state.devices?.let {
                    val total = pluralStringResource(R.plurals.registered_device_count, it.size, it.size)
                    if (matched > 0) stringResource(R.string.registered_pending, total, matched) else total
                },
                expandedState = registeredOpen,
                onExpanded = { if (matched > 0) firstDevice.bringIntoView() },
            ) {
                if (state.devices == null) ChirpSoftButton(refresh.action, enabled = refresh.enabled) {
                    Text(stringResource(R.string.refresh))
                }
                state.devices.orEmpty().sortedBy {
                    when {
                        it.fingerprint in state.issued -> 0
                        it.id == user.ref.id -> 1
                        it.banned || it.revoked -> 3
                        else -> 2
                    }
                }.forEachIndexed { index, device ->
                    if (index > 0) HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    key(device.id) {
                        RegisteredDeviceRow(device, state, onRemove = { remove = device.fingerprint }, onRevoke = { revoke = device },
                            modifier = if (index == 0) Modifier.bringIntoViewRequester(firstDevice) else Modifier)
                    }
                }
            }
        }
    }
    remove?.let { fingerprint ->
        Decision(stringResource(R.string.remove_pairing_reminder), stringResource(R.string.remove_reminder_only), { remove = null }, {
            remove = null
            model.dismissIssued(fingerprint)
        }, enabled = state.idle && fingerprint in state.issued && state.devices != null, icon = R.drawable.ic_info) {
            val matchedDevice = state.devices?.firstOrNull { it.fingerprint == fingerprint }
            Text(stringResource(when {
                matchedDevice == null -> R.string.reminder_unmatched
                matchedDevice.banned || matchedDevice.revoked -> R.string.reminder_inactive
                else -> R.string.keep_device_access
            }))
            CopyValue(stringResource(R.string.device_fingerprint), fingerprint)
        }
    }
    revoke?.let { target ->
        Decision(stringResource(R.string.revoke_title), stringResource(R.string.revoke), { revoke = null }, {
            revoke = null
            model.revoke(target)
        }, enabled = state.canChangeDevices && state.revocable(target), danger = true, icon = R.drawable.ic_delete) {
            state.site?.let { site -> SensitiveSelection { Note(R.drawable.ic_link, site.authority) } }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.revoke_consequence), color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
                Detail(stringResource(R.string.revoke_checklist))
            }
            CopyValue(stringResource(R.string.device_id), target.id)
            CopyValue(stringResource(R.string.device_fingerprint), target.fingerprint)
        }
    }
}

@Composable
private fun RegisteredDeviceRow(device: RegisteredDevice, state: MainState, onRemove: () -> Unit, onRevoke: () -> Unit,
                                modifier: Modifier = Modifier) {
    val own = state.signed?.ref?.id == device.id
    val review = device.fingerprint in state.issued
    var show by remember(device.fingerprint) { mutableStateOf(false) }
    val details = remember(device.fingerprint) { BringIntoViewRequester() }
    val (statusIcon, status, statusTone) = when {
        device.banned -> Triple(R.drawable.ic_notice, stringResource(R.string.banned), ChirpTone.Rose)
        device.revoked -> Triple(R.drawable.ic_close, stringResource(R.string.revoked), ChirpTone.Rose)
        own -> Triple(R.drawable.ic_check, stringResource(R.string.this_device), ChirpTone.Mint)
        review -> Triple(R.drawable.ic_clock, stringResource(R.string.check_delivery), ChirpTone.Amber)
        else -> Triple(R.drawable.ic_check, stringResource(R.string.other_registered_device), ChirpTone.Blue)
    }
    val disclosure = stringResource(if (show) R.string.settings_expanded else R.string.settings_collapsed)
    Row(
        modifier.fillMaxWidth().clickable(role = Role.Button) { show = !show }
            .semantics { stateDescription = disclosure }.padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            StatusPill(status, statusTone, icon = statusIcon)
            Text(stringResource(R.string.device_prefix, device.id.shortID()),
                fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text(stringResource(if (show) R.string.collapse else R.string.details),
            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
        DisclosureArrow(show, tint = MaterialTheme.colorScheme.primary)
    }
    DisclosureContent(show, onExpanded = { details.bringIntoView() }) {
        Column(Modifier.fillMaxWidth().bringIntoViewRequester(details).padding(bottom = 6.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            CopyValue(stringResource(R.string.device_id), device.id)
            CopyValue(stringResource(if (review) R.string.issued_fingerprint else R.string.device_fingerprint), device.fingerprint)
            if (review) {
                Detail(stringResource(if (device.banned || device.revoked) R.string.inactive_device else R.string.review_matched))
                ChirpSoftButton(onRemove, Modifier.fillMaxWidth(), enabled = state.idle) {
                    Text(stringResource(R.string.remove_pairing_reminder))
                }
            }
            if (state.revocable(device)) {
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                if (state.comparison != null) Note(R.drawable.ic_info,
                    stringResource(if (state.comparison.kind == ComparisonKind.Friend) R.string.finish_friend_verification
                        else R.string.revoke_blocked), color = LocalChirpTones.current.amber.ink)
                else Note(R.drawable.ic_notice, stringResource(R.string.revoke_action_hint))
                ChirpSoftButton(onRevoke, Modifier.fillMaxWidth(), enabled = state.canChangeDevices, danger = true) {
                    Glyph(R.drawable.ic_delete, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(R.string.revoke))
                }
            }
        }
    }
}
