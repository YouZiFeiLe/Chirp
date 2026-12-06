package cn.youzifeile.chirp.ui

import cn.youzifeile.chirp.data.LogEvent
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.net.toUri
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.BuildConfig
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.validName
import cn.youzifeile.chirp.media.CallState

private const val PROJECT_REPOSITORY_URL = "https://github.com/YouZiFeiLe/Chirp"

@Composable
internal fun SettingSwitchRow(
    @DrawableRes icon: Int,
    title: String,
    supporting: String? = null,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val view = LocalView.current
    ListItem(
        content = { Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold) },
        supportingContent = supporting?.let { value ->
            { Text(value, Modifier.padding(top = 2.dp), style = MaterialTheme.typography.bodyMedium) }
        },
        leadingContent = {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = colors.primaryContainer,
                contentColor = colors.primary,
            ) {
                Glyph(icon, Modifier.padding(9.dp).size(20.dp))
            }
        },
        trailingContent = { Switch(checked, null) },
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .toggleable(
                value = checked,
                role = Role.Switch,
                onValueChange = {
                    view.chirpHaptic(confirm = true)
                    onCheckedChange(it)
                },
            ),
        colors = ListItemDefaults.colors(
            containerColor = Color.Transparent,
            headlineColor = colors.onSurface,
            supportingColor = colors.onSurfaceVariant,
        ),
    )
}

@Composable
internal fun AccountScreen(
    activity: ComponentActivity, state: MainState, call: CallState, model: MainViewModel,
    onProfile: () -> Unit, onAudio: () -> Unit,
    onLogs: () -> Unit, onDevices: () -> Unit, onBlacklist: () -> Unit, onLocalIdentity: () -> Unit,
) {
    LogScreen(LogEvent.settings)
    val profile = state.account ?: return
    var signOut by rememberSaveable { mutableStateOf(false) }
    SettingsPage(stringResource(R.string.account)) {
        val colors = MaterialTheme.colorScheme
        val heroShape = RoundedCornerShape(26.dp)
        Surface(
            onClick = { model.clearError(); onProfile() },
            shape = heroShape,
            color = colors.surfaceContainerLow,
            contentColor = colors.onSurface,
        ) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .background(
                        Brush.horizontalGradient(
                            listOf(colors.surfaceContainerLow, colors.primaryContainer.copy(alpha = .58f)),
                        ),
                    )
                    .padding(horizontal = 18.dp, vertical = 18.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Avatar(profile.id, profile.name, profile, model::avatar, size = 60.dp, padded = false)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(profile.name, style = MaterialTheme.typography.headlineSmall)
                    Text(
                        stringResource(R.string.edit_profile),
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.primary,
                        fontWeight = FontWeight.Medium,
                    )
                }
                Surface(shape = CircleShape, color = colors.surfaceContainer, contentColor = colors.primary) {
                    Glyph(R.drawable.ic_chevron, Modifier.padding(8.dp).size(18.dp))
                }
            }
        }
        SettingsGroup(stringResource(R.string.preferences)) {
            SettingRow(R.drawable.ic_notice, stringResource(R.string.feedback_title),
                stringResource(R.string.feedback_subtitle), { model.showDiagnostics(true) })
            SettingsDivider()
            SettingRow(
                R.drawable.ic_tune,
                stringResource(R.string.audio_settings),
                stringResource(model.calls.audio.state.collectAsStateWithLifecycle().value.preset.label()),
                onAudio,
            )
            SettingsDivider()
            SettingSwitchRow(
                R.drawable.ic_palette,
                stringResource(R.string.dynamic_color),
                stringResource(R.string.dynamic_color_detail),
                state.dynamicColor,
                model::setDynamicColor,
            )
            if (Build.VERSION.SDK_INT >= 37) {
                SettingsDivider()
                LocalNetworkSetting(activity)
            }
            SettingsDivider()
            LanguageSetting(activity)
            SettingsDivider()
            LogSettingsRow(onLogs)
        }
        SettingsGroup(stringResource(R.string.device_security)) {
            SettingRow(R.drawable.ic_key, stringResource(R.string.devices), stringResource(R.string.device_list_blurb), onDevices)
            SettingsDivider()
            key(profile.id) { DeviceAuthorization(activity, model, state, accountShortcut = true) }
            SettingsDivider()
            SettingRow(R.drawable.ic_lock, stringResource(R.string.blocked_identities), stringResource(R.string.blacklist_settings_detail), onBlacklist)
            SettingsDivider()
            SettingRow(R.drawable.ic_account, stringResource(R.string.local_identity_data), stringResource(R.string.identity_blurb), onLocalIdentity)
        }
        SettingsGroup(stringResource(R.string.about)) {
            val host = state.connection?.api?.host
            SettingRow(R.drawable.ic_link, stringResource(R.string.server), host ?: "—",
                supportingSelectable = host != null)
            SettingsDivider()
            SettingRow(R.drawable.ic_chirp_mark, stringResource(R.string.version),
                stringResource(R.string.version_with_build, BuildConfig.VERSION_NAME, BuildConfig.CLIENT_BUILD))
            SettingsDivider()
            SettingRow(R.drawable.ic_github, stringResource(R.string.project_link), PROJECT_REPOSITORY_URL,
                onClick = { openProjectRepository(activity) }, supportingColor = colors.primary,
                onClickLabel = stringResource(R.string.view_project_on_github))
        }
        SettingsGroup {
            SettingRow(R.drawable.ic_logout, stringResource(R.string.sign_out), onClick = { signOut = true },
                enabled = !state.checking, destructive = true)
        }
    }
    if (signOut) {
        val detail = stringResource(R.string.sign_out_detail)
        val body = if (call.room != null) detail + "\n\n" + stringResource(R.string.sign_out_info) else detail
        ConfirmDestructiveAction(
            R.string.sign_out_question, body, R.string.sign_out,
            close = { signOut = false }, action = model::logout, icon = R.drawable.ic_account,
        )
    }
}

private fun openProjectRepository(activity: ComponentActivity) {
    val intent = Intent(Intent.ACTION_VIEW, PROJECT_REPOSITORY_URL.toUri()).addCategory(Intent.CATEGORY_BROWSABLE).apply {
        // Resolve a general HTTPS browser even when another app handles GitHub links.
        selector = Intent(Intent.ACTION_VIEW, "https:".toUri()).addCategory(Intent.CATEGORY_BROWSABLE)
    }
    fun showBrowserError() = Toast.makeText(activity, R.string.project_link_browser_error, Toast.LENGTH_LONG).show()
    try {
        activity.startActivity(intent)
    } catch (_: ActivityNotFoundException) {
        showBrowserError()
    } catch (_: SecurityException) {
        showBrowserError()
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ProfileScreen(state: MainState, model: MainViewModel, back: () -> Unit) {
    val profile = state.account ?: return
    LogScreen(LogEvent.profile)
    var name by rememberSaveable(profile.id) { mutableStateOf(profile.name) }
    var lastName by rememberSaveable(profile.id) { mutableStateOf(profile.name) }
    LaunchedEffect(profile.name) {
        if (name == lastName || name.trim() == profile.name) name = profile.name
        lastName = profile.name
    }
    var pickerSession by rememberSaveable { mutableStateOf<String?>(null) }
    var confirmRemove by rememberSaveable(profile.id) { mutableStateOf(false) }
    val canEdit = !state.preparingAvatar && !state.editingProfile
    val preview = state.avatarDraft
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let { model.selectAvatar(it, pickerSession) } }
    val file = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let { model.selectAvatar(it, pickerSession) } }
    val leave = { model.discardAvatar(); back() }
    androidx.activity.compose.BackHandler(onBack = leave)
    val colors = MaterialTheme.colorScheme
    val launchPhoto = {
        pickerSession = state.profileSession
        pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
    }
    SettingsPage(stringResource(R.string.edit_profile), leave) {
        Surface(shape = CircleShape, color = colors.secondaryContainer) {
            Note(
                R.drawable.ic_key,
                stringResource(R.string.signed_in),
                Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                color = colors.primary,
            )
        }
        SettingsGroup(inset = true) {
            Column(
                Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Box(contentAlignment = Alignment.BottomEnd) {
                    val selected = preview
                    if (selected != null) {
                        Image(
                            selected.preview.asImageBitmap(),
                            stringResource(R.string.avatar_preview),
                            Modifier.size(84.dp).clip(CircleShape),
                            contentScale = ContentScale.Crop,
                        )
                    } else {
                        Avatar(profile.id, profile.name, profile, model::avatar, size = 84.dp, padded = false)
                    }
                    FilledIconButton(
                        onClick = launchPhoto,
                        enabled = canEdit,
                        modifier = Modifier.size(32.dp),
                        colors = IconButtonDefaults.filledIconButtonColors(
                            containerColor = colors.primary,
                            contentColor = colors.onPrimary,
                        ),
                    ) {
                        Glyph(R.drawable.ic_image, Modifier.size(16.dp), label = null)
                    }
                }
                Text(profile.name, style = MaterialTheme.typography.titleLarge)
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FilledTonalButton(onClick = launchPhoto, enabled = canEdit, shape = CircleShape) {
                        Glyph(R.drawable.ic_image, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.avatar_change))
                    }
                    OutlinedButton(
                        onClick = {
                            pickerSession = state.profileSession
                            file.launch(arrayOf("image/jpeg", "image/png", "image/heic", "image/heif"))
                        },
                        enabled = canEdit,
                        shape = CircleShape,
                    ) {
                        Glyph(R.drawable.ic_attach, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.choose_file))
                    }
                }
            }
            SettingsDescription(stringResource(R.string.profile_avatar_help))
            if (state.preparingAvatar) {
                Text(stringResource(R.string.avatar_preparing), style = MaterialTheme.typography.bodySmall)
                LinearProgressIndicator(Modifier.fillMaxWidth().clip(CircleShape))
            }
            if (preview != null || state.preparingAvatar || profile.avatar != null) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (preview != null) {
                        Button({ model.changeAvatar(preview) }, enabled = canEdit, shape = CircleShape) {
                            Text(stringResource(R.string.avatar_save))
                        }
                    }
                    if (preview != null || state.preparingAvatar) {
                        TextButton(model::discardAvatar, enabled = !state.editingProfile) {
                            Text(stringResource(R.string.avatar_cancel))
                        }
                    }
                    if (profile.avatar != null) {
                        TextButton(onClick = { confirmRemove = true }, enabled = canEdit) {
                            Text(stringResource(R.string.avatar_remove), color = colors.error)
                        }
                    }
                }
            }
        }
        SettingsGroup(inset = true) {
            OutlinedTextField(
                name,
                { input ->
                    val length = input.codePointCount(0, input.length)
                    name = if (length > 80) input.substring(0, input.offsetByCodePoints(0, 80)) else input
                },
                Modifier.fillMaxWidth(),
                enabled = canEdit,
                singleLine = true,
                shape = MaterialTheme.shapes.medium,
                label = { Text(stringResource(R.string.display_name)) },
                supportingText = { Text(stringResource(R.string.profile_name_help)) },
            )
            Button(
                onClick = { model.rename(name) },
                modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp),
                enabled = canEdit && validName(name.trim()) && name.trim() != profile.name,
                shape = CircleShape,
            ) {
                Text(stringResource(R.string.save))
            }
        }
        state.profileNotice?.let { Notice(stringResource(it), icon = R.drawable.ic_check) }
        if (state.directory?.fresh == false) Note(R.drawable.ic_notice, stringResource(R.string.profile_stale))
        state.error?.let { ErrorNote(it) }
    }
    if (confirmRemove && profile.avatar != null && canEdit) {
        ConfirmDestructiveAction(
            R.string.avatar_remove_question, stringResource(R.string.avatar_remove_detail), R.string.avatar_remove,
            close = { confirmRemove = false }, action = { model.changeAvatar(null) }, icon = R.drawable.ic_image,
        )
    }
}

@Composable
private fun LocalNetworkSetting(activity: ComponentActivity) {
    val permission = ChirpPermission.LocalNetwork
    var allowed by remember { mutableStateOf(false) }
    LifecycleResumeEffect(permission, lifecycleOwner = activity) {
        allowed = ContextCompat.checkSelfPermission(activity, permission.value) == PackageManager.PERMISSION_GRANTED
        onPauseOrDispose {}
    }
    val request = rememberPermission(activity, permission) { allowed = true }
    SettingRow(permission.icon, stringResource(if (allowed) R.string.local_network_allowed else R.string.local_network),
        stringResource(permission.rationale), onClick = if (allowed) null else request)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SettingsPage(
    title: String,
    back: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val bar = TopAppBarDefaults.pinnedScrollBehavior()
    FormPane {
        Scaffold(modifier = Modifier.nestedScroll(bar.nestedScrollConnection),
            topBar = { ScreenBar(title, back, scrollBehavior = bar) }) { insets ->
            Box(Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets).imePadding(), contentAlignment = Alignment.TopCenter) {
                Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) { content() }
            }
        }
    }
}
